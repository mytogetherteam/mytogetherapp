import 'dart:async';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'cart_manager.dart';
import 'package:dio/dio.dart';
import '../../../core/network/api_client.dart';
import 'package:dio_cache_interceptor/dio_cache_interceptor.dart';
import 'dart:convert';
import '../../../core/localization/locale_controller.dart';
import '../../../core/utils/file_url_util.dart';
import '../../../core/utils/image_utils.dart';
import '../../../core/utils/price_formatter.dart';
import '../../order/data/repositories/order_repository.dart';
import '../../order/data/models/order_history_dto.dart';
import 'lalamove_webview_cache.dart';
import '../presentation/utils/revise_reason_parser.dart';
import '../../../core/utils/order_tax.dart';
import 'order_shop_coupon_info.dart';
import '../../../core/auth/auth_service.dart';
import '../../home/data/ordered_before_store.dart';
import '../../../core/auth/order_ownership.dart';

/// Result of [ActiveOrderState.ensureCanPlaceNewOrder].
enum CanPlaceOrderResult {
  allowed,
  hasOngoingOrder,
  checkFailed,
}

/// Normalizes `deliveryAddress` from API/WebSocket payloads. The backend
/// returns a nested object (`address`, `addressMm`, `buildingName`, …) while
/// older payloads may still be a plain string.
String? parseDeliveryAddressValue(dynamic value) {
  if (value == null) return null;
  if (value is String) {
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }
  if (value is Map) {
    final map = Map<String, dynamic>.from(value);
    for (final key in ['address', 'addressMm', 'addressTh']) {
      final candidate = map[key]?.toString().trim();
      if (candidate != null && candidate.isNotEmpty) return candidate;
    }
    final building = map['buildingName']?.toString().trim();
    final floor = map['floor']?.toString().trim();
    if (building != null && building.isNotEmpty) {
      if (floor != null && floor.isNotEmpty) return '$building, $floor';
      return building;
    }
    final note = map['note']?.toString().trim();
    if (note != null && note.isNotEmpty) return note;
  }
  final fallback = value.toString().trim();
  return fallback.isEmpty ? null : fallback;
}

class ActiveOrderItem {
  final String orderId;
  String? storeName;
  String? restaurantName;
  String? logoPath;
  String? estimatedTime;
  String? restaurantId;
  String? statusLabel;
  String? statusLabelMm;
  String? statusLabelTh;
  int orderStatus; // 0: Awaiting Confirmation, etc.
  double? itemPrice;
  double? taxAmount;
  double? totalAmount;
  // Applied shop coupon (if any). discountAmount = ฿ taken off the subtotal.
  double? discountAmount;
  String? displayDiscountAmount;
  double? transactionDiscount;
  String? displayTransactionDiscount;
  String? couponName;
  String? couponCode;
  OrderShopCouponInfo? shopCoupon;
  String? paymentMethod;
  String? cancelReason;
  // Set when the shop sends the order back for revision (status REVISED).
  bool isRevised;
  String? reviseReason;
  List<String> unavailableItemNames;
  String? unavailableItemReason;
  List<CartItem> orderItems;
  bool showUploadSection;
  bool isPaymentChecking;

  // Refined shop details from WS
  String? shopId;
  String? shopName;
  String? shopNameEn;
  String? shopNameMm;
  String? shopNameTh;
  String? shopLogo;
  String? shopImageUrl;
  String? shopPhone;

  // Tracking data
  List<LatLng> routePoints;
  double? routeDistanceKm;
  int? routeDurationMins;
  double? deliveryFee;
  bool isFreeDelivery;
  String? riderName;
  String? riderPhone;
  String? riderProfileUrl;
  String? deliveryTrackingUrl;
  String? shopPaymentQrUrl;
  String? companyQrPayload;
  double? expectedPayAmount;
  double? satangDiscount;
  DateTime? paymentExpiresAt;
  bool bridgeOnline;
  int? paymentMethodId;
  String? paymentMethodImageUrl;
  String? paymentAccountNumber;
  String? paymentAccountName;
  bool? taxEnable;
  // Photo the shop attaches when marking the order Delivered — shown to the
  // customer as proof the food was successfully delivered.
  String? proofPhotoUrl;

  // Missing fields for backward compatibility
  String? deliveryAddress;
  String? restaurantAddress;
  String? userLocationName;
  LatLng? restaurantLatLng;
  LatLng? userLocation;
  String? displayFoodPrice;
  String? displayTaxAmount;
  String? displayDeliveryFee;
  String? displayTotalAmount;
  double? idleSolidProgress;
  bool hasNotifiedSlipRequest;
  bool isSlipRequested;
  String? deliveryType;
  String? orderDeliveryType;
  String? orderType;
  String? backendStatus;
  String? lastOrderNo;
  String? riderVehicleNumber;
  LatLng? riderLocation;
  double? riderHeading;
  int? riderRemainingMins;
  double? riderRemainingKm;
  bool isRiderNear;
  bool hasAlertedRiderNear;
  String? paymentChannel;
  bool isVerified;
  String? deliveryProvider;
  String? deliveryProviderName;
  String? lalamoveOrderId;
  String? lalamoveStatus;

  bool get isLalamoveDelivery =>
      (deliveryProvider ?? '').toUpperCase() == 'LALAMOVE' ||
      (lalamoveOrderId != null && lalamoveOrderId!.trim().isNotEmpty) ||
      (lalamoveStatus != null && lalamoveStatus!.trim().isNotEmpty) ||
      (deliveryTrackingUrl ?? '').toLowerCase().contains('lalamove');

  bool get isOwnFleetDelivery =>
      (deliveryProvider ?? '').toUpperCase() == 'OWN_FLEET' ||
      (deliveryProvider ?? '').toUpperCase() == 'MANUAL';

  String get displayDeliveryProvider {
    if (isOwnFleetDelivery) return 'Shop Driver';
    return 'Lalamove';
  }

  String? preferredOmiseMethod;
  DateTime? omiseExpiresAt;
  String? omiseQrImageUrl;
  Uint8List? omiseQrBytes;
  Uint8List? omiseQrLogoBytes;
  String? omiseChargeId;
  String? omiseAuthorizeUri;
  bool get isCodPayment =>
      (paymentChannel ?? '').toUpperCase() == 'COD';
  bool get isCompanySlipPayment =>
      !isCodPayment &&
      (paymentChannel ?? '').toUpperCase() == 'COMPANY_SLIP';
  bool get isOmisePayment =>
      !isCodPayment &&
      !isCompanySlipPayment &&
      (paymentChannel ?? '').toUpperCase() == 'OMISE';

  bool get isPickupFulfillment {
    final type = (orderType ?? '').toUpperCase();
    return type == 'PICK_UP' || type == 'PICKUP';
  }

  bool get isReadyForPickup =>
      (backendStatus ?? '').toUpperCase() == 'READY_FOR_PICKUP';

  /// Flexible delivery: food (+ tax) is paid in-app; delivery fee is estimated
  /// and paid to the rider on arrival. FAST delivery includes fee in-app total.
  bool get isFlexibleDelivery {
    if (isPickupFulfillment) return false;
    final type = (orderDeliveryType ?? '').toUpperCase();
    if (type == 'FAST' || type == 'PREPAID') return false;
    if (type == 'FLEXIBLE' || type == 'NORMAL') return true;
    // Tier is chosen by the shop on confirm; until then treat as flexible.
    return type.isEmpty;
  }

  bool get resolvedTaxEnable => taxEnable ?? true;

  /// Food subtotal before tax and delivery — prefers backend `itemPrice`.
  double get resolvedItemSubtotal {
    if (itemPrice != null) return itemPrice!;
    if (orderItems.isNotEmpty) {
      return orderItems.fold<double>(0, (sum, item) => sum + item.total);
    }
    final total = totalAmount ?? 0;
    final delivery = deliveryFee ?? 0;
    final tax =
        taxAmount ??
        OrderTax.resolveTaxAmount(
          (total - delivery).clamp(0, double.infinity),
          resolvedTaxEnable,
        );
    final fromTotal = total - delivery - tax;
    if (fromTotal > 0) return fromTotal;
    return (total - delivery).clamp(0, double.infinity).toDouble();
  }

  double get resolvedTaxAmount {
    if (taxAmount != null) return taxAmount!;
    return OrderTax.resolveTaxAmount(resolvedItemSubtotal, resolvedTaxEnable);
  }

  double resolvedGrandTotal({double fallbackDeliveryFee = 0}) {
    if (totalAmount != null && totalAmount! > 0) return totalAmount!;
    final delivery = isPickupFulfillment || isFreeDelivery
        ? 0.0
        : (deliveryFee ?? fallbackDeliveryFee);
    // Subtract any coupon discount so the fallback matches the backend total.
    final discount = discountAmount ?? 0;
    final txnDiscount = transactionDiscount ?? 0;
    final total = OrderTax.calculateTotal(
          itemSubtotal: resolvedItemSubtotal,
          deliveryFee: delivery,
          taxEnable: resolvedTaxEnable,
        ) -
        discount -
        txnDiscount;
    return total < 0 ? 0 : total;
  }

  /// Amount the customer pays in-app. Flexible delivery excludes delivery fee.
  double resolvedPayNowTotal({double fallbackDeliveryFee = 0}) {
    if (isPickupFulfillment || !isFlexibleDelivery) {
      return resolvedGrandTotal(fallbackDeliveryFee: fallbackDeliveryFee);
    }
    // Food + tax, less any coupon discount applied to the subtotal.
    final discount = discountAmount ?? 0;
    final txnDiscount = transactionDiscount ?? 0;
    final payNow = resolvedItemSubtotal + resolvedTaxAmount - discount - txnDiscount;
    return payNow < 0 ? 0 : payNow;
  }

  bool get hasDeliveryFeeEstimate {
    if (isFreeDelivery) return true;
    final display = displayDeliveryFee?.trim().toLowerCase() ?? '';
    if (display == 'free' || display == 'FREE'.toLowerCase()) return true;
    final fee = deliveryFee;
    return fee != null && fee > 0;
  }

  bool get hasPrepTimeEstimate {
    final time = estimatedTime?.trim();
    if (time == null || time.isEmpty) return false;
    final normalized = time.toLowerCase();
    return normalized != '0' &&
        normalized != '0 mins' &&
        normalized != '0 min';
  }

  /// Shop has not confirmed delivery tier, fee, or prep time yet.
  bool get isAwaitingShopConfirmation =>
      orderStatus == 0 &&
      (backendStatus == null ||
          backendStatus == 'PENDING' ||
          backendStatus == 'REVISED');

  /// In-app total is food + tax only (flexible, or before shop confirms).
  bool get usesPayNowTotal {
    if (isPickupFulfillment) return false;
    if (isAwaitingShopConfirmation) return true;
    return isFlexibleDelivery;
  }

  bool get hasAppliedCoupon =>
      shopCoupon != null ||
      (couponName?.trim().isNotEmpty ?? false) ||
      (discountAmount ?? 0) > 0;

  ActiveOrderItem({
    required this.orderId,
    this.storeName,
    this.restaurantName,
    this.logoPath,
    this.estimatedTime,
    this.restaurantId,
    this.statusLabel,
    this.statusLabelMm,
    this.statusLabelTh,
    this.orderStatus = 0,
    this.itemPrice,
    this.taxAmount,
    this.totalAmount,
    this.discountAmount,
    this.displayDiscountAmount,
    this.transactionDiscount,
    this.displayTransactionDiscount,
    this.couponName,
    this.couponCode,
    this.shopCoupon,
    this.paymentMethod,
    this.cancelReason,
    this.isRevised = false,
    this.reviseReason,
    this.unavailableItemNames = const [],
    this.unavailableItemReason,
    this.orderItems = const [],
    this.showUploadSection = false,
    this.isPaymentChecking = false,
    this.routePoints = const [],
    this.routeDistanceKm,
    this.routeDurationMins,
    this.deliveryFee,
    this.isFreeDelivery = false,
    this.riderName,
    this.riderPhone,
    this.riderProfileUrl,
    this.deliveryTrackingUrl,
    this.shopPaymentQrUrl,
    this.companyQrPayload,
    this.expectedPayAmount,
    this.satangDiscount,
    this.paymentExpiresAt,
    this.bridgeOnline = false,
    this.deliveryAddress,
    this.restaurantAddress,
    this.userLocationName,
    this.restaurantLatLng,
    this.userLocation,
    this.displayFoodPrice,
    this.displayTaxAmount,
    this.displayDeliveryFee,
    this.displayTotalAmount,
    this.idleSolidProgress,
    this.hasNotifiedSlipRequest = false,
    this.isSlipRequested = false,
    this.deliveryType,
    this.orderDeliveryType,
    this.orderType,
    this.backendStatus,
    this.lastOrderNo,
    this.riderVehicleNumber,
    this.riderLocation,
    this.riderHeading,
    this.riderRemainingMins,
    this.riderRemainingKm,
    this.isRiderNear = false,
    this.hasAlertedRiderNear = false,
    this.paymentChannel,
    this.shopId,
    this.shopName,
    this.shopNameEn,
    this.shopNameMm,
    this.shopNameTh,
    this.shopLogo,
    this.shopImageUrl,
    this.shopPhone,
    this.paymentMethodId,
    this.paymentMethodImageUrl,
    this.paymentAccountNumber,
    this.paymentAccountName,
    this.taxEnable,
    this.proofPhotoUrl,
    this.isVerified = false,
    this.deliveryProvider,
    this.deliveryProviderName,
    this.lalamoveOrderId,
    this.lalamoveStatus,
    this.preferredOmiseMethod = 'PROMPTPAY',
    this.omiseExpiresAt,
    this.omiseQrImageUrl,
    this.omiseQrBytes,
    this.omiseQrLogoBytes,
    this.omiseChargeId,
    this.omiseAuthorizeUri,
  });

  String get displayShopName {
    final value = LocaleController.instance.localized(
      en: shopNameEn ?? shopName ?? storeName ?? restaurantName,
      mm: shopNameMm,
      th: shopNameTh,
    );
    return value.isEmpty
        ? (storeName ?? restaurantName ?? shopName ?? '')
        : value;
  }

  /// Unavailable item names + shop reason, preferring structured `reviseItems`
  /// from the API and falling back to the combined `reviseReason` string.
  ({List<String> items, String reason}) get resolvedReviseInfo =>
      ReviseReasonParser.resolve(
        reviseReason: reviseReason,
        structuredItemNames: unavailableItemNames.isNotEmpty
            ? unavailableItemNames
            : null,
        structuredItemReason: unavailableItemReason,
      );

  Map<String, dynamic> toJson() => {
    'orderId': orderId,
    'storeName': storeName,
    'restaurantName': restaurantName,
    'logoPath': logoPath,
    'estimatedTime': estimatedTime,
    'restaurantId': restaurantId,
    'statusLabel': statusLabel,
    'statusLabelMm': statusLabelMm,
    'statusLabelTh': statusLabelTh,
    'orderStatus': orderStatus,
    'itemPrice': itemPrice,
    'taxAmount': taxAmount,
    'totalAmount': totalAmount,
    'discountAmount': discountAmount,
    'displayDiscountAmount': displayDiscountAmount,
    'transactionDiscount': transactionDiscount,
    'displayTransactionDiscount': displayTransactionDiscount,
    'couponName': couponName,
    'couponCode': couponCode,
    'shopCoupon': shopCoupon?.toJson(),
    'paymentMethod': paymentMethod,
    'cancelReason': cancelReason,
    'isRevised': isRevised,
    'reviseReason': reviseReason,
    'unavailableItemNames': unavailableItemNames,
    'unavailableItemReason': unavailableItemReason,
    'showUploadSection': showUploadSection,
    'isPaymentChecking': isPaymentChecking,
    'routeDistanceKm': routeDistanceKm,
    'routeDurationMins': routeDurationMins,
    'deliveryFee': deliveryFee,
    'isFreeDelivery': isFreeDelivery,
    'riderName': riderName,
    'riderPhone': riderPhone,
    'riderProfileUrl': riderProfileUrl,
    'riderRemainingMins': riderRemainingMins,
    'riderRemainingKm': riderRemainingKm,
    'isRiderNear': isRiderNear,
    'deliveryTrackingUrl': deliveryTrackingUrl,
    'shopPaymentQrUrl': shopPaymentQrUrl,
    'companyQrPayload': companyQrPayload,
    'deliveryAddress': deliveryAddress,
    'restaurantAddress': restaurantAddress,
    'userLocationName': userLocationName,
    'restaurantLat': restaurantLatLng?.latitude,
    'restaurantLng': restaurantLatLng?.longitude,
    'userLat': userLocation?.latitude,
    'userLng': userLocation?.longitude,
    'displayFoodPrice': displayFoodPrice,
    'displayTaxAmount': displayTaxAmount,
    'displayDeliveryFee': displayDeliveryFee,
    'displayTotalAmount': displayTotalAmount,
    'idleSolidProgress': idleSolidProgress,
    'shopId': shopId,
    'shopName': shopName,
    'shopNameEn': shopNameEn,
    'shopNameMm': shopNameMm,
    'shopNameTh': shopNameTh,
    'shopLogo': shopLogo,
    'shopImageUrl': shopImageUrl,
    'shopPhone': shopPhone,
    'paymentMethodId': paymentMethodId,
    'paymentMethodImageUrl': paymentMethodImageUrl,
    'paymentAccountNumber': paymentAccountNumber,
    'paymentAccountName': paymentAccountName,
    'taxEnable': taxEnable,
    'proofPhotoUrl': proofPhotoUrl,
    'deliveryType': deliveryType,
    'orderDeliveryType': orderDeliveryType,
    'orderType': orderType,
    'backendStatus': backendStatus,
    'lastOrderNo': lastOrderNo,
    'riderVehicleNumber': riderVehicleNumber,
    'paymentChannel': paymentChannel,
    'isVerified': isVerified,
    'deliveryProvider': deliveryProvider,
    'deliveryProviderName': deliveryProviderName,
    'lalamoveOrderId': lalamoveOrderId,
    'lalamoveStatus': lalamoveStatus,
    'omiseExpiresAt': omiseExpiresAt?.toIso8601String(),
    'omiseQrImageUrl': omiseQrImageUrl,
    'omiseChargeId': omiseChargeId,
    'omiseAuthorizeUri': omiseAuthorizeUri,
  };

  factory ActiveOrderItem.fromJson(Map<String, dynamic> json) =>
      ActiveOrderItem(
        orderId: json['orderId'],
        storeName: json['storeName'],
        restaurantName: json['restaurantName'],
        logoPath: json['logoPath'],
        estimatedTime: json['estimatedTime'],
        restaurantId: json['restaurantId'],
        statusLabel: json['statusLabel'],
        statusLabelMm: json['statusLabelMm'],
        statusLabelTh: json['statusLabelTh'],
        orderStatus: json['orderStatus'] ?? 0,
        itemPrice: json['itemPrice'],
        taxAmount: json['taxAmount'],
        totalAmount: json['totalAmount'],
        discountAmount: (json['discountAmount'] as num?)?.toDouble(),
        displayDiscountAmount: json['displayDiscountAmount']?.toString(),
        transactionDiscount: (json['transactionDiscount'] as num?)?.toDouble(),
        displayTransactionDiscount: json['displayTransactionDiscount']?.toString(),
        couponName: json['couponName']?.toString(),
        couponCode: json['couponCode']?.toString(),
        shopCoupon: json['shopCoupon'] is Map
            ? OrderShopCouponInfo.fromJson(
                Map<String, dynamic>.from(json['shopCoupon'] as Map),
              )
            : null,
        paymentMethod: json['paymentMethod'],
        cancelReason: json['cancelReason'],
        isRevised: json['isRevised'] ?? false,
        reviseReason: json['reviseReason'],
        unavailableItemNames:
            (json['unavailableItemNames'] as List<dynamic>?)
                ?.map((e) => e.toString())
                .toList() ??
            const [],
        unavailableItemReason: json['unavailableItemReason']?.toString(),
        showUploadSection: json['showUploadSection'] ?? false,
        isPaymentChecking: json['isPaymentChecking'] ?? false,
        routeDistanceKm: json['routeDistanceKm'],
        routeDurationMins: json['routeDurationMins'],
        deliveryFee: json['deliveryFee'],
        isFreeDelivery: json['isFreeDelivery'] == true ||
            (json['displayDeliveryFee']?.toString().toUpperCase() == 'FREE'),
        riderName: json['riderName'] ?? json['deliveryRiderName'] ?? (json['driver'] != null ? json['driver']['name'] : null),
        riderPhone: json['riderPhone'] ??
            json['driverPhone'] ??
            json['driver_phone'] ??
            json['deliveryPhoneNo'] ??
            (json['driver'] != null
                ? (json['driver']['phone'] ??
                    json['driver']['contactNumber'] ??
                    json['driver']['mobile'] ??
                    json['driver']['phone_number'])
                : null),
        riderProfileUrl: json['riderProfileUrl'] ??
            json['driverProfileUrl'] ??
            json['driverPhoto'] ??
            json['driverAvatar'] ??
            json['riderAvatar'] ??
            json['lalamoveDriverAvatar'] ??
            (json['driver'] != null
                ? (json['driver']['profileUrl'] ??
                    json['driver']['photo'] ??
                    json['driver']['avatar'])
                : null),
        riderVehicleNumber: json['riderVehicleNumber'] ?? (json['driver'] != null ? json['driver']['vehicleNo'] : null),
        riderRemainingMins: (json['riderRemainingMins'] ?? json['remainingMins']) as int?,
        riderRemainingKm: ((json['riderRemainingKm'] ?? json['remainingKm']) as num?)?.toDouble(),
        isRiderNear: json['isRiderNear'] == true || json['isNear'] == true,
        paymentChannel: json['paymentChannel'] ?? json['payment_channel'],
        deliveryTrackingUrl: json['deliveryTrackingUrl'] ??
            json['delivery_tracking_url'] ??
            json['trackingUrl'] ??
            json['tracking_url'] ??
            json['shareLink'] ??
            json['share_link'] ??
            json['lalamoveShareLink'] ??
            json['lalamove_share_link'],
        shopPaymentQrUrl: json['shopPaymentQrUrl'],
        companyQrPayload: json['companyQrPayload'],
        deliveryAddress: parseDeliveryAddressValue(json['deliveryAddress']),
        restaurantAddress: json['restaurantAddress'],
        userLocationName: json['userLocationName'],
        restaurantLatLng:
            (json['restaurantLat'] != null && json['restaurantLng'] != null)
            ? LatLng(json['restaurantLat'], json['restaurantLng'])
            : null,
        userLocation: (json['userLat'] != null && json['userLng'] != null)
            ? LatLng(json['userLat'], json['userLng'])
            : null,
        displayFoodPrice: json['displayFoodPrice'],
        displayTaxAmount: json['displayTaxAmount'],
        displayDeliveryFee: json['displayDeliveryFee'],
        displayTotalAmount: json['displayTotalAmount'],
        idleSolidProgress: json['idleSolidProgress'],
        shopId: json['shopId'],
        shopName: json['shopName'],
        shopNameEn: json['shopNameEn'],
        shopNameMm: json['shopNameMm'],
        shopNameTh: json['shopNameTh'],
        shopLogo: json['shopLogo'],
        shopImageUrl: json['shopImageUrl'],
        shopPhone: json['shopPhone'],
        paymentMethodId: json['paymentMethodId'],
        paymentMethodImageUrl: json['paymentMethodImageUrl'],
        paymentAccountNumber: json['paymentAccountNumber'],
        paymentAccountName: json['paymentAccountName'],
        taxEnable: json['taxEnable'] as bool?,
        proofPhotoUrl: json['proofPhotoUrl'],
        deliveryType: json['deliveryType'] as String?,
        orderDeliveryType: json['orderDeliveryType'] as String?,
        orderType: json['orderType'],
        backendStatus: json['backendStatus'],
        lastOrderNo: json['lastOrderNo'],
        isVerified: json['isVerified'] == true || json['isVerified'] == 1,
        deliveryProvider: json['deliveryProvider'] as String?,
        deliveryProviderName: json['deliveryProviderName'] as String?,
        lalamoveOrderId: json['lalamoveOrderId']?.toString(),
        lalamoveStatus: json['lalamoveStatus']?.toString(),
        omiseExpiresAt: json['omiseExpiresAt'] != null
            ? DateTime.tryParse(json['omiseExpiresAt'].toString())
            : null,
        omiseQrImageUrl: json['omiseQrImageUrl'] as String?,
        omiseChargeId: json['omiseChargeId'] as String?,
        omiseAuthorizeUri: json['omiseAuthorizeUri'] as String?,
      );
}

class ActiveOrderState extends ChangeNotifier {
  static final ActiveOrderState instance = ActiveOrderState._();
  ActiveOrderState._();

  int? _currentShopId;
  int? get currentShopId => _currentShopId;

  void setCurrentShopId(int? id) {
    if (_currentShopId != id) {
      _currentShopId = id;
      notifyListeners();
    }
  }

  final Map<String, ActiveOrderItem> _orders = {};

  /// The order the UI should treat as "current" (tracking, payment, complete).
  String? _primaryOrderId;
  final Set<String> _cancellingOrders = {};
  // Orders the user cancelled themselves. The backend emits the same CANCELED
  // WebSocket frame regardless of who cancelled, so we record user-initiated
  // cancellations here to keep the shop-cancellation page from popping up for
  // them (the user instead sees a dedicated apology page).
  final Set<String> _userCancelledOrderIds = {};

  /// True while [OrderSummaryPage] is mid-checkout (POST in flight). Blocks a
  /// second concurrent placement before the server/local state catches up.
  bool _orderPlacementInFlight = false;

  void beginOrderPlacement() {
    if (_orderPlacementInFlight) return;
    _orderPlacementInFlight = true;
    notifyListeners();
  }

  void endOrderPlacement() {
    if (!_orderPlacementInFlight) return;
    _orderPlacementInFlight = false;
    notifyListeners();
  }

  /// True when [orderId] was cancelled by the user via [cancelActiveOrder]
  /// (as opposed to being cancelled by the restaurant).
  bool wasCancelledByUser(String? orderId) {
    if (orderId == null) return false;
    return _userCancelledOrderIds.contains(orderId.replaceAll('#', ''));
  }

  // Returns only non-terminal orders (not COMPLETED or CANCELLED)
  List<ActiveOrderItem> get activeOrdersList => _orders.values
      .where((o) => o.orderStatus != 4 && o.orderStatus != -1)
      .toList();

  // Returns everything currently tracked
  List<ActiveOrderItem> get allOrdersList => _orders.values.toList();

  ActiveOrderItem? get _primary {
    if (_primaryOrderId != null) {
      return _orders[_primaryOrderId];
    }
    final active = activeOrdersList;
    return active.isNotEmpty ? active.last : null;
  }

  ActiveOrderItem? get primaryOrder => _primary;

  void _purgeTerminalOrders() {
    _orders.removeWhere((id, o) {
      final isTerminal = o.orderStatus == 4 || o.orderStatus == -1;
      if (isTerminal) {
        LalamoveWebViewCache.instance.evict(id);
      }
      return isTerminal;
    });
    if (_primaryOrderId != null && !_orders.containsKey(_primaryOrderId)) {
      _primaryOrderId = activeOrdersList.isNotEmpty
          ? activeOrdersList.last.orderId
          : null;
    }
  }

  void _reassignPrimaryOrderId() {
    if (_primaryOrderId != null && _orders.containsKey(_primaryOrderId)) {
      return;
    }
    final active = activeOrdersList;
    _primaryOrderId = active.isNotEmpty ? active.last.orderId : null;
  }

  // --- Properties & Backward Compatibility ---
  bool get hasActiveOrder =>
      _orderPlacementInFlight || activeOrdersList.isNotEmpty;
  set hasActiveOrder(bool val) {
    /* Legacy compatibility setter */
  }

  /// Whether the user is allowed to start a brand-new checkout.
  bool get canPlaceNewOrder => !hasActiveOrder;

  // Helper to get a specific order (tolerates # prefix / numeric id mismatches).
  ActiveOrderItem? getOrder(String? id) {
    if (id != null) {
      final found = _findTrackedOrder(id);
      if (found != null) return found;
    }
    return _primary;
  }

  String? get orderId => _primaryOrderId ?? _primary?.orderId;
  set orderId(String? val) {
    if (val == null) return;
    if (!_orders.containsKey(val)) {
      _orders[val] = ActiveOrderItem(orderId: val);
      _primaryOrderId ??= val;
      notifyListeners();
    }
  }

  /// Clears in-memory orders when the signed-in user changes. Does not touch
  /// persisted prefs (those are keyed per user id).
  void resetForUserSession() {
    _orders.clear();
    _primaryOrderId = null;
    _userCancelledOrderIds.clear();
    _orderPlacementInFlight = false;
    notifyListeners();
  }

  /// Makes [orderId] the primary tracked order so order screens opened from a
  /// notification deep link show the correct cart and status.
  void focusOrder(String orderId) {
    final item = _findTrackedOrder(orderId);
    if (item == null) return;
    _primaryOrderId = item.orderId;
    saveToPrefs();
    notifyListeners();
  }

  static String _prefsKeyForUser(int? userId) {
    if (userId == null) return 'active_orders_v3_guest';
    return 'active_orders_v3_$userId';
  }

  static String _primaryPrefsKeyForUser(int? userId) {
    if (userId == null) return 'primary_order_id_guest';
    return 'primary_order_id_$userId';
  }

  void setShowUploadSection(bool val, {String? orderId}) {
    final id = orderId ?? this.orderId;
    if (id != null && _orders.containsKey(id)) {
      _orders[id]!.showUploadSection = val;
      saveToPrefs();
      notifyListeners();
    }
  }

  void setPaymentChecking(bool val, {String? orderId}) {
    final id = orderId ?? this.orderId;
    if (id != null && _orders.containsKey(id)) {
      _orders[id]!.isPaymentChecking = val;
      saveToPrefs();
      notifyListeners();
    }
  }

  void setNotifiedSlipRequest(bool val, {String? orderId}) {
    final id = orderId ?? this.orderId;
    if (id != null && _orders.containsKey(id)) {
      _orders[id]!.hasNotifiedSlipRequest = val;
      saveToPrefs();
      notifyListeners();
    }
  }

  String? get storeName => _primary?.storeName;
  String? get restaurantName => _primary?.restaurantName;
  bool get isVerified => _primary?.isVerified ?? false;
  String? get logoPath => _primary?.logoPath;
  String? get estimatedTime => _primary?.estimatedTime;
  set estimatedTime(String? val) {
    if (_primary != null) _primary!.estimatedTime = val;
  }
  String? get restaurantId => _primary?.restaurantId;
  set restaurantId(String? val) {
    if (_primary != null) {
      _primary!.restaurantId = val;
      _primary!.shopId = val;
    }
  }
  String? get statusLabel => _primary?.statusLabel;
  String? get statusLabelMm => _primary?.statusLabelMm;
  int get orderStatus => _primary?.orderStatus ?? 0;
  String? get paymentChannel => _primary?.paymentChannel;
  bool get isCompanySlipPayment => _primary?.isCompanySlipPayment ?? false;
  bool get isOmisePayment => _primary?.isOmisePayment ?? false;
  bool get isCodPayment => _primary?.isCodPayment ?? false;
  bool get isPickupFulfillment => _primary?.isPickupFulfillment ?? false;
  bool get isFlexibleDelivery => _primary?.isFlexibleDelivery ?? false;
  bool get hasDeliveryFeeEstimate =>
      _primary?.hasDeliveryFeeEstimate ?? false;
  bool get hasPrepTimeEstimate => _primary?.hasPrepTimeEstimate ?? false;
  bool get isAwaitingShopConfirmation =>
      _primary?.isAwaitingShopConfirmation ?? false;
  bool get usesPayNowTotal => _primary?.usesPayNowTotal ?? false;
  bool get isReadyForPickup => _primary?.isReadyForPickup ?? false;
  String? get backendStatus => _primary?.backendStatus;
  String? get orderType => _primary?.orderType;
  String? get lastOrderNo => _primary?.lastOrderNo;
  double? get itemPrice => _primary?.itemPrice;
  double? get taxAmount => _primary?.taxAmount;
  double? get totalAmount => _primary?.totalAmount;
  double get discountAmount => _primary?.discountAmount ?? 0;
  double get transactionDiscount => _primary?.transactionDiscount ?? 0;
  bool get hasTransactionDiscount => transactionDiscount > 0;
  String? get displayTransactionDiscount =>
      _primary?.displayTransactionDiscount?.toFormattedPrice();

  bool get isFreeDelivery =>
      _primary?.isFreeDelivery == true ||
      (displayDeliveryFee?.toUpperCase() == 'FREE') ||
      (displayDeliveryFee?.toLowerCase() == 'free');
  bool get hasDiscount => hasAppliedCoupon;
  String? get couponCode => _primary?.couponCode;
  OrderShopCouponInfo? get shopCoupon => _primary?.shopCoupon;
  bool get hasAppliedCoupon => _primary?.hasAppliedCoupon ?? false;
  String? get displayDiscountAmount =>
      _primary?.displayDiscountAmount?.toFormattedPrice();
  String? get couponName => _primary?.couponName;
  double get resolvedTaxAmount => _primary?.resolvedTaxAmount ?? 0;
  double resolvedGrandTotal({double fallbackDeliveryFee = 0}) =>
      _primary?.resolvedGrandTotal(fallbackDeliveryFee: fallbackDeliveryFee) ??
      0;
  double resolvedPayNowTotal({double fallbackDeliveryFee = 0}) =>
      _primary?.resolvedPayNowTotal(fallbackDeliveryFee: fallbackDeliveryFee) ??
      0;
  String? get paymentMethod => _primary?.paymentMethod;
  List<CartItem> get orderItems => _primary?.orderItems ?? [];
  bool get showUploadSection => _primary?.showUploadSection ?? false;
  bool get isPaymentChecking => _primary?.isPaymentChecking ?? false;
  bool get isSlipRequested => _primary?.isSlipRequested ?? false;
  bool get hasNotifiedSlipRequest => _primary?.hasNotifiedSlipRequest ?? false;
  double? get deliveryFee => _primary?.deliveryFee;
  set deliveryFee(double? val) {
    if (_primary != null) _primary!.deliveryFee = val;
  }
  List<LatLng> get routePoints => _primary?.routePoints ?? [];
  double? get routeDistanceKm => _primary?.routeDistanceKm;
  set routeDistanceKm(double? val) {
    if (_primary != null) _primary!.routeDistanceKm = val;
  }
  int? get routeDurationMins => _primary?.routeDurationMins;
  set routeDurationMins(int? val) {
    if (_primary != null) _primary!.routeDurationMins = val;
  }
  String? get riderName => _primary?.riderName;
  String? get deliveryRiderName => riderName;
  String? get riderPhone => _primary?.riderPhone;
  String? get riderProfileUrl => _primary?.riderProfileUrl;
  String? get riderVehicleNumber => _primary?.riderVehicleNumber;
  LatLng? get riderLocation => _primary?.riderLocation;
  double? get riderHeading => _primary?.riderHeading;
  int? get riderRemainingMins => _primary?.riderRemainingMins;
  double? get riderRemainingKm => _primary?.riderRemainingKm;
  bool get isRiderNear => _primary?.isRiderNear ?? false;
  set isRiderNear(bool val) {
    if (_primary != null && _primary!.isRiderNear != val) {
      _primary!.isRiderNear = val;
      notifyListeners();
    }
  }
  bool get hasAlertedRiderNear => _primary?.hasAlertedRiderNear ?? false;
  set hasAlertedRiderNear(bool val) {
    if (_primary != null) _primary!.hasAlertedRiderNear = val;
  }
  String? get deliveryTrackingUrl => _primary?.deliveryTrackingUrl;
  String? get shopPaymentQrUrl => _primary?.shopPaymentQrUrl;
  String? get proofPhotoUrl => _primary?.proofPhotoUrl;
  String? get deliveryProvider => _primary?.deliveryProvider;
  String? get deliveryProviderName => _primary?.deliveryProviderName;
  bool get isLalamoveDelivery => _primary?.isLalamoveDelivery ?? false;
  bool get isOwnFleetDelivery => _primary?.isOwnFleetDelivery ?? false;
  String get displayDeliveryProvider =>
      _primary?.displayDeliveryProvider ??
      (isVerified ? 'Lalamove' : 'Shop Delivery');
  int? get paymentMethodId => _primary?.paymentMethodId;
  String? get paymentMethodImageUrl => _primary?.paymentMethodImageUrl;
  String? get paymentAccountNumber => _primary?.paymentAccountNumber;
  String? get paymentAccountName => _primary?.paymentAccountName;
  bool get taxEnable => _primary?.resolvedTaxEnable ?? true;
  String? get cancelReason => _primary?.cancelReason;
  set cancelReason(String? val) {
    if (_primary != null) _primary!.cancelReason = val;
  }

  // Refined shop details getters
  String? get shopId => _primary?.shopId;
  set shopId(String? val) {
    if (_primary != null) {
      _primary!.shopId = val;
      _primary!.restaurantId = val;
    }
  }
  String? get shopName => _primary?.shopName;
  String? get shopNameEn => _primary?.shopNameEn;
  String? get shopNameMm => _primary?.shopNameMm;
  String? get shopNameTh => _primary?.shopNameTh;
  String get displayShopName => _primary?.displayShopName ?? '';
  String? get shopLogo => _primary?.shopLogo;
  set shopLogo(String? val) {
    if (_primary != null) {
      _primary!.shopLogo = val;
      _primary!.logoPath = val;
      notifyListeners();
    }
  }

  set logoPath(String? val) {
    if (_primary != null) {
      _primary!.logoPath = val;
      _primary!.shopLogo = val;
      notifyListeners();
    }
  }

  String? get shopImageUrl => _primary?.shopImageUrl;
  set shopImageUrl(String? val) {
    if (_primary != null) {
      _primary!.shopImageUrl = val;
      notifyListeners();
    }
  }
  String? get shopPhone => _primary?.shopPhone;
  set shopPhone(String? val) {
    if (_primary != null) _primary!.shopPhone = val;
  }

  // More restored getters/setters for legacy UI
  String? get deliveryAddress => _primary?.deliveryAddress;
  set deliveryAddress(String? val) {
    if (_primary != null) _primary!.deliveryAddress = val;
  }

  String? get restaurantAddress => _primary?.restaurantAddress;
  set restaurantAddress(String? val) {
    if (_primary != null) _primary!.restaurantAddress = val;
  }

  String? get userLocationName => _primary?.userLocationName;
  set userLocationName(String? val) {
    if (_primary != null) _primary!.userLocationName = val;
  }

  LatLng? get restaurantLatLng => _primary?.restaurantLatLng;
  set restaurantLatLng(LatLng? val) {
    if (_primary != null) _primary!.restaurantLatLng = val;
  }

  LatLng? get userLocation => _primary?.userLocation;
  set userLocation(LatLng? val) {
    if (_primary != null) _primary!.userLocation = val;
  }

  String? get displayFoodPrice => _primary?.displayFoodPrice?.toFormattedPrice();
  set displayFoodPrice(String? val) {
    if (_primary != null) _primary!.displayFoodPrice = val;
  }

  String? get displayTaxAmount => _primary?.displayTaxAmount?.toFormattedPrice();
  set displayTaxAmount(String? val) {
    if (_primary != null) _primary!.displayTaxAmount = val;
  }

  String? get displayDeliveryFee {
    final raw = _primary?.displayDeliveryFee;
    if (raw == null) return null;
    if (raw.toUpperCase() == 'FREE' || raw.toLowerCase() == 'free') {
      return raw;
    }
    return raw.toFormattedPrice();
  }
  set displayDeliveryFee(String? val) {
    if (_primary != null) _primary!.displayDeliveryFee = val;
  }

  String? get displayTotalAmount =>
      _primary?.displayTotalAmount?.toFormattedPrice();
  set displayTotalAmount(String? val) {
    if (_primary != null) _primary!.displayTotalAmount = val;
  }

  double? get idleSolidProgress => _primary?.idleSolidProgress;
  set idleSolidProgress(double? val) {
    if (_primary != null) _primary!.idleSolidProgress = val;
  }

  void setActiveOrder({
    required String storeName,
    required String restaurantName,
    String? logoPath,
    String? estimatedTime,
    String? orderId,
    String? restaurantId,
    String? deliveryAddress,
    String? restaurantAddress,
    String? userLocationName,
    LatLng? restaurantLatLng,
    LatLng? userLocation,
    String? orderType,
    String? lastOrderNo,
    bool isFreeDelivery = false,
    bool isVerified = false,
    String? paymentChannel,
    String? preferredOmiseMethod,
  }) {
    // Drop completed/cancelled orders so they cannot hijack the next checkout.
    _purgeTerminalOrders();

    final id =
        orderId ??
        DateTime.now().millisecondsSinceEpoch.toString().substring(7);
    final hasDifferentActiveOrder = activeOrdersList.any(
      (o) => o.orderId != id,
    );
    if (hasDifferentActiveOrder) return;

    _primaryOrderId = id;
    final resolvedLogo = (logoPath != null && logoPath.isNotEmpty) ? _getFullUrl(logoPath) : null;
    _orders[id] = ActiveOrderItem(
      orderId: id,
      storeName: storeName,
      restaurantName: restaurantName,
      logoPath: resolvedLogo,
      shopLogo: resolvedLogo,
      shopImageUrl: resolvedLogo,
      estimatedTime: estimatedTime,
      restaurantId: restaurantId,
      shopId: restaurantId,
      deliveryAddress: deliveryAddress,
      restaurantAddress: restaurantAddress,
      userLocationName: userLocationName,
      restaurantLatLng: restaurantLatLng,
      userLocation: userLocation,
      orderType: orderType,
      lastOrderNo: lastOrderNo,
      isFreeDelivery: isFreeDelivery,
      isVerified: isVerified,
      paymentChannel: paymentChannel != null && paymentChannel.isNotEmpty
          ? paymentChannel
          : (isVerified ? 'COMPANY_SLIP' : paymentChannel),
      preferredOmiseMethod: preferredOmiseMethod,
    );
    saveToPrefs();
    notifyListeners();
  }

  void setOrderDetails({
    required double totalAmount,
    required String paymentMethod,
    required List<CartItem> items,
    double? itemPrice,
    double? taxAmount,
    String? displayTaxAmount,
    bool? taxEnable,
    double? deliveryFee,
    String? displayDeliveryFee,
    int? paymentMethodId,
    String? paymentMethodImageUrl,
    String? paymentChannel,
    String? orderId,
  }) {
    final targetId = orderId ?? this.orderId;
    if (targetId == null || !_orders.containsKey(targetId)) return;

    final item = _orders[targetId]!;
    item.totalAmount = totalAmount;
    if (itemPrice != null) item.itemPrice = itemPrice;
    if (taxAmount != null) item.taxAmount = taxAmount;
    if (displayTaxAmount != null) item.displayTaxAmount = displayTaxAmount;
    if (taxEnable != null) item.taxEnable = taxEnable;
    if (deliveryFee != null && deliveryFee > 0) {
      item.deliveryFee = deliveryFee;
    }
    if (displayDeliveryFee != null && displayDeliveryFee.isNotEmpty) {
      item.displayDeliveryFee = displayDeliveryFee;
    }
    if (paymentChannel == 'COD' || item.paymentChannel == 'COD') {
      item.paymentChannel = 'COD';
    } else if (paymentChannel != null && paymentChannel.isNotEmpty) {
      item.paymentChannel = paymentChannel;
    } else if (item.isVerified && (item.paymentChannel == null || item.paymentChannel!.isEmpty)) {
      item.paymentChannel = 'COMPANY_SLIP';
    }
    item.paymentMethod = paymentMethod;
    item.paymentMethodId = paymentMethodId;
    item.paymentMethodImageUrl = paymentMethodImageUrl;
    if (!item.isCompanySlipPayment &&
        paymentMethodImageUrl != null &&
        paymentMethodImageUrl.isNotEmpty) {
      item.shopPaymentQrUrl ??= paymentMethodImageUrl;
    }
    item.orderItems = List.from(items);

    saveToPrefs();
    notifyListeners();
  }

  /// Marks an active order as verified; preserves explicit paymentChannel (COMPANY_SLIP / OMISE / COD).
  void markOrderVerified(String orderId) {
    final item = _orders[orderId] ?? _orders[orderId.replaceAll('#', '')];
    if (item != null) {
      item.isVerified = true;
      final current = (item.paymentChannel ?? '').toUpperCase();
      if (current != 'COD' && current != 'OMISE' && current != 'COMPANY_SLIP') {
        item.paymentChannel = 'COMPANY_SLIP';
      }
      saveToPrefs();
      notifyListeners();
    }
  }

  /// Records a coupon applied to a pending order during checkout, updating the
  /// stored totals so the tracking screen shows the discounted amount.
  void applyCoupon({
    required double discountAmount,
    required double itemPrice,
    required double taxAmount,
    required double totalAmount,
    required String couponName,
    String? couponCode,
    String? orderId,
  }) {
    final targetId = orderId ?? this.orderId;
    if (targetId == null || !_orders.containsKey(targetId)) return;

    final item = _orders[targetId]!;
    item.discountAmount = discountAmount;
    item.displayDiscountAmount = discountAmount.toFormattedPrice();
    item.couponName = couponName;
    item.couponCode = couponCode;
    item.itemPrice = itemPrice;
    item.taxAmount = taxAmount;
    item.totalAmount = totalAmount;
    item.displayTotalAmount = null;

    saveToPrefs();
    notifyListeners();
  }

  void setOrderStatus(int status, {String? orderId}) {
    final targetId = orderId ?? this.orderId;
    if (targetId == null || !_orders.containsKey(targetId)) return;

    final item = _orders[targetId]!;
    item.orderStatus = status;

    // NOTE: The WebSocket is a shared, app-wide channel — it also carries
    // global admin broadcasts/announcements that must pop "wherever the user
    // is". Its lifecycle is owned by app foreground/background (LifecycleObserver)
    // and auth, NOT by order state. Do not disconnect it here, or broadcasts
    // stop arriving once a user has no active order.

    saveToPrefs();
    notifyListeners();
  }

  Future<void> syncActiveOrder({String? orderId}) async {
    final targetId = orderId ?? _primaryOrderId ?? this.orderId;
    if (targetId == null) return;
    if (!_orders.containsKey(targetId)) return;

    try {
      final sanitizedOrderId = targetId.replaceAll('#', '');
      // Backend: GET /api/user/orders/:id (UserOrdersController.findAwaitingPaymentInfo).
      final response = await ApiClient().dio.get(
        '${ApiClient.apiPrefix}/user/orders/$sanitizedOrderId',
        options: const CacheOptions(
          store: null,
          policy: CachePolicy.refresh,
        ).toOptions(),
      );

      if (response.statusCode == 200 && response.data != null) {
        Map<String, dynamic> data = response.data as Map<String, dynamic>;
        // Unwrap success/data envelope if present
        if (data.containsKey('data') && data['data'] is Map) {
          data = Map<String, dynamic>.from(data['data'] as Map);
        }
        if (OrderOwnership.isForeignOrder(data)) {
          clearOrder(orderId: targetId);
          return;
        }
        data['orderId'] = targetId;
        updateFromSocket(data);
        return;
      }
      if (response.statusCode == 404) {
        await _reconcileOrderAfterDetailNotFound(targetId);
      }
    } on DioException catch (e) {
      if (e.response?.statusCode == 404) {
        await _reconcileOrderAfterDetailNotFound(targetId);
      }
      // Keep local state on transient network/API errors so the Place Order
      // guard stays active while the backend order is still in progress.
    } catch (_) {
      // Same as above — do not clear on unknown failures.
    }
  }

  /// Detail endpoint returned 404 — confirm via the order list before dropping
  /// local state (avoids enabling a second checkout while #2133 is still live).
  Future<void> _reconcileOrderAfterDetailNotFound(String targetId) async {
    final sanitized = targetId.replaceAll('#', '');
    try {
      final all = await OrderRepository().getOrderHistory();
      OrderHistoryDto? match;
      for (final o in all) {
        if (o.id.replaceAll('#', '') == sanitized) {
          match = o;
          break;
        }
      }

      if (match != null && match.ongoing) {
        var item = _findTrackedOrder(targetId);
        if (item == null) {
          item = _buildActiveOrderItemFromHistory(match);
          _orders[item.orderId] = item;
          _primaryOrderId ??= item.orderId;
        } else {
          _applyOrderHistorySnapshot(item, match);
        }
        applyStatusString(item, match.status);
        saveToPrefs();
        notifyListeners();
        return;
      }

      clearOrder(orderId: targetId);
    } catch (_) {
      // List API unavailable — keep the local guard rather than assume gone.
    }
  }

  /// Verifies ownership via the REST API before tracking an order from a push.
  Future<void> adoptOrderIfOwned(String orderId) async {
    final sanitized = orderId.replaceAll('#', '').trim();
    if (sanitized.isEmpty) return;

    try {
      final response = await ApiClient().dio.get(
        '${ApiClient.apiPrefix}/user/orders/$sanitized',
        options: const CacheOptions(
          store: null,
          policy: CachePolicy.refresh,
        ).toOptions(),
      );
      if (response.statusCode != 200 || response.data == null) return;

      Map<String, dynamic> data = response.data as Map<String, dynamic>;
      if (data.containsKey('data') && data['data'] is Map) {
        data = Map<String, dynamic>.from(data['data'] as Map);
      }
      if (OrderOwnership.isForeignOrder(data)) return;

      final id = data['id']?.toString() ?? sanitized;
      if (!_orders.containsKey(id)) {
        _orders[id] = ActiveOrderItem(orderId: id);
        _primaryOrderId ??= id;
      }
      data['orderId'] = id;
      updateFromSocket(data);
      saveToPrefs();
    } catch (_) {
      // Not owned by this account or unreachable — do not track.
    }
  }

  void updateFromSocket(Map<String, dynamic> data) {
    // Handle the server wrapper: { "type": "ORDER_UPDATE", "order": { ... } }
    if (data.containsKey('order') && data['order'] is Map) {
      data = data['order'] as Map<String, dynamic>;
    } else if (data.containsKey('data') && data['data'] is Map) {
      data = data['data'] as Map<String, dynamic>;
    }

    // Skip any non-order WebSocket messages
    final String? msgType = _parseSafeString(data['type']);
    if (msgType != null && msgType != 'ORDER_UPDATE') return;

    // Identify the tracked order (tolerate `#` prefixes and numeric ids).
    final rawId =
        data['orderId']?.toString() ?? data['id']?.toString() ?? orderId;

    if (OrderOwnership.isForeignOrder(data)) {
      if (rawId != null) clearOrder(orderId: rawId);
      return;
    }


    var item = _findTrackedOrder(rawId);
    if (item == null) {
      if (OrderOwnership.isForeignOrder(data)) return;
      final id = rawId;
      if (id == null || id.isEmpty) return;
      _orders[id] = ActiveOrderItem(orderId: id);
      _primaryOrderId ??= id;
      item = _orders[id];
      // The WS payload might be a partial update (e.g. status only).
      // Trigger a full REST sync in the background to backfill missing fields.
      Future.microtask(() => syncActiveOrder(orderId: id));
    }
    if (item == null) return;

    if (data['deliveryFee'] != null) {
      final fee = _parseSafeDouble(data['deliveryFee']);
      if (fee != null) item.deliveryFee = fee;
    }
    if (data['itemPrice'] != null) {
      item.itemPrice = _parseSafeDouble(data['itemPrice']);
    }
    if (data['taxAmount'] != null) {
      item.taxAmount = _parseSafeDouble(data['taxAmount']);
    }
    if (data['totalAmount'] != null) {
      item.totalAmount = _parseSafeDouble(data['totalAmount']);
    }
    if (data['discountAmount'] != null) {
      item.discountAmount = _parseSafeDouble(data['discountAmount']);
    }
    if (data['displayDiscountAmount'] != null) {
      item.displayDiscountAmount =
          _parseSafeString(data['displayDiscountAmount']);
    }
    if (data['transactionDiscount'] != null) {
      item.transactionDiscount = _parseSafeDouble(data['transactionDiscount']);
    }
    if (data['displayTransactionDiscount'] != null) {
      item.displayTransactionDiscount =
          _parseSafeString(data['displayTransactionDiscount']);
    }
    if (data['shopCoupon'] is Map) {
      final coupon = Map<String, dynamic>.from(data['shopCoupon'] as Map);
      item.shopCoupon = OrderShopCouponInfo.fromJson(coupon);
      item.couponName = _parseSafeString(coupon['name']) ?? item.couponName;
      item.couponCode = _parseSafeString(coupon['code']) ?? item.couponCode;
      final couponDiscount = _parseSafeDouble(coupon['discountAmount']);
      if (couponDiscount != null && couponDiscount > 0) {
        item.discountAmount = couponDiscount;
      }
    }
    if (data['taxEnable'] != null) {
      item.taxEnable = data['taxEnable'] == true;
    } else if (data['shop'] is Map &&
        (data['shop'] as Map)['taxEnable'] != null) {
      item.taxEnable = (data['shop'] as Map)['taxEnable'] == true;
    } else if (item.taxAmount != null &&
        item.itemPrice != null &&
        item.itemPrice! > 0) {
      item.taxEnable = item.taxAmount! > 0;
    }
    final driverMap = (data['driver'] is Map ? data['driver'] as Map : null) ??
        (data['lalamove'] is Map && (data['lalamove'] as Map)['driver'] is Map
            ? (data['lalamove'] as Map)['driver'] as Map
            : null) ??
        (data['delivery'] is Map && (data['delivery'] as Map)['driver'] is Map
            ? (data['delivery'] as Map)['driver'] as Map
            : null) ??
        (data['rider'] is Map ? data['rider'] as Map : null);

    final rawLalamoveId = _parseSafeString(data['lalamoveOrderId']);
    if (rawLalamoveId != null && rawLalamoveId.isNotEmpty) {
      item.lalamoveOrderId = rawLalamoveId;
    }
    final rawLalamoveStatus = _parseSafeString(data['lalamoveStatus'])?.toUpperCase();
    if (rawLalamoveStatus != null && rawLalamoveStatus.isNotEmpty) {
      item.lalamoveStatus = rawLalamoveStatus;
    }
    if (data['isLalamove'] == true ||
        (rawLalamoveId != null && rawLalamoveId.isNotEmpty) ||
        (rawLalamoveStatus != null && rawLalamoveStatus.isNotEmpty)) {
      item.deliveryProvider = 'LALAMOVE';
      item.deliveryProviderName = 'Lalamove';
    }
    final isDriverCancelledOrSearching =
        data['isDriverCancelled'] == true ||
        rawLalamoveStatus == 'ASSIGNING_DRIVER' ||
        rawLalamoveStatus == 'REJECTED' ||
        rawLalamoveStatus == 'CANCELED' ||
        rawLalamoveStatus == 'CANCELLED' ||
        rawLalamoveStatus == 'EXPIRED';

    if (isDriverCancelledOrSearching) {
      item.riderName = null;
      item.riderPhone = null;
      item.riderProfileUrl = null;
      item.riderVehicleNumber = null;
      item.riderLocation = null;
      item.riderHeading = null;
      item.isRiderNear = false;
      item.riderRemainingMins = null;
      item.riderRemainingKm = null;
    } else {
      final riderNameCandidate = _parseSafeString(
        data['riderName'] ??
            data['rider_name'] ??
            data['driverName'] ??
            data['driver_name'] ??
            data['deliveryRiderName'] ??
            data['delivery_rider_name'] ??
            (driverMap != null
                ? (driverMap['name'] ??
                    driverMap['driverName'] ??
                    driverMap['fullName'] ??
                    driverMap['driver_name'])
                : null),
      );
      if (riderNameCandidate != null && riderNameCandidate.isNotEmpty) {
        item.riderName = riderNameCandidate;
      }

      final phoneCandidate = data['riderPhone'] ??
          data['rider_phone'] ??
          data['driverPhone'] ??
          data['driver_phone'] ??
          data['driverMobile'] ??
          data['deliveryPhoneNo'] ??
          data['delivery_phone_no'] ??
          (driverMap != null
              ? (driverMap['phone'] ??
                  driverMap['contactNumber'] ??
                  driverMap['mobile'] ??
                  driverMap['phoneNumber'] ??
                  driverMap['phone_number'] ??
                  driverMap['contact'])
              : null);
      if (phoneCandidate != null) {
        item.riderPhone = _parseSafeString(phoneCandidate);
      }

      final profileCandidate = _parseSafeString(
        data['riderProfileUrl'] ??
            data['rider_profile_url'] ??
            data['driverProfileUrl'] ??
            data['driver_profile_url'] ??
            data['driverPhoto'] ??
            data['driver_photo'] ??
            data['driverAvatar'] ??
            data['driver_avatar'] ??
            data['riderPhoto'] ??
            data['rider_photo'] ??
            (driverMap != null
                ? (driverMap['profileUrl'] ??
                    driverMap['photo'] ??
                    driverMap['avatar'] ??
                    driverMap['picture'] ??
                    driverMap['image'] ??
                    driverMap['imageUrl'])
                : null),
      );
      if (profileCandidate != null && profileCandidate.isNotEmpty) {
        item.riderProfileUrl = profileCandidate;
      }

      final vehicleCandidate = _parseSafeString(
        data['riderVehicleNumber'] ??
            data['rider_vehicle_number'] ??
            data['driverVehicleNumber'] ??
            data['driver_vehicle_number'] ??
            data['deliveryCycleNo'] ??
            data['delivery_cycle_no'] ??
            data['vehiclePlate'] ??
            data['vehicle_plate'] ??
            data['licensePlate'] ??
            data['license_plate'] ??
            data['plateNumber'] ??
            data['plate_number'] ??
            (driverMap != null
                ? (driverMap['vehicleNo'] ??
                    driverMap['vehicle_no'] ??
                    driverMap['plateNumber'] ??
                    driverMap['plate_number'] ??
                    driverMap['licensePlate'] ??
                    driverMap['license_plate'] ??
                    driverMap['plate'] ??
                    driverMap['vehicleNumber'] ??
                    driverMap['vehicleType'] ??
                    driverMap['vehicle'])
                : null),
      );
      if (vehicleCandidate != null && vehicleCandidate.isNotEmpty) {
        item.riderVehicleNumber = vehicleCandidate;
      }

      // Driver live coordinates & heading from WebSocket / Lalamove
      final rawDriverLat = data['driverLat'] ??
          data['driverLatitude'] ??
          data['riderLat'] ??
          data['riderLatitude'];
      final rawDriverLon = data['driverLon'] ??
          data['driverLng'] ??
          data['driverLongitude'] ??
          data['riderLon'] ??
          data['riderLng'] ??
          data['riderLongitude'];
      final parsedDLat = _parseSafeDouble(rawDriverLat);
      final parsedDLon = _parseSafeDouble(rawDriverLon);

      if (parsedDLat != null && parsedDLon != null && parsedDLat != 0 && parsedDLon != 0) {
        item.riderLocation = LatLng(parsedDLat, parsedDLon);
      } else if (data['driverLocation'] is Map) {
        final loc = data['driverLocation'] as Map;
        final lat = _parseSafeDouble(loc['lat'] ?? loc['latitude']);
        final lon = _parseSafeDouble(loc['lng'] ?? loc['lon'] ?? loc['longitude']);
        if (lat != null && lon != null && lat != 0 && lon != 0) {
          item.riderLocation = LatLng(lat, lon);
        }
      } else if (data['riderLocation'] is Map) {
        final loc = data['riderLocation'] as Map;
        final lat = _parseSafeDouble(loc['lat'] ?? loc['latitude']);
        final lon = _parseSafeDouble(loc['lng'] ?? loc['lon'] ?? loc['longitude']);
        if (lat != null && lon != null && lat != 0 && lon != 0) {
          item.riderLocation = LatLng(lat, lon);
        }
      }

      final rawHeading = data['driverHeading'] ?? data['riderHeading'] ?? data['heading'];
      final parsedHeading = _parseSafeDouble(rawHeading);
      if (parsedHeading != null) {
        item.riderHeading = parsedHeading;
      }
      if (data['isRiderNear'] == true || data['isNear'] == true) {
        item.isRiderNear = true;
      }
      if (data['remainingMins'] != null) {
        item.riderRemainingMins = (data['remainingMins'] as num).toInt();
      } else if (data['riderRemainingMins'] != null) {
        item.riderRemainingMins = (data['riderRemainingMins'] as num).toInt();
      }
      if (data['remainingKm'] != null) {
        item.riderRemainingKm = (data['remainingKm'] as num).toDouble();
      } else if (data['riderRemainingKm'] != null) {
        item.riderRemainingKm = (data['riderRemainingKm'] as num).toDouble();
      }
    }
    if (data['routeDurationMins'] != null) {
      item.routeDurationMins = (data['routeDurationMins'] as num).toInt();
    } else if (data['durationMins'] != null) {
      item.routeDurationMins = (data['durationMins'] as num).toInt();
    }
    if (data['estimatedTime'] != null) {
      item.estimatedTime = _parseSafeString(data['estimatedTime']);
    } else if (item.routeDurationMins != null && (item.estimatedTime == null || item.estimatedTime!.isEmpty)) {
      item.estimatedTime = '${item.routeDurationMins} mins';
    }

    // Shop contact number. The backend exposes it under a few shapes depending
    // on the endpoint (flat field or nested `shop` object), so try each.
    final shopMapForPhone = data['shop'];
    final restMapForPhone = data['restaurant'];
    final parsedShopPhone = _parseSafeString(
      data['shopPhone'] ??
          data['shopPhoneNo'] ??
          data['restaurantPhone'] ??
          data['storePhone'] ??
          data['phone'] ??
          (shopMapForPhone is Map ? shopMapForPhone['phone'] : null) ??
          (restMapForPhone is Map ? restMapForPhone['phone'] : null),
    );
    if (parsedShopPhone != null && parsedShopPhone.isNotEmpty) {
      item.shopPhone = parsedShopPhone;
    }
    if (data['deliveryCycleNo'] != null) {
      item.riderVehicleNumber = _parseSafeString(data['deliveryCycleNo']);
    } else if (data['driver'] != null) {
      item.riderVehicleNumber = _parseSafeString(data['driver']['vehicleNo']);
    }
    final waitMins = data['waitingTimeMinutes'] != null
        ? _parseSafeInt(data['waitingTimeMinutes'])
        : null;
    if (waitMins != null && waitMins > 0) {
      item.estimatedTime = '$waitMins mins';
    }

    final lalamoveMap = data['lalamove'] is Map ? data['lalamove'] as Map : null;
    final deliveryMap = data['delivery'] is Map ? data['delivery'] as Map : null;
    var trackingUrl = _parseSafeString(
      data['deliveryTrackingUrl'] ??
          data['delivery_tracking_url'] ??
          data['trackingUrl'] ??
          data['tracking_url'] ??
          data['shareLink'] ??
          data['share_link'] ??
          data['lalamoveShareLink'] ??
          data['lalamove_share_link'] ??
          (lalamoveMap != null
              ? (lalamoveMap['shareLink'] ??
                  lalamoveMap['share_link'] ??
                  lalamoveMap['trackingUrl'] ??
                  lalamoveMap['tracking_url'])
              : null) ??
          (deliveryMap != null
              ? (deliveryMap['shareLink'] ??
                  deliveryMap['share_link'] ??
                  deliveryMap['deliveryTrackingUrl'] ??
                  deliveryMap['trackingUrl'] ??
                  deliveryMap['tracking_url'])
              : null),
    );
    if (trackingUrl != null && trackingUrl.isNotEmpty) {
      if (!trackingUrl.startsWith('http://') &&
          !trackingUrl.startsWith('https://')) {
        trackingUrl = 'https://$trackingUrl';
      }
      if (_isValidUrl(trackingUrl)) {
        item.deliveryTrackingUrl = trackingUrl;
      }
    }

    final qrUrl = _parseSafeString(data['shopPaymentQrUrl']);
    if (qrUrl != null && qrUrl.isNotEmpty) {
      final fullQr = _getFullUrl(qrUrl);
      if (_isValidUrl(fullQr)) item.shopPaymentQrUrl = fullQr;
    } else if (data.containsKey('shopPaymentQrUrl') &&
        (data['paymentChannel']?.toString().toUpperCase() == 'COMPANY_SLIP' ||
            item.isCompanySlipPayment)) {
      item.shopPaymentQrUrl = null;
    }

    final companyPaymentMap = data['companyPayment'] is Map
        ? data['companyPayment'] as Map
        : null;
    final rawCompanyQrPayload = _parseSafeString(
      data['companyQrPayload'] ??
          data['company_qr_payload'] ??
          data['qrPayload'] ??
          data['qr_payload'] ??
          data['promptpayPayload'] ??
          (companyPaymentMap != null
              ? (companyPaymentMap['qrPayload'] ??
                  companyPaymentMap['qr_payload'] ??
                  companyPaymentMap['companyQrPayload'] ??
                  companyPaymentMap['promptpayPayload'] ??
                  companyPaymentMap['payload'])
              : null),
    );
    if (rawCompanyQrPayload != null && rawCompanyQrPayload.isNotEmpty) {
      item.companyQrPayload = rawCompanyQrPayload;
    }

    final accNumber = _parseSafeString(data['paymentAccountNumber'] ?? data['shopPaymentAccountNumber'] ?? data['accountNumber']);
    if (accNumber != null && accNumber.isNotEmpty) item.paymentAccountNumber = accNumber;
    
    final accName = _parseSafeString(data['paymentAccountName'] ?? data['shopPaymentAccountName'] ?? data['accountName']);
    if (accName != null && accName.isNotEmpty) item.paymentAccountName = accName;

    final pm = data['paymentMethod'] ?? data['shopPaymentMethod'];
    if (pm is Map) {
      final pmQr = _parseSafeString(pm['qr'] ?? pm['qrImageUrl']);
      if (pmQr != null && pmQr.isNotEmpty) {
        final fullPmQr = _getFullUrl(pmQr);
        if (_isValidUrl(fullPmQr)) item.shopPaymentQrUrl = fullPmQr;
      }

      final pmIcon = _parseSafeString(
        pm['iconUrl'] ??
            (pm['paymentMethod'] is Map ? (pm['paymentMethod'] as Map)['iconUrl'] : null),
      );
      if (pmIcon != null && pmIcon.isNotEmpty) {
        final fullPmIcon = _getFullUrl(pmIcon);
        if (_isValidUrl(fullPmIcon)) item.paymentMethodImageUrl = fullPmIcon;
      }

      final pmAccNumber = _parseSafeString(pm['accountNumber']);
      if (pmAccNumber != null && pmAccNumber.isNotEmpty) item.paymentAccountNumber = pmAccNumber;

      final pmAccName = _parseSafeString(pm['accountName']);
      if (pmAccName != null && pmAccName.isNotEmpty) item.paymentAccountName = pmAccName;
    }

    final pChannel = _parseSafeString(data['paymentChannel'] ?? data['payment_channel']);
    if (pChannel?.toUpperCase() == 'COD' || item.paymentChannel == 'COD') {
      item.paymentChannel = 'COD';
    } else if (pChannel != null && pChannel.isNotEmpty) {
      item.paymentChannel = pChannel.toUpperCase();
    } else if (item.isVerified && (item.paymentChannel == null || item.paymentChannel!.isEmpty)) {
      item.paymentChannel = 'COMPANY_SLIP';
    }

    final rawProof = data['proofPhotoUrl'] ??
        data['proof_photo_url'] ??
        data['deliveryProofUrl'] ??
        (data['pod'] is Map ? (data['pod'] as Map)['image'] : null) ??
        data['podImage'] ??
        data['podUrl'];
    final proofUrl = _parseSafeString(rawProof);
    if (proofUrl != null && proofUrl.isNotEmpty) {
      item.proofPhotoUrl = _getFullUrl(proofUrl);
    }

    final rawProvider = _parseSafeString(data['deliveryProvider'] ?? data['delivery_provider']);
    if (rawProvider != null && rawProvider.isNotEmpty) {
      item.deliveryProvider = rawProvider;
    }
    final rawProviderName = _parseSafeString(data['deliveryProviderName'] ?? data['delivery_provider_name']);
    if (rawProviderName != null && rawProviderName.isNotEmpty) {
      item.deliveryProviderName = rawProviderName;
    }

    final shopMapForLogo = data['shop'] is Map ? Map<String, dynamic>.from(data['shop'] as Map) : null;
    final restMapForLogo = data['restaurant'] is Map ? Map<String, dynamic>.from(data['restaurant'] as Map) : null;
    final parsedShopLogo = _parseSafeString(
      data['logoPath'] ??
          data['shopLogo'] ??
          data['shop_logo'] ??
          data['logoUrl'] ??
          data['logo_url'] ??
          data['shopImageUrl'] ??
          data['shop_image_url'] ??
          data['coverUrl'] ??
          data['cover_url'] ??
          data['imageUrl'] ??
          data['image_url'] ??
          data['restaurantLogo'] ??
          data['restaurant_logo'] ??
          (shopMapForLogo != null
              ? (ShopImageResolver.resolveShopAvatarFromJson(shopMapForLogo) ??
                  shopMapForLogo['logoUrl'] ??
                  shopMapForLogo['logo'] ??
                  shopMapForLogo['shopLogo'] ??
                  shopMapForLogo['logoPath'] ??
                  shopMapForLogo['imageUrl'] ??
                  shopMapForLogo['coverUrl'])
              : null) ??
          (restMapForLogo != null
              ? (ShopImageResolver.resolveShopAvatarFromJson(restMapForLogo) ??
                  restMapForLogo['logoUrl'] ??
                  restMapForLogo['logo'] ??
                  restMapForLogo['imageUrl'] ??
                  restMapForLogo['coverUrl'])
              : null),
    );
    if (parsedShopLogo != null && parsedShopLogo.isNotEmpty) {
      final fullLogo = _getFullUrl(parsedShopLogo);
      item.logoPath = fullLogo;
      item.shopLogo = fullLogo;
      item.shopImageUrl ??= fullLogo;
    }

    final parsedShopNameEn = _parseSafeString(
      data['shopNameEn'] ??
          data['shopName'] ??
          (data['shop'] is Map
              ? (data['shop'] as Map)['nameEn'] ?? (data['shop'] as Map)['name']
              : null),
    );
    if (parsedShopNameEn != null &&
        parsedShopNameEn.isNotEmpty &&
        parsedShopNameEn != 'Shop') {
      item.shopNameEn = parsedShopNameEn;
      item.shopName = parsedShopNameEn;
      item.restaurantName = parsedShopNameEn;
      item.storeName = parsedShopNameEn;
    }

    final rawVerified = data['isVerified'] ??
        data['isVerifiedShop'] ??
        (data['shop'] is Map ? (data['shop'] as Map)['isVerified'] : null);
    final parsedVerified = rawVerified is bool
        ? rawVerified
        : (rawVerified == 1 ? true : null);
    if (parsedVerified == true) {
      item.isVerified = true;
    } else if (parsedVerified == false && !item.isLalamoveDelivery) {
      item.isVerified = false;
    }
    if (pChannel?.toUpperCase() == 'COD' || item.paymentChannel == 'COD') {
      item.paymentChannel = 'COD';
    } else if (pChannel != null && pChannel.isNotEmpty) {
      item.paymentChannel = pChannel.toUpperCase();
    } else if (item.isVerified && (item.paymentChannel == null || item.paymentChannel!.isEmpty)) {
      item.paymentChannel = 'COMPANY_SLIP';
    } else {
      item.paymentChannel ??= 'SLIP';
    }

    if (data['orderDeliveryType'] != null) {
      item.orderDeliveryType = _parseSafeString(data['orderDeliveryType']);
    }
    if (data['deliveryType'] != null) {
      item.deliveryType = _parseSafeString(data['deliveryType']);
    }
    if (data['orderType'] != null) {
      item.orderType = _parseSafeString(data['orderType']);
    }
    if (!item.isPickupFulfillment &&
        item.orderStatus >= 2 &&
        item.orderStatus < 4 &&
        LalamoveWebViewCache.isLalamoveShareUrl(item.deliveryTrackingUrl)) {
      LalamoveWebViewCache.instance.prewarm(
        orderId: item.orderId,
        trackingUrl: item.deliveryTrackingUrl!,
      );
    }
    if (data['lastOrderNo'] != null) {
      item.lastOrderNo = _parseSafeString(data['lastOrderNo']);
    }

    if (data['statusLabel'] != null) {
      item.statusLabel = _parseSafeString(data['statusLabel']);
    }
    if (data['statusLabelMm'] != null) {
      item.statusLabelMm = _parseSafeString(data['statusLabelMm']);
    }
    if (data['statusLabelTh'] != null) {
      item.statusLabelTh = _parseSafeString(data['statusLabelTh']);
    }

    if (data['paymentMethod'] != null) {
      if (data['paymentMethod'] is String) {
        item.paymentMethod = data['paymentMethod'] as String;
      } else if (data['paymentMethod'] is Map) {
        item.paymentMethod = _parseSafeString(
          data['paymentMethod']['name'] ?? data['paymentMethod']['code'],
        );
      }
    }

    if (data['displayFoodPrice'] != null) {
      item.displayFoodPrice = _parseSafeString(data['displayFoodPrice']);
    }
    if (data['displayTaxAmount'] != null) {
      item.displayTaxAmount = _parseSafeString(data['displayTaxAmount']);
    }
    if (data['displayDeliveryFee'] != null) {
      final display = _parseSafeString(data['displayDeliveryFee']);
      final fee = item.deliveryFee ?? _parseSafeDouble(data['deliveryFee']);
      final isFree = data['isFreeDelivery'] == true ||
          (display?.toUpperCase() == 'FREE') ||
          (display?.toLowerCase() == 'free');
      if (isFree || (fee != null && fee > 0)) {
        item.displayDeliveryFee = display;
      }
    }
    if (data['isFreeDelivery'] != null) {
      item.isFreeDelivery = data['isFreeDelivery'] == true;
    } else if ((item.displayDeliveryFee ?? '').toUpperCase() == 'FREE' ||
        (item.displayDeliveryFee ?? '').toLowerCase() == 'free') {
      item.isFreeDelivery = true;
    }
    if (data['displayTotalAmount'] != null) {
      item.displayTotalAmount = _parseSafeString(data['displayTotalAmount']);
    }
    if (item.displayFoodPrice == null && item.itemPrice != null) {
      item.displayFoodPrice = '฿${item.itemPrice}';
    }

    final parsedDeliveryAddress = parseDeliveryAddressValue(
      data['deliveryAddress'],
    );
    if (parsedDeliveryAddress != null) {
      item.deliveryAddress = parsedDeliveryAddress;
    }
    if (data['restaurantAddress'] != null) {
      item.restaurantAddress = _parseSafeString(data['restaurantAddress']);
    }
    if (data['userLocationName'] != null) {
      item.userLocationName = _parseSafeString(data['userLocationName']);
    }

    final rawShopLat = data['restaurantLatitude'] ??
        data['restaurantLat'] ??
        data['shopLatitude'] ??
        data['shopLat'] ??
        (data['shop'] is Map ? (data['shop'] as Map)['latitude'] ?? (data['shop'] as Map)['lat'] : null) ??
        (data['restaurant'] is Map ? (data['restaurant'] as Map)['latitude'] ?? (data['restaurant'] as Map)['lat'] : null);
    final rawShopLon = data['restaurantLongitude'] ??
        data['restaurantLng'] ??
        data['restaurantLon'] ??
        data['shopLongitude'] ??
        data['shopLng'] ??
        data['shopLon'] ??
        (data['shop'] is Map ? (data['shop'] as Map)['longitude'] ?? (data['shop'] as Map)['lng'] ?? (data['shop'] as Map)['lon'] : null) ??
        (data['restaurant'] is Map ? (data['restaurant'] as Map)['longitude'] ?? (data['restaurant'] as Map)['lng'] ?? (data['restaurant'] as Map)['lon'] : null);
    if (rawShopLat != null && rawShopLon != null) {
      final sLat = _parseSafeDouble(rawShopLat);
      final sLon = _parseSafeDouble(rawShopLon);
      if (sLat != null && sLon != null && sLat != 0 && sLon != 0) {
        item.restaurantLatLng = LatLng(sLat, sLon);
      }
    }

    final rawCustLat = data['customerLatitude'] ??
        data['customerLat'] ??
        data['userLat'] ??
        data['userLatitude'] ??
        data['lat'] ??
        data['latitude'] ??
        (data['deliveryAddress'] is Map ? (data['deliveryAddress'] as Map)['latitude'] ?? (data['deliveryAddress'] as Map)['lat'] : null);
    final rawCustLon = data['customerLongitude'] ??
        data['customerLng'] ??
        data['customerLon'] ??
        data['userLng'] ??
        data['userLon'] ??
        data['userLongitude'] ??
        data['lon'] ??
        data['lng'] ??
        data['longitude'] ??
        (data['deliveryAddress'] is Map ? (data['deliveryAddress'] as Map)['longitude'] ?? (data['deliveryAddress'] as Map)['lng'] ?? (data['deliveryAddress'] as Map)['lon'] : null);
    if (rawCustLat != null && rawCustLon != null) {
      final cLat = _parseSafeDouble(rawCustLat);
      final cLon = _parseSafeDouble(rawCustLon);
      if (cLat != null && cLon != null && cLat != 0 && cLon != 0) {
        item.userLocation = LatLng(cLat, cLon);
      }
    }

    if (data['cancelReason'] != null) {
      item.cancelReason = _parseSafeString(data['cancelReason']);
    }

    if (data['reviseItems'] != null) {
      final revisePayload = ReviseReasonParser.parseReviseItemsPayload(
        data['reviseItems'],
      );
      if (revisePayload.names.isNotEmpty) {
        item.unavailableItemNames = revisePayload.names;
      }
      if (revisePayload.reason != null && revisePayload.reason!.isNotEmpty) {
        item.unavailableItemReason = revisePayload.reason;
      }
    }

    // Rebuild the editable order items from the backend payload so the revise
    // flow has data even after a cold start (checkout state is gone by then).
    // Only overwrite when the payload actually carries items, to avoid wiping
    // a locally-populated list with an empty array.
    final parsedItems = _parseOrderItems(data['items'], item);
    if (parsedItems.isNotEmpty) {
      item.orderItems = parsedItems;
    }

    // Refined shop fields
    final rawShopId = data['shopId'] ??
        data['shop_id'] ??
        data['restaurantId'] ??
        data['restaurant_id'] ??
        (data['shop'] is Map ? (data['shop'] as Map)['id'] : null) ??
        (data['restaurant'] is Map ? (data['restaurant'] as Map)['id'] : null);
    if (rawShopId != null) {
      final sId = _parseSafeString(rawShopId);
      item.shopId = sId;
      item.restaurantId = sId;
    }
    if (data['shopNameEn'] != null) {
      final name = _parseSafeString(data['shopNameEn']);
      if (name != null && name.isNotEmpty && name != 'Shop') {
        item.shopNameEn = name;
      }
    } else if (data['shopName'] != null) {
      final name = _parseSafeString(data['shopName']);
      if (name != null && name.isNotEmpty && name != 'Shop') {
        item.shopNameEn = name;
      }
    } else if (data['shop'] is Map) {
      final shopMap = Map<String, dynamic>.from(data['shop'] as Map);
      final nestedName = _parseSafeString(shopMap['nameEn'] ?? shopMap['name']);
      if (nestedName != null && nestedName.isNotEmpty && nestedName != 'Shop') {
        item.shopNameEn = nestedName;
        item.shopName = nestedName;
        item.restaurantName = nestedName;
        item.storeName = nestedName;
      }
      final nestedMm = _parseSafeString(shopMap['nameMm']);
      if (nestedMm != null && nestedMm.isNotEmpty) item.shopNameMm = nestedMm;
      final nestedTh = _parseSafeString(shopMap['nameTh']);
      if (nestedTh != null && nestedTh.isNotEmpty) item.shopNameTh = nestedTh;
    }
    if (data['shopName'] != null) {
      final name = _parseSafeString(data['shopName']);
      if (name != null && name.isNotEmpty && name != 'Shop') {
        item.shopName = name;
      }
    }
    if (data['shopNameMM'] != null || data['shopNameMm'] != null) {
      item.shopNameMm = _parseSafeString(
        data['shopNameMM'] ?? data['shopNameMm'],
      );
    }
    if (data['shopNameTh'] != null || data['shopNameTH'] != null) {
      item.shopNameTh = _parseSafeString(
        data['shopNameTh'] ?? data['shopNameTH'],
      );
    }

    // Improved image mapping with fallbacks
    if (item.shopLogo == null || item.shopLogo!.isEmpty) {
      final fallbackLogo = data['shopLogo'] ?? data['logoPath'];
      if (fallbackLogo != null) {
        item.shopLogo = _getFullUrl(_parseSafeString(fallbackLogo));
        item.logoPath = item.shopLogo; // Sync legacy field
      }
    }

    final shopMap = data['shop'];
    final rawImage =
        data['shopImageUrl'] ??
        data['shopLogo'] ??
        data['logoPath'] ??
        data['logoUrl'] ??
        data['coverUrl'] ??
        data['imageUrl'] ??
        (shopMap is Map<String, dynamic>
            ? ShopImageResolver.resolveShopAvatarFromJson(shopMap)
            : null);
    if (rawImage != null) {
      item.shopImageUrl = _getFullUrl(_parseSafeString(rawImage));
    }
    if (item.logoPath == null || item.logoPath!.isEmpty) {
      item.logoPath = item.shopLogo ?? item.shopImageUrl;
    }
    if (item.shopLogo == null || item.shopLogo!.isEmpty) {
      item.shopLogo = item.logoPath ?? item.shopImageUrl;
    }
    if (item.shopImageUrl == null || item.shopImageUrl!.isEmpty) {
      item.shopImageUrl = item.shopLogo ?? item.logoPath;
    }

    // Handle ongoing status
    if (data.containsKey('ongoing')) {
      final isOngoing = data['ongoing'] as bool?;
      if (isOngoing == false) {
        // We don't remove it immediately to allow UI to show completion,
        // but it will be filtered out next time or handled by UI
      }
    }

    final String? statusStr = _parseSafeString(
      data['statusName'] ?? data['status'],
    );
    if (statusStr != null) {
      applyStatusString(
        item,
        statusStr,
        reviseReason: _parseSafeString(data['reviseReason']),
      );
    } else if (data['orderStatus'] != null) {
      item.orderStatus = data['orderStatus'] as int;
    }

    // The shared WebSocket stays connected for the whole foreground session so
    // global broadcasts/announcements keep arriving even after orders finish.
    // (Connection lifecycle is managed by LifecycleObserver + auth.)

    saveToPrefs();
    notifyListeners();
  }

  double? _parseSafeDouble(dynamic value) {
    if (value == null) return null;
    if (value is num) return value.toDouble();
    if (value is String) return double.tryParse(value);
    return null;
  }

  ActiveOrderItem? _findTrackedOrder(String? rawId) {
    if (rawId == null) return null;
    final id = rawId.toString();
    if (_orders.containsKey(id)) return _orders[id];
    final sanitized = id.replaceAll('#', '');
    if (_orders.containsKey(sanitized)) return _orders[sanitized];
    for (final entry in _orders.entries) {
      if (entry.key.replaceAll('#', '') == sanitized) return entry.value;
    }
    return null;
  }

  String? _parseSafeString(dynamic value) {
    if (value == null) return null;
    if (value is String) return value;
    if (value is Map) {
      return value['name']?.toString() ??
          value['label']?.toString() ??
          value['status']?.toString();
    }
    return value.toString();
  }

  /// Maps a backend order `items[]` payload into [CartItem]s for the revise
  /// flow. Handles both the enriched shape (from `mapOrder`: `menuItemName`,
  /// `menuItemImageUrl`, `selectedOptions[]`) and the raw shape (from
  /// `findAwaitingPaymentInfo`: `menuItemId`, `quantity`, `price`, ...).
  List<CartItem> _parseOrderItems(dynamic raw, ActiveOrderItem order) {
    if (raw is! List || raw.isEmpty) return const [];

    final result = <CartItem>[];
    for (var i = 0; i < raw.length; i++) {
      final entry = raw[i];
      if (entry is! Map) continue;
      final map = Map<String, dynamic>.from(entry);

      final menuItemId = _parseSafeInt(map['menuItemId']);
      if (menuItemId == null) continue;

      final menuItem = map['menuItem'] is Map
          ? Map<String, dynamic>.from(map['menuItem'] as Map)
          : const <String, dynamic>{};

      final nameEn =
          _parseSafeString(
            map['menuItemName'] ?? menuItem['nameEn'] ?? menuItem['name'],
          ) ??
          'Item';
      final nameMm = _parseSafeString(
        map['menuItemNameMm'] ?? menuItem['nameMm'],
      );
      final nameTh = _parseSafeString(
        map['menuItemNameTh'] ?? menuItem['nameTh'],
      );
      final imageUrl = _getFullUrl(
        _parseSafeString(
          map['menuItemImageUrl'] ?? map['imageUrl'] ?? menuItem['imageUrl'],
        ),
      );
      final price = _parseSafeDouble(map['price']) ?? 0;
      final quantity = _parseSafeInt(map['quantity']) ?? 1;

      // selectedOptions[] → option ids used when re-submitting the order.
      final optionIds = <int>[];
      final selectedOptions = map['selectedOptions'];
      if (selectedOptions is List) {
        for (final opt in selectedOptions) {
          if (opt is Map) {
            final id = _parseSafeInt(opt['menuItemOptionId']);
            if (id != null) optionIds.add(id);
          }
        }
      }

      result.add(
        CartItem(
          id: _parseSafeString(map['id']) ?? '$menuItemId-$i',
          menuItemId: menuItemId,
          restaurantId: order.shopId ?? order.restaurantId ?? '',
          titleKey: nameEn,
          titleEn: nameEn,
          titleMm: nameMm,
          titleTh: nameTh,
          price: price,
          total: price * quantity,
          imagePath: imageUrl,
          imageUrl: imageUrl.isEmpty ? null : imageUrl,
          quantity: quantity,
          optionIds: optionIds.isEmpty ? null : optionIds,
          specialInstructions: _parseSafeString(map['specialInstructions']),
          variantId: _parseSafeInt(map['variantId']),
          additionalVariantIds: (map['additionalVariantIds'] is List)
              ? (map['additionalVariantIds'] as List)
                  .map((e) => _parseSafeInt(e))
                  .whereType<int>()
                  .where((id) => id > 0)
                  .toList()
              : const [],
          variantNameKey: _parseSafeString(map['variantNameEn']) ??
              _parseSafeString(map['variantName']),
          variantNameEn: _parseSafeString(map['variantNameEn']),
          variantNameMm: _parseSafeString(map['variantNameMm']),
          variantNameTh: _parseSafeString(map['variantNameTh']),
        ),
      );
    }
    return result;
  }

  int? _parseSafeInt(dynamic value) {
    if (value == null) return null;
    if (value is int) return value;
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value);
    return null;
  }

  String _getFullUrl(String? path) => FileUrlUtil.resolve(path);

  bool _isValidUrl(String url) {
    if (url.isEmpty) return false;
    if (!url.startsWith('http://') && !url.startsWith('https://')) {
      url = 'https://$url';
    }
    final uri = Uri.tryParse(url);
    return uri != null &&
        uri.hasScheme &&
        (uri.scheme == 'http' || uri.scheme == 'https');
  }

  void updateRouteData({
    required List<LatLng> points,
    required double distanceKm,
    required int durationMins,
    double? fee,
    String? orderId,
  }) {
    final targetId = orderId ?? this.orderId;
    final item = (targetId != null && _orders.containsKey(targetId))
        ? _orders[targetId]
        : _primary;
    if (item == null) return;

    item.routePoints = points;
    item.routeDistanceKm = distanceKm;
    item.routeDurationMins = durationMins;
    if (fee != null && fee > 0) {
      item.deliveryFee = fee;
    }

    notifyListeners();
  }

  void updatePaymentMethodDetails({
    String? imageUrl,
    String? qrUrl,
    String? companyQrPayload,
    String? accountNumber,
    String? accountName,
    double? expectedPayAmount,
    double? satangDiscount,
    DateTime? paymentExpiresAt,
    bool? bridgeOnline,
    String? orderId,
  }) {
    final item = _findTrackedOrder(orderId ?? this.orderId);
    if (item == null) return;
    if (qrUrl != null && qrUrl.isNotEmpty) item.shopPaymentQrUrl = qrUrl;
    if (companyQrPayload != null && companyQrPayload.isNotEmpty) {
      item.companyQrPayload = companyQrPayload;
    }
    if (imageUrl != null && imageUrl.isNotEmpty) item.paymentMethodImageUrl = imageUrl;
    if (accountNumber != null && accountNumber.isNotEmpty) item.paymentAccountNumber = accountNumber;
    if (accountName != null && accountName.isNotEmpty) item.paymentAccountName = accountName;
    if (expectedPayAmount != null && expectedPayAmount > 0) {
      item.expectedPayAmount = expectedPayAmount;
    }
    if (satangDiscount != null && satangDiscount >= 0) {
      item.satangDiscount = satangDiscount;
    }
    if (paymentExpiresAt != null) {
      item.paymentExpiresAt = paymentExpiresAt;
    }
    if (bridgeOnline != null) {
      item.bridgeOnline = bridgeOnline;
    }
    saveToPrefs();
    notifyListeners();
  }

  Timer? _idleProgressSaveTimer;

  void updateIdleProgress(double val, {String? orderId}) {
    final targetId = orderId ?? this.orderId;
    if (targetId == null || !_orders.containsKey(targetId)) return;
    // Update the in-memory value every frame (cheap), but throttle the disk
    // write. This is called from a 60fps animation listener, so calling
    // saveToPrefs() here directly meant ~60 JSON-encode + SharedPreferences
    // writes per second — a major jank source on the order tracking screen.
    // The value is only ever read once (to seed the animation on re-entry),
    // so persisting it at most once per second is more than enough.
    _orders[targetId]!.idleSolidProgress = val;
    // Don't notify listeners here to avoid rebuild loops during animation.
    if (_idleProgressSaveTimer?.isActive ?? false) return;
    _idleProgressSaveTimer = Timer(const Duration(seconds: 1), saveToPrefs);
  }

  Future<bool> cancelActiveOrder({String? reason, String? orderId}) async {
    final targetId = orderId ?? this.orderId;
    if (targetId == null || !_orders.containsKey(targetId)) return false;

    // Concurrency guard
    if (_cancellingOrders.contains(targetId)) return false;
    _cancellingOrders.add(targetId);

    final sanitizedOrderId = targetId.replaceAll('#', '');
    // Mark as user-cancelled up front (before the network round-trip) so that a
    // CANCELED WebSocket frame arriving mid-flight doesn't trigger the
    // restaurant-cancellation page.
    _userCancelledOrderIds.add(sanitizedOrderId);

    try {
      // Backend: PATCH /api/user/orders/:id/payment with status=CANCELED.
      // The endpoint is multipart (FileInterceptor('paymentImage')), but the
      // image is only required when status != CANCELED. Cancel-only requests
      // can send a plain JSON body with `status: 'CANCELED'`.
      final response = await ApiClient().dio.patch(
        '${ApiClient.apiPrefix}/user/orders/$sanitizedOrderId/payment',
        data: FormData.fromMap({
          'status': 'CANCELED',
          if (reason != null && reason.isNotEmpty) 'cancelReason': reason,
        }),
      );

      if (response.statusCode == 200 || response.statusCode == 204) {
        _cancellingOrders.remove(targetId);
        clearOrder(orderId: targetId);
        return true;
      }

      // Non-success HTTP — keep the active order in local state.
      _userCancelledOrderIds.remove(sanitizedOrderId);
      _cancellingOrders.remove(targetId);
      return false;
    } catch (e) {
      _userCancelledOrderIds.remove(sanitizedOrderId);
      _cancellingOrders.remove(targetId);
      return false;
    }
  }

  void clearOrder({String? orderId}) {
    if (orderId != null) {
      _orders.remove(orderId);
      if (_primaryOrderId == orderId) {
        _primaryOrderId = null;
      }
    } else {
      _orders.clear();
      _primaryOrderId = null;
    }

    _reassignPrimaryOrderId();

    // Keep the shared WebSocket open even with no orders so global
    // broadcasts/announcements still reach the user (lifecycle is owned by
    // LifecycleObserver + auth, not by the order list).

    saveToPrefs();
    notifyListeners();
  }

  /// Maps a backend order status string onto an [ActiveOrderItem]'s internal
  /// [ActiveOrderItem.orderStatus] (-1..4) and the payment/revise flags.
  ///
  /// Single source of truth shared by the WebSocket handler
  /// ([updateFromSocket]) and the API hydration path
  /// ([hydrateActiveOrdersFromApi]) so they can never drift apart.
  static const paymentTransitionStatuses = {
    'PAYMENT_SLIP_REQUESTED',
    'AWAITING_APPROVAL',
    'PAYMENT_UPLOADED',
    'PAYMENT_CHECKING',
    'CONFIRMED',
    'AWAITING_PAYMENT',
  };

  static const cookingTransitionStatuses = {
    'PAID',
    'PAYMENT_VERIFIED',
    'PREPARING',
    'COOKING',
    'READY_FOR_PICKUP',
  };

  static bool isPaymentTransitionStatus(String? status) {
    if (status == null) return false;
    return paymentTransitionStatuses.contains(status.toUpperCase());
  }

  static bool isCookingTransitionStatus(String? status) {
    if (status == null) return false;
    return cookingTransitionStatuses.contains(status.toUpperCase());
  }

  static void applyStatusString(
    ActiveOrderItem item,
    String statusStr, {
    String? reviseReason,
  }) {
    final upStatus = statusStr.toUpperCase();
    item.backendStatus = upStatus;
    switch (upStatus) {
      case 'REVISED':
        // Shop sent the order back for revision. Keep it on the awaiting
        // screen (status 0) but flag it so the revise banner shows.
        item.orderStatus = 0;
        item.showUploadSection = false;
        item.isPaymentChecking = false;
        item.isRevised = true;
        item.reviseReason = reviseReason ?? item.reviseReason;
        break;
      case 'PENDING':
        item.orderStatus = 0;
        item.showUploadSection = false;
        break;
      case 'AWAITING_APPROVAL':
        // Slip uploaded; shop is reviewing it. This is a forward step, not a
        // return to "awaiting shop confirmation" (status 0).
        item.orderStatus = 1;
        item.showUploadSection = false;
        item.isPaymentChecking = true;
        break;
      case 'CONFIRMED':
        item.orderStatus = 1;
        item.showUploadSection = false;
        item.isPaymentChecking = false;
        break;
      case 'AWAITING_PAYMENT':
        item.orderStatus = 1;
        item.showUploadSection = false;
        item.isPaymentChecking = false;
        break;
      case 'PAYMENT_UPLOADED':
      case 'PAYMENT_CHECKING':
        item.orderStatus = 1;
        item.showUploadSection = false;
        item.isPaymentChecking = true;
        break;
      case 'PAYMENT_SLIP_REQUESTED':
        item.orderStatus = 1;
        item.isPaymentChecking = false;
        // PAYMENT_SLIP_REQUESTED covers two different moments:
        // 1) Shop confirmed the order → customer uploads a slip for the first time.
        // 2) Shop called requestSlip → customer must re-upload (reviseReason set).
        // Only (2) should surface the "new receipt requested" UI.
        final slipReuploadRequested =
            reviseReason != null && reviseReason.trim().isNotEmpty;
        item.isSlipRequested = slipReuploadRequested;
        item.showUploadSection = slipReuploadRequested;
        if (slipReuploadRequested) {
          item.reviseReason = reviseReason;
        } else {
          item.reviseReason = null;
        }
        break;
      case 'PAID':
      case 'PAYMENT_VERIFIED':
      case 'PREPARING':
      case 'COOKING':
        item.orderStatus = 2;
        item.showUploadSection = false;
        item.isPaymentChecking = false;
        break;
      case 'READY_FOR_PICKUP':
        item.orderStatus = 2;
        item.showUploadSection = false;
        item.isPaymentChecking = false;
        break;
      case 'ON_THE_WAY':
      case 'DELIVERING':
      case 'SHIPPED':
        item.orderStatus = 3;
        break;
      case 'COMPLETED':
      case 'DELIVERED':
      case 'PICKED_UP':
        item.orderStatus = 4;
        final finishedShopId = int.tryParse(item.shopId ?? '') ?? 0;
        if (finishedShopId > 0) {
          OrderedBeforeStore.instance.remember(finishedShopId);
        }
        break;
      case 'CANCELED':
      case 'CANCELLED':
        item.orderStatus = -1;
        break;
    }

    // Reset notification flag if status is no longer REQUESTED
    if (upStatus != 'PAYMENT_SLIP_REQUESTED') {
      item.hasNotifiedSlipRequest = false;
      item.isSlipRequested = false;
    }

    // Clear the revise flag once the order moves past REVISED.
    if (upStatus != 'REVISED') {
      item.isRevised = false;
      item.unavailableItemNames = [];
      item.unavailableItemReason = null;
    }

    // The reason is shown on both the REVISED and the PAYMENT_SLIP_REQUESTED
    // screens, so only drop it once the order leaves both of those states.
    if (upStatus != 'REVISED' && upStatus != 'PAYMENT_SLIP_REQUESTED') {
      item.reviseReason = null;
    }
  }

  ActiveOrderItem _buildActiveOrderItemFromHistory(OrderHistoryDto o) {
    return ActiveOrderItem(
      orderId: o.id,
      lastOrderNo: o.lastOrderNo,
      storeName: o.shopName,
      restaurantName: o.shopName,
      shopId: o.shopId?.toString(),
      shopName: o.shopName,
      shopNameEn: o.shopNameEn,
      shopNameMm: o.shopNameMm,
      shopNameTh: o.shopNameTh,
      shopImageUrl: o.shopImageUrl,
      orderType: o.orderType,
      orderDeliveryType: o.orderDeliveryType,
      estimatedTime: o.prepTimeLabel,
      totalAmount: o.totalAmount,
      itemPrice: o.itemPrice,
      taxAmount: o.taxAmount,
      displayTaxAmount: o.displayTaxAmount,
      taxEnable: o.resolvedTaxEnable,
      displayTotalAmount: o.displayTotalAmount,
      deliveryFee:
          (o.isFreeDelivery || (o.deliveryFee != null && o.deliveryFee! > 0))
              ? (o.deliveryFee ?? 0)
              : null,
      displayDeliveryFee: (o.isFreeDelivery ||
              (o.deliveryFee != null && o.deliveryFee! > 0))
          ? o.displayDeliveryFee
          : null,
      isFreeDelivery: o.isFreeDelivery,
      isVerified: o.isVerified,
      paymentChannel: (o.paymentChannel != null && o.paymentChannel!.isNotEmpty)
          ? o.paymentChannel!.toUpperCase()
          : (o.isVerified ? 'COMPANY_SLIP' : o.paymentChannel),
      transactionDiscount: o.transactionDiscount,
      displayTransactionDiscount: o.displayTransactionDiscount,
    );
  }

  void _applyOrderHistorySnapshot(ActiveOrderItem item, OrderHistoryDto o) {
    // Never downgrade a verified / Lalamove order back to false from a partial history snapshot
    if (o.isVerified) {
      item.isVerified = true;
    }
    if (o.paymentChannel == 'COD' || item.paymentChannel == 'COD') {
      item.paymentChannel = 'COD';
    } else if (o.paymentChannel != null && o.paymentChannel!.isNotEmpty) {
      item.paymentChannel = o.paymentChannel!.toUpperCase();
    } else if (item.isVerified && (item.paymentChannel == null || item.paymentChannel!.isEmpty)) {
      item.paymentChannel = 'COMPANY_SLIP';
    }
    if (o.lastOrderNo != null && o.lastOrderNo!.isNotEmpty) {
      item.lastOrderNo = o.lastOrderNo;
    }
    if (o.orderType != null) item.orderType = o.orderType;
    if (o.orderDeliveryType != null) {
      item.orderDeliveryType = o.orderDeliveryType;
    }
    final prepTime = o.prepTimeLabel;
    if (prepTime != null) item.estimatedTime = prepTime;
    if (o.itemPrice != null) item.itemPrice = o.itemPrice;
    if (o.taxAmount != null) item.taxAmount = o.taxAmount;
    if (o.displayTaxAmount != null) {
      item.displayTaxAmount = o.displayTaxAmount;
    }
    item.taxEnable = o.resolvedTaxEnable;
    if (o.totalAmount > 0) item.totalAmount = o.totalAmount;
    if (o.displayTotalAmount != null) {
      item.displayTotalAmount = o.displayTotalAmount;
    }
    if (o.isFreeDelivery || (o.deliveryFee != null && o.deliveryFee! > 0)) {
      item.deliveryFee = o.deliveryFee ?? 0;
      if (o.displayDeliveryFee != null) {
        item.displayDeliveryFee = o.displayDeliveryFee;
      }
      item.isFreeDelivery = o.isFreeDelivery;
    }
    if (o.transactionDiscount != null) {
      item.transactionDiscount = o.transactionDiscount;
    }
    if (o.displayTransactionDiscount != null) {
      item.displayTransactionDiscount = o.displayTransactionDiscount;
    }
    applyStatusString(item, o.status);
  }

  /// Registers ongoing orders from [OrderHistoryDto] list into [_orders].
  Future<void> _registerOngoingOrdersFromHistory(
    List<OrderHistoryDto> ongoing, {
    bool enrichDetails = true,
  }) async {
    if (ongoing.isEmpty) return;

    var changed = false;
    for (final o in ongoing) {
      if (_orders.containsKey(o.id)) {
        _applyOrderHistorySnapshot(_orders[o.id]!, o);
        changed = true;
        continue;
      }
      final item = _buildActiveOrderItemFromHistory(o);
      applyStatusString(item, o.status);
      _orders[o.id] = item;
      changed = true;
    }

    if (changed) {
      _reassignPrimaryOrderId();
      saveToPrefs();
      notifyListeners();
    }

    if (!enrichDetails) return;

    // Enrich each ongoing order with full tracking detail (shop phone, QR,
    // rider, map, etc.). syncActiveOrder funnels through updateFromSocket.
    for (final o in ongoing) {
      await syncActiveOrder(orderId: o.id);
    }
  }

  /// Confirms with the server that the user has no in-flight order before
  /// starting checkout. Hydrates any ongoing orders found on the backend.
  Future<CanPlaceOrderResult> ensureCanPlaceNewOrder() async {
    try {
      final all = await OrderRepository().getOrderHistoryStrict();
      final ongoing = all.where((o) => o.ongoing).toList();

      if (ongoing.isEmpty && activeOrdersList.isNotEmpty) {
        // Local state is stuck on a ghost order, clear it
        clearOrder();
      }

      if (ongoing.isNotEmpty) {
        await _registerOngoingOrdersFromHistory(ongoing, enrichDetails: false);
        return CanPlaceOrderResult.hasOngoingOrder;
      }

      return CanPlaceOrderResult.allowed;
    } catch (_) {
      if (activeOrdersList.isNotEmpty) {
        return CanPlaceOrderResult.hasOngoingOrder;
      }
      return CanPlaceOrderResult.checkFailed;
    }
  }

  /// Seeds [_orders] from the backend so active orders survive cold starts,
  /// reinstalls, or cleared prefs (WebSocket/FCM alone can't hydrate an order
  /// the app has never heard of — see the guard in [updateFromSocket]).
  ///
  /// Fetches the user's orders, keeps the still-ongoing ones, registers any
  /// that aren't already tracked locally, then enriches each with full detail.
  Future<void> hydrateActiveOrdersFromApi() async {
    try {
      final all = await OrderRepository().getOrderHistory();
      final ongoing = all.where((o) => o.ongoing).toList();

      if (ongoing.isEmpty && activeOrdersList.isNotEmpty) {
        // Backend confirms no ongoing orders, clear local ghost orders
        clearOrder();
      }

      await _registerOngoingOrdersFromHistory(ongoing);
    } catch (_) {
      // Best-effort hydration; silent on failure.
    }
  }

  // Persistence logic
  Future<void> saveToPrefs() async {
    try {
      final userId = AuthService().currentUser?.id;
      if (userId == null) return;

      final prefs = await SharedPreferences.getInstance();
      final ordersKey = _prefsKeyForUser(userId);
      final primaryKey = _primaryPrefsKeyForUser(userId);
      final List<String> ordersJson = _orders.values
          .map((o) => jsonEncode(o.toJson()))
          .toList();
      await prefs.setStringList(ordersKey, ordersJson);
      if (_primaryOrderId != null) {
        await prefs.setString(primaryKey, _primaryOrderId!);
      } else {
        await prefs.remove(primaryKey);
      }
    } catch (e) {
      // Ignore prefs save errors
    }
  }

  Future<void> loadFromPrefs() async {
    try {
      final userId = AuthService().currentUser?.id;
      if (userId == null) {
        resetForUserSession();
        return;
      }

      final prefs = await SharedPreferences.getInstance();
      final ordersKey = _prefsKeyForUser(userId);
      final primaryKey = _primaryPrefsKeyForUser(userId);
      final List<String>? ordersJson = prefs.getStringList(ordersKey);

      resetForUserSession();
      if (ordersJson != null) {
        for (final jsonStr in ordersJson) {
          try {
            final Map<String, dynamic> data = jsonDecode(jsonStr);
            final item = ActiveOrderItem.fromJson(data);
            _orders[item.orderId] = item;
          } catch (e) {
            // Ignore individual item decode errors
          }
        }
      }

      _purgeTerminalOrders();
      final savedPrimary = prefs.getString(primaryKey);
      if (savedPrimary != null &&
          savedPrimary.isNotEmpty &&
          _orders.containsKey(savedPrimary)) {
        _primaryOrderId = savedPrimary;
      } else {
        _reassignPrimaryOrderId();
      }

      notifyListeners();
    } catch (e) {
      // Ignore prefs load errors
    }
  }
}
