import '../widgets/omise_payment_section.dart';
import 'dart:async';
import 'package:mytogetherapp/core/localization/app_translations.dart';
import 'dart:ui' as ui;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/rendering.dart';
import 'package:mytogetherapp/core/theme/app_fonts.dart';
import 'package:phosphoricons_flutter/phosphoricons_flutter.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:image_picker/image_picker.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:pretty_qr_code/pretty_qr_code.dart';
import 'package:dio/dio.dart';
import 'package:dio_cache_interceptor/dio_cache_interceptor.dart';
import '../../../../core/media/image_bytes_saver.dart';
import '../../../../core/media/image_crop_helper.dart';
import '../../../../core/media/picked_image.dart';
import '../../../../core/network/websocket_service.dart';
import '../../../../core/network/api_client.dart';
import '../../../order/data/repositories/order_repository.dart';
import '../../data/active_order_state.dart';
import '../../../coupons/presentation/widgets/order_coupon_discount_section.dart';
import '../../../home/data/repositories/restaurant_repository.dart';
import '../../../home/data/shop_storage.dart';
import '../../../../core/utils/navigation_controller.dart';
import '../../../../core/utils/price_formatter.dart';
import '../../../../core/utils/file_url_util.dart';
import 'package:share_plus/share_plus.dart';
import 'order_status_page.dart';
import 'order_cancel_page.dart';
import 'revise_order_page.dart';
import '../widgets/revise_unavailable_items_section.dart';
import '../widgets/flexible_delivery_note.dart';
import '../../../../core/presentation/widgets/custom_loading_indicator.dart';
import '../../../../core/presentation/widgets/app_dialog.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../../core/presentation/widgets/primary_gradient_button.dart';
import '../../../../core/presentation/widgets/gradient_text.dart';
import '../../../../core/presentation/widgets/gradient_icon.dart';
import '../../../chat/presentation/screens/chat_page.dart';
import '../../../chat/data/services/chat_unread_controller.dart';
import '../../../chat/presentation/widgets/chat_unread_badge.dart';
import '../../../chat/presentation/widgets/chat_shake_animator.dart';
import '../../../reviews/presentation/widgets/image_upload_bottom_sheet.dart';
import '../../../../app.dart';
import 'package:mytogetherapp/features/call/presentation/screens/call_screen.dart';
import '../../../call/data/call_session.dart';

class AwaitingPaymentPage extends StatefulWidget {
  static bool isCurrentlyVisible = false;
  final String? orderId;
  final double foodTotal;
  final double deliveryFee;

  const AwaitingPaymentPage({
    super.key,
    this.orderId,
    required this.foodTotal,
    required this.deliveryFee,
  });

  @override
  State<AwaitingPaymentPage> createState() => _AwaitingPaymentPageState();
}

class _AwaitingPaymentPageState extends State<AwaitingPaymentPage>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver, RouteAware {
  late AnimationController _dotsAnimController;
  final GlobalKey _qrKey = GlobalKey();
  bool _forceManualSlip = false;
  bool _showUploadSection = false;
  bool _isOrderSummaryExpanded = false;
  PickedImage? _receiptImage;
  bool _isUploading = false;
  bool _isCancelling = false;
  StreamSubscription? _orderSubscription;
  final ImagePicker _imagePicker = ImagePicker();

  /// Guards against pushing the next screen more than once when several
  /// status updates (WebSocket + backend reconcile) land close together.
  bool _hasNavigated = false;

  /// When the QR URL fails to load, hide the image area instead of showing an
  /// error placeholder.
  bool _qrLoadFailed = false;
  String? _lastQrUrl;

  /// A payment-only revision: the shop sent the order back (status REVISED)
  /// without flagging any unavailable items, meaning the customer just needs to
  /// re-upload a correct payment slip. The new payment image is submitted to
  /// the respondRevise endpoint (`PATCH /user/orders/:id/items`).
  bool _isPaymentReviseOrder(ActiveOrderItem? order) =>
      order != null &&
      order.isRevised &&
      order.resolvedReviseInfo.items.isEmpty;

  /// Parsed integer id of this order, or null when unavailable.
  int? get _chatOrderId {
    final orderIdStr = (widget.orderId ?? ActiveOrderState.instance.orderId)
        ?.replaceAll('#', '');
    final orderId = int.tryParse(orderIdStr ?? '');
    return (orderId != null && orderId > 0) ? orderId : null;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (route is PageRoute) {
      App.routeObserver.subscribe(this, route);
    }
  }

  @override
  void initState() {
    super.initState();
    _dotsAnimController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1500),
    )..repeat();
    // Prevent screenshots/screen recording on this sensitive payment page
    AwaitingPaymentPage.isCurrentlyVisible = true;
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      try {
        const MethodChannel('secure_screen').invokeMethod('enable');
      } catch (e) {
        if (kDebugMode) debugPrint('awaiting_payment_page.dart: ignored error: $e');
      }
    }

    // When the shop has explicitly requested a new payment slip (Revise
    // Payment), jump straight to the upload step so the user can re-upload a
    // correct/clearer slip. Otherwise show Step 1 (the QR) first.
    final initialOrder = ActiveOrderState.instance.getOrder(widget.orderId);
    final bool startOnUpload = initialOrder?.isSlipRequested == true ||
        _isPaymentReviseOrder(initialOrder);
    _showUploadSection = startOnUpload;

    // Ensure the global state is synced so it doesn't cause weird UI jumps
    WidgetsBinding.instance.addPostFrameCallback((_) {
      ActiveOrderState.instance.setShowUploadSection(
        startOnUpload,
        orderId: widget.orderId,
      );
    });

    // Fetch detailed payment method image if needed
    _fetchPaymentMethodDetails();

    // Track unread chat messages for this order so the chat icon can badge them.
    ChatUnreadController.instance.start();
    final chatOrderId = _chatOrderId;
    if (chatOrderId != null) {
      ChatUnreadController.instance.refreshOrder(chatOrderId);
    }

    // Listen to global state for real-time rebuilds (e.g., when QR URL arrives)
    ActiveOrderState.instance.addListener(_onStateUpdated);

    // Reconcile with the backend on open and whenever the app returns to the
    // foreground. Live WebSocket order events can be missed (socket reconnect,
    // app backgrounded, events fired before this page subscribed), which would
    // otherwise leave the user stuck on "awaiting confirmation" long after the
    // shop has already advanced (or completed) the order.
    WidgetsBinding.instance.addObserver(this);
    _ensureVerifiedShopStatus();
    _reconcileWithBackend();

    // Listen for WebSocket updates (Rider, Status, Fee)
    _orderSubscription = WebSocketService().orderUpdates.listen((update) {
      if (!mounted) return;
      // We intentionally do not override _showUploadSection here.
      // It will only change via user interaction on this page.
      _advanceForOrder(ActiveOrderState.instance.getOrder(widget.orderId));
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _reconcileWithBackend();
    }
  }

  /// Pulls the authoritative order status from the backend, then advances the
  /// UI if the order has already moved past the awaiting-payment stage.
  Future<void> _reconcileWithBackend() async {
    await ActiveOrderState.instance.syncActiveOrder(orderId: widget.orderId);
    await _ensureVerifiedShopStatus();
    if (!mounted) return;
    _advanceForOrder(ActiveOrderState.instance.getOrder(widget.orderId));
  }

  Future<void> _ensureVerifiedShopStatus() async {
    final order = ActiveOrderState.instance.getOrder(widget.orderId);
    if (order == null) return;

    if (order.isVerified && (order.paymentChannel ?? '').toUpperCase() == 'OMISE') {
      return;
    }

    final rawShopId = order.shopId ?? order.restaurantId;
    final shopId = int.tryParse(rawShopId?.replaceAll(RegExp(r'[^0-9]'), '') ?? '');

    bool isShopVerified = order.isVerified;
    if (!isShopVerified && shopId != null && shopId > 0) {
      final cachedShop = await ShopStorage.getShop(shopId);
      if (cachedShop != null &&
          (cachedShop['isVerified'] == true ||
              (cachedShop['shop'] is Map && cachedShop['shop']['isVerified'] == true))) {
        isShopVerified = true;
      } else {
        try {
          final restaurant = await RestaurantRepository.instance.getShopById(shopId);
          if (restaurant.isVerified) {
            isShopVerified = true;
          }
        } catch (_) {}
      }
    }

    if (isShopVerified) {
      ActiveOrderState.instance.markOrderVerified(order.orderId);
      if (mounted) setState(() {});
    }
  }

  /// Navigates off the awaiting-payment screen once the order has actually
  /// progressed: paid/cooking/on-the-way/delivered → status page, cancelled →
  /// cancel page. Guarded by [_hasNavigated] so it fires at most once.
  void _advanceForOrder(ActiveOrderItem? order) {
    if (!mounted || _hasNavigated || order == null) return;

    if (order.orderStatus >= 2) {
      _hasNavigated = true;
      final numId = int.tryParse((widget.orderId ?? order.orderId).replaceAll('#', ''));
      if (numId != null) {
        OmisePaymentSection.clearSession(numId);
      }
      Navigator.pushReplacement(
        context,
        MaterialPageRoute(
          builder: (_) => OrderStatusPage(
            foodTotal: widget.foodTotal,
            deliveryFee: order.deliveryFee ?? widget.deliveryFee,
          ),
        ),
      );
      return;
    }

    if (order.orderStatus == -1) {
      _hasNavigated = true;
      final numId = int.tryParse((widget.orderId ?? order.orderId).replaceAll('#', ''));
      if (numId != null) {
        OmisePaymentSection.clearSession(numId);
      }
      Navigator.pushReplacement(
        context,
        MaterialPageRoute(
          builder: (_) => OrderCancelPage(
            orderId: widget.orderId ?? order.orderId,
            reason: order.cancelReason,
            shopId: order.shopId,
            shopName: order.shopName ?? order.restaurantName ?? order.storeName,
            shopNameMm: order.shopNameMm ?? order.statusLabelMm,
            shopNameTh: order.shopNameTh ?? order.statusLabelTh,
            shopLogo: order.shopLogo ?? order.logoPath,
            shopImageUrl: order.shopImageUrl,
          ),
        ),
      );
      return;
    }
  }

  @override
  void dispose() {
    App.routeObserver.unsubscribe(this);
    _dotsAnimController.dispose();
    WidgetsBinding.instance.removeObserver(this);
    ActiveOrderState.instance.removeListener(_onStateUpdated);
    AwaitingPaymentPage.isCurrentlyVisible = false;
    // Re-enable screenshots when leaving payment page
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      try {
        const MethodChannel('secure_screen').invokeMethod('disable');
      } catch (e) {
        if (kDebugMode) debugPrint('awaiting_payment_page.dart: ignored error: $e');
      }
    }
    _orderSubscription?.cancel();
    super.dispose();
  }

  void _onStateUpdated() {
    if (mounted) {
      final order = ActiveOrderState.instance.getOrder(widget.orderId);
      setState(() {
        // We intentionally do not override _showUploadSection here anymore.
        // It will only change when the user clicks context.tr('payment.save_qr') or context.tr('payment.done_payment').
      });
      final qrUrl = _resolveQrUrl(order);
      if (qrUrl != _lastQrUrl) {
        _lastQrUrl = qrUrl;
        _qrLoadFailed = false;
      }
      _ensureVerifiedShopStatus();
      if (_needsPaymentMethodFetch(order)) {
        _fetchPaymentMethodDetails();
      }
      // A status change applied to global state (e.g. from a backend sync or a
      // WebSocket frame handled elsewhere) should also move the user forward.
      _advanceForOrder(order);
    }
  }

  bool _hasAccountDetails(ActiveOrderItem? order) {
    final hasNumber =
        order?.paymentAccountNumber != null &&
        order!.paymentAccountNumber!.trim().isNotEmpty;
    final hasName =
        order?.paymentAccountName != null &&
        order!.paymentAccountName!.trim().isNotEmpty;
    return hasNumber || hasName;
  }

  bool _needsPaymentMethodFetch(ActiveOrderItem? order) {
    if (order == null) return false;
    if (order.isCompanySlipPayment) {
      final hasDynQr =
          order.companyQrPayload != null && order.companyQrPayload!.trim().isNotEmpty;
      return !hasDynQr && _resolveQrUrl(order) == null && !_hasAccountDetails(order);
    }
    if (order.paymentMethodId == null) return false;
    return _resolveQrUrl(order) == null || !_hasAccountDetails(order);
  }

  String? _resolveQrUrl(ActiveOrderItem? order) {
    // For COMPANY_SLIP orders, never fall back to paymentMethodImageUrl (which may be a channel icon, not a bank QR).
    String? qrUrl = order?.isCompanySlipPayment == true
        ? order?.shopPaymentQrUrl
        : (order?.shopPaymentQrUrl ?? order?.paymentMethodImageUrl);
    if (qrUrl == null || qrUrl.isEmpty) return null;

    qrUrl = qrUrl.replaceAll('\\', '/');
    if (qrUrl.startsWith('http://localhost') ||
        qrUrl.startsWith('http://10.0.2.2')) {
      qrUrl = qrUrl.replaceAll(
        RegExp(r'http://(localhost|10\.0\.2\.2)(:\d+)?'),
        ApiClient.baseUrl,
      );
    } else if (!qrUrl.startsWith('http')) {
      qrUrl = qrUrl.startsWith('/')
          ? '${ApiClient.baseUrl}$qrUrl'
          : '${ApiClient.baseUrl}/$qrUrl';
    }
    return qrUrl;
  }

  Future<void> _fetchPaymentMethodDetails() async {
    final order = ActiveOrderState.instance.getOrder(widget.orderId);
    if (order == null) return;

    if (order.isCompanySlipPayment) {
      final intId = int.tryParse(order.orderId.replaceAll('#', '')) ?? 0;
      if (intId <= 0) return;
      try {
        final res = await ApiClient().dio.get(
          '${ApiClient.apiPrefix}/user/orders/$intId/pay/company-qr',
          options: const CacheOptions(
            store: null,
            policy: CachePolicy.refresh,
          ).toOptions(),
        );
        final payload = res.data is Map ? (res.data['data'] ?? res.data) : null;
        if (kDebugMode) {
          debugPrint(
            'AwaitingPaymentPage: /pay/company-qr ($intId) => ${res.statusCode} ${res.data}',
          );
        }
        if (payload is Map) {
          final qrPayload = (payload['qrPayload'] ??
                  payload['qr_payload'] ??
                  payload['companyQrPayload'] ??
                  payload['promptpayPayload'] ??
                  payload['qrData'] ??
                  payload['payload'])
              ?.toString();
          final qrImageUrl = (payload['qrImageUrl'] ??
                  payload['qr_image_url'] ??
                  payload['qrUrl'] ??
                  payload['qr'])
              ?.toString();
          final accName =
              (payload['accountName'] ?? payload['account_name'])?.toString();
          final accNum =
              (payload['accountNumber'] ?? payload['account_number'])?.toString();
          final expectedAmt = double.tryParse(
            (payload['amount'] ?? payload['expectedPayAmount'])?.toString() ?? '',
          );
          final satangDisc = double.tryParse(
            (payload['satangDiscount'] ?? payload['satang_discount'])?.toString() ?? '',
          );
          final expiresAtRaw =
              (payload['expiresAt'] ?? payload['paymentExpiresAt'])?.toString();
          final parsedExpiresAt =
              expiresAtRaw != null ? DateTime.tryParse(expiresAtRaw) : null;
          final isBridgeOnline = payload['bridgeOnline'] == true ||
              payload['autoVerifyMode']?.toString().toUpperCase() == 'BANK_NOTI';
          ActiveOrderState.instance.updatePaymentMethodDetails(
            companyQrPayload: qrPayload,
            qrUrl: qrImageUrl != null && qrImageUrl.isNotEmpty
                ? FileUrlUtil.resolve(qrImageUrl)
                : null,
            accountName: accName,
            accountNumber: accNum,
            expectedPayAmount: expectedAmt,
            satangDiscount: satangDisc,
            paymentExpiresAt: parsedExpiresAt,
            bridgeOnline: isBridgeOnline,
            orderId: order.orderId,
          );
        }
      } catch (e) {
        if (kDebugMode) {
          debugPrint('Failed to fetch company QR details: $e');
        }
      }
      return;
    }

    if (order.paymentMethodId == null) return;
    if (_resolveQrUrl(order) != null && _hasAccountDetails(order)) return;

    try {
      Response? response;
      final id = order.paymentMethodId;

      // Primary: GET /api/user/orders/:orderId returns the order with its
      // paymentMethod (incl. qr/accountNumber) via findAwaitingPaymentInfo.
      final orderIdStr = widget.orderId?.replaceAll('#', '');
      if (orderIdStr != null && orderIdStr.isNotEmpty) {
        try {
          response = await ApiClient().dio.get(
            '${ApiClient.apiPrefix}/user/orders/$orderIdStr',
          );
        } catch (e) {
          if (kDebugMode) debugPrint('awaiting_payment_page.dart: ignored error: $e');
        }
      }

      // Fallback: list all active payment methods and pick the one matching
      // the order's paymentMethodId. Backend route: GET /api/payment-methods.
      if (response == null || response.statusCode != 200) {
        try {
          final listResp = await ApiClient().dio.get(
            '${ApiClient.apiPrefix}/payment-methods',
          );
          if (listResp.statusCode == 200 && listResp.data != null) {
            final list = listResp.data is Map
                ? listResp.data['data'] as List<dynamic>? ?? <dynamic>[]
                : listResp.data as List<dynamic>? ?? <dynamic>[];
            final match = list.firstWhere(
              (e) => e is Map && (e['id'] == id || e['id']?.toString() == id?.toString()),
              orElse: () => null,
            );
            if (match is Map) {
              response = Response(
                requestOptions: listResp.requestOptions,
                statusCode: 200,
                data: {'data': match},
              );
            }
          }
        } catch (e) {
          if (kDebugMode) debugPrint('awaiting_payment_page.dart: ignored error: $e');
        }
      }

      if (response != null &&
          response.statusCode == 200 &&
          response.data != null) {
        final data = response.data;
        // Unwrap envelope `{ data: { paymentMethod: {...} } }` (user/orders/:id)
        // or `{ data: {...} }` (payment-methods).
        Map<String, dynamic> paymentData;
        final inner = (data is Map ? data['data'] : null) ?? data;
        if (inner is Map && inner['paymentMethod'] is Map) {
          paymentData = Map<String, dynamic>.from(inner['paymentMethod'] as Map);
        } else if (inner is Map) {
          paymentData = Map<String, dynamic>.from(inner);
        } else {
          paymentData = <String, dynamic>{};
        }

        // Only resolve actual QR fields (`qr` / `qrImageUrl`) for the QR image;
        // never fall back to `iconUrl` (which is the bank's small logo icon).
        String? qrUrl = (paymentData['qr'] ?? paymentData['qrImageUrl'])?.toString();
        String? iconUrl = (paymentData['iconUrl'] ?? paymentData['image'])?.toString();

        if (qrUrl != null && qrUrl.isNotEmpty) {
          qrUrl = qrUrl.replaceAll('\\', '/');
          if (qrUrl.startsWith('http://localhost') ||
              qrUrl.startsWith('http://10.0.2.2')) {
            qrUrl = qrUrl.replaceAll(
              RegExp(r'http://(localhost|10\.0\.2\.2)(:\d+)?'),
              ApiClient.baseUrl,
            );
          } else if (!qrUrl.startsWith('http')) {
            qrUrl = qrUrl.startsWith('/')
                ? '${ApiClient.baseUrl}$qrUrl'
                : '${ApiClient.baseUrl}/$qrUrl';
          }
        }

        if (iconUrl != null && iconUrl.isNotEmpty) {
          iconUrl = iconUrl.replaceAll('\\', '/');
          if (iconUrl.startsWith('http://localhost') ||
              iconUrl.startsWith('http://10.0.2.2')) {
            iconUrl = iconUrl.replaceAll(
              RegExp(r'http://(localhost|10\.0\.2\.2)(:\d+)?'),
              ApiClient.baseUrl,
            );
          } else if (!iconUrl.startsWith('http')) {
            iconUrl = iconUrl.startsWith('/')
                ? '${ApiClient.baseUrl}$iconUrl'
                : '${ApiClient.baseUrl}/$iconUrl';
          }
        }
        
        String? accNumber = (paymentData['accountNumber'] ?? paymentData['account'])?.toString();
        String? accName = (paymentData['accountName'] ?? paymentData['name'] ?? paymentData['accountHolderName'])?.toString();

        ActiveOrderState.instance.updatePaymentMethodDetails(
          qrUrl: qrUrl,
          imageUrl: iconUrl,
          accountNumber: accNumber,
          accountName: accName,
          orderId: widget.orderId,
        );
      }
    } catch (e) {
      // Silent fail
    }
  }

  void _goHome() {
    NavigationController.instance.goToFoodTab();
    Navigator.of(context).popUntil((route) => route.isFirst);
  }

  // Save payment image to gallery using RepaintBoundary
  Future<void> _saveQrToGallery() async {
    try {
      final boundary =
          _qrKey.currentContext?.findRenderObject() as RenderRepaintBoundary?;
      if (boundary == null) return;

      final image = await boundary.toImage(pixelRatio: 3.0);
      final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
      final pngBytes = byteData!.buffer.asUint8List();

      await saveImageBytes(
        Uint8List.fromList(pngBytes),
        name: 'qr_${DateTime.now().millisecondsSinceEpoch}',
      );

      if (mounted) {
        // Show the non-intrusive bank selector Snackbar
        AppDialog.showBankSelectorToast(context);

        // Transition to upload section automatically
        Future.delayed(const Duration(milliseconds: 1500), () {
          if (mounted && !_showUploadSection) {
            setState(() => _showUploadSection = true);
            ActiveOrderState.instance.setShowUploadSection(
              true,
              orderId: widget.orderId,
            );
          }
        });
      }
    } catch (_) {
      if (mounted) {
        AppDialog.showToast(
          context,
          context.tr('payment.save_failed'),
          isError: true,
        );
      }
    }
  }

  Future<void> _shareQrCode() async {
    try {
      final boundary =
          _qrKey.currentContext?.findRenderObject() as RenderRepaintBoundary?;
      if (boundary == null) return;

      final image = await boundary.toImage(pixelRatio: 3.0);
      final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
      final pngBytes = byteData!.buffer.asUint8List();

      final xFile = XFile.fromData(
        pngBytes,
        mimeType: 'image/png',
        name: 'qr_${DateTime.now().millisecondsSinceEpoch}.png',
      );

      await SharePlus.instance.share(
        ShareParams(files: [xFile], text: 'Payment QR Code'),
      );
    } catch (_) {
      if (mounted) {
        AppDialog.showToast(
          context,
          'Could not share QR code',
          isError: true,
        );
      }
    }
  }

  Future<void> _pickReceiptImage() async {
    if (_isUploading) return;

    final action = await ImageUploadBottomSheet.show(
      context,
      showRemove: _receiptImage != null,
    );
    if (action == null || !mounted) return;

    if (action == ImageUploadAction.remove) {
      _removeReceiptImage();
      return;
    }

    final source = action == ImageUploadAction.camera
        ? ImageSource.camera
        : ImageSource.gallery;

    // Camera needs explicit permission; gallery uses the system picker (incl.
    // iOS limited photo access) without a blocking pre-check.
    if (source == ImageSource.camera) {
      final cameraStatus = await Permission.camera.request();
      if (!mounted) return;
      if (!cameraStatus.isGranted) {
        if (cameraStatus.isPermanentlyDenied) {
          _showPermissionDialog();
        } else {
          AppDialog.showToast(
            context,
            context.tr('payment.gallery_required'),
            isError: true,
          );
        }
        return;
      }
    }

    try {
      final picked = await _imagePicker.pickImage(
        source: source,
        imageQuality: 85,
        maxWidth: 2048,
      );

      if (picked == null || !mounted) return;

      // Skip crop for COMPANY_SLIP bank transfers so EasySlip receives the sharp,
      // full slip with its Bank of Thailand Mini-QR intact.
      final activeOrder =
          ActiveOrderState.instance.getOrder(widget.orderId) ??
          ActiveOrderState.instance.primaryOrder;
      final XFile finalFile;
      if (activeOrder?.isCompanySlipPayment == true) {
        finalFile = picked;
      } else {
        final cropped = await ImageCropHelper.crop(picked);
        if (cropped == null || !mounted) return;
        finalFile = cropped;
      }

      final image = await PickedImage.fromXFile(finalFile);
      final sizeInMb = image.sizeInMb;

      if (sizeInMb > 5.0) {
        if (mounted) {
          showDialog(
            context: context,
            builder: (_) => AlertDialog(
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
              ),
              title: Text(
                context.tr('payment.image_too_large'),
                style: AppFonts.poppins(fontWeight: FontWeight.bold),
              ),
              content: Text(
                context.trArgs('payment.image_too_large_msg', {
                  'size': sizeInMb.toStringAsFixed(1),
                }),
                style: AppFonts.poppins(fontSize: 13),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: GradientText(
                    context.tr('common.confirm'),
                    style: AppFonts.poppins(),
                  ),
                ),
              ],
            ),
          );
        }
        return;
      }
      setState(() => _receiptImage = image);
    } catch (_) {
      if (mounted) {
        AppDialog.showToast(
          context,
          context.tr('auth.could_not_pick_image'),
          isError: true,
        );
      }
    }
  }

  /// Clears the picked payment slip so the user can start over after uploading
  /// the wrong image. Submission is disabled again until a new image is chosen.
  void _removeReceiptImage() {
    if (_isUploading) return;
    setState(() => _receiptImage = null);
  }

  void _showPermissionDialog() {
    showDialog(
      context: context,
      builder: (_) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Text(
          context.tr('payment.gallery_permission'),
          style: AppFonts.poppins(fontWeight: FontWeight.bold),
        ),
        content: Text(
          context.tr('payment.gallery_denied'),
          style: AppFonts.poppins(fontSize: 13),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(context.tr('common.cancel'), style: AppFonts.poppins()),
          ),
          PrimaryGradientButton(
            onPressed: () {
              Navigator.pop(context);
              openAppSettings();
            },
            height: 42,
            width: 150,
            borderRadius: BorderRadius.circular(8),
            child: Text(
              context.tr('payment.open_settings'),
              style: AppFonts.poppins(
                color: Colors.white,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _submitReceipt() async {
    if (_receiptImage == null || _isUploading) return;
    setState(() => _isUploading = true);

    final orderId = widget.orderId ?? ActiveOrderState.instance.orderId;
    if (orderId == null) {
      setState(() => _isUploading = false);
      AppDialog.showToast(
        context,
        context.tr('payment.order_id_not_found'),
        isError: true,
      );
      return;
    }

    try {
      final intId =
          int.tryParse(orderId.replaceAll('#', '')) ?? int.tryParse(orderId) ?? 0;

      // A payment-only revision is re-submitted through the respondRevise
      // endpoint (PATCH /user/orders/:id/items); a normal slip upload (first
      // time or shop-requested re-upload) goes to PATCH /user/orders/:id/payment.
      // Both move the order to AWAITING_APPROVAL on success.
      final order = ActiveOrderState.instance.getOrder(widget.orderId);
      bool autoVerified = false;
      if (_isPaymentReviseOrder(order)) {
        await OrderRepository().revisePaymentImage(
          orderId: intId,
          image: _receiptImage!,
        );
      } else {
        final formData = FormData.fromMap({
          'paymentImage': _receiptImage!.toMultipartFile(),
        });

        final res = await ApiClient().dio.patch(
          '${ApiClient.apiPrefix}/user/orders/$intId/payment',
          data: formData,
        );
        if (res.data is Map && res.data['autoVerified'] == true) {
          autoVerified = true;
          if (order != null) {
            order.backendStatus = 'COOKING';
            order.orderStatus = 2;
            order.isPaymentChecking = false;
            ActiveOrderState.instance.setOrderStatus(2, orderId: order.orderId);
          }
        }
      }

      if (mounted) {
        if (autoVerified) {
          AppDialog.showToast(
            context,
            'Payment verified automatically! Your order is now being prepared.',
          );
        }
        // Clear states and navigate
        Navigator.pushReplacement(
          context,
          MaterialPageRoute(
            builder: (_) => OrderStatusPage(
              foodTotal: widget.foodTotal,
              deliveryFee: order?.deliveryFee ?? widget.deliveryFee,
            ),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        String errorMsg = context.tr('payment.upload_failed');
        if (e is DioException) {
          errorMsg = e.response?.data?['message'] ?? e.message ?? errorMsg;
        }
        AppDialog.showToast(context, errorMsg, isError: true);
      }
    } finally {
      if (mounted) setState(() => _isUploading = false);
    }
  }

  void _showCancelConfirmationSheet() {
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (_) => Container(
        decoration: const BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
        ),
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                color: Colors.grey[300],
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            const SizedBox(height: 24),
            Text(
              context.tr('order_tracking.cancel_title'),
              style: AppFonts.poppins(
                fontSize: 18,
                fontWeight: FontWeight.bold,
                color: Colors.black,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              context.tr('order_tracking.cancel_confirm'),
              textAlign: TextAlign.center,
              style: AppFonts.poppins(fontSize: 13, color: Colors.grey[600]),
            ),
            const SizedBox(height: 28),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: () => Navigator.pop(context),
                    style: OutlinedButton.styleFrom(
                      side: const BorderSide(color: Colors.black26),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                      padding: const EdgeInsets.symmetric(vertical: 14),
                    ),
                    child: Text(
                      context.tr('order_tracking.keep_order'),
                      style: AppFonts.poppins(
                        fontWeight: FontWeight.w600,
                        color: Colors.black87,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: PrimaryGradientButton(
                    onPressed: () {
                      Navigator.pop(context);
                      _cancelOrder();
                    },
                    child: Text(
                      context.tr('order_tracking.cancel_order'),
                      style: AppFonts.poppins(
                        fontWeight: FontWeight.w600,
                        fontSize: 14,
                        color: Colors.white,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _cancelOrder() async {
    if (_isCancelling) return;
    setState(() => _isCancelling = true);

    // Snapshot the shop/order details before cancelling. cancelActiveOrder()
    // clears the order from state on success, so we must capture it first for
    // the cancellation screen to have data to show.
    final order = ActiveOrderState.instance.getOrder(widget.orderId);

    try {
      final success = await ActiveOrderState.instance.cancelActiveOrder(
        orderId: widget.orderId,
      );
      if (success && mounted) {
        AppDialog.showToast(context, context.tr('payment.cancel_success'));
        _hasNavigated = true;
        Navigator.pushReplacement(
          context,
          MaterialPageRoute(
            builder: (_) => OrderCancelPage(
              orderId: order?.orderId ?? widget.orderId ?? '',
              reason: order?.cancelReason,
              shopId: order?.shopId,
              shopName: order?.shopNameEn ??
                  order?.shopName ??
                  order?.restaurantName ??
                  order?.storeName,
              shopNameMm: order?.shopNameMm,
              shopNameTh: order?.shopNameTh,
              shopLogo: order?.shopLogo ?? order?.logoPath,
              shopImageUrl: order?.shopImageUrl,
              cancelledByUser: true,
            ),
          ),
        );
      } else if (mounted) {
        AppDialog.showToast(
          context,
          context.tr('payment.cancel_failed'),
          isError: true,
        );
      }
    } catch (e) {
      if (mounted) {
        AppDialog.showToast(
          context,
          context.tr('payment.connection_error'),
          isError: true,
        );
      }
    } finally {
      if (mounted) setState(() => _isCancelling = false);
    }
  }

  Widget _buildAccountDetails(ActiveOrderItem order) {
    final hasName =
        order.paymentAccountName != null &&
        order.paymentAccountName!.trim().isNotEmpty;
    final hasNumber =
        order.paymentAccountNumber != null &&
        order.paymentAccountNumber!.trim().isNotEmpty;
    if (!hasName && !hasNumber) return const SizedBox.shrink();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (hasName) ...[
          Text(
            context.tr('payment.account_name'),
            style: AppFonts.poppins(
              fontSize: 12,
              fontWeight: FontWeight.w500,
              color: Colors.grey[600],
            ),
          ),
          const SizedBox(height: 4),
          Text(
            order.paymentAccountName!,
            style: AppFonts.poppins(
              fontSize: 16,
              fontWeight: FontWeight.w600,
              color: Colors.black87,
            ),
          ),
          const SizedBox(height: 16),
        ],
        if (hasNumber) ...[
          Text(
            context.tr('payment.account_number'),
            style: AppFonts.poppins(
              fontSize: 12,
              fontWeight: FontWeight.w500,
              color: Colors.grey[600],
            ),
          ),
          const SizedBox(height: 4),
          Row(
            children: [
              Expanded(
                child: Text(
                  order.paymentAccountNumber!,
                  style: AppFonts.poppins(
                    fontSize: 20,
                    fontWeight: FontWeight.bold,
                    color: AppColors.primary,
                  ),
                ),
              ),
              GestureDetector(
                onTap: () {
                  Clipboard.setData(
                    ClipboardData(text: order.paymentAccountNumber!),
                  );
                  AppDialog.showToast(context, context.tr('common.copied'));
                },
                child: const Icon(
                  PhosphorIconsRegular.copy,
                  size: 22,
                  color: Colors.grey,
                ),
              ),
            ],
          ),
        ],
      ],
    );
  }

  Widget _buildQrImage(String qrUrl) {
    return RepaintBoundary(
      key: _qrKey,
      child: CachedNetworkImage(
        fadeInDuration: Duration.zero,
        fadeOutDuration: Duration.zero,
        imageUrl: qrUrl,
        fit: BoxFit.contain,
        placeholder: (context, url) => const Padding(
          padding: EdgeInsets.symmetric(vertical: 32),
          child: Center(child: CustomLoadingIndicator(size: 24)),
        ),
        errorWidget: (context, url, error) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && !_qrLoadFailed) {
              setState(() => _qrLoadFailed = true);
            }
          });
          return const SizedBox.shrink();
        },
      ),
    );
  }

  Widget _buildDynamicPromptPayQr(String qrPayload, ActiveOrderItem order) {
    final amountText = (order.totalAmount ?? widget.foodTotal).toFormattedPrice();
    return RepaintBoundary(
      key: _qrKey,
      child: Container(
        color: Colors.white,
        padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              decoration: BoxDecoration(
                color: const Color(0xFF0A3D62),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                'THAI QR PAYMENT • PromptPay',
                style: AppFonts.poppins(
                  color: Colors.white,
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 0.4,
                ),
              ),
            ),
            const SizedBox(height: 12),
            SizedBox(
              width: 210,
              height: 210,
              child: PrettyQrView.data(
                data: qrPayload,
                errorCorrectLevel: QrErrorCorrectLevel.M,
              ),
            ),
            const SizedBox(height: 10),
            Text(
              order.paymentAccountName ?? 'MyTogether Co., Ltd.',
              style: AppFonts.poppins(
                fontSize: 14,
                fontWeight: FontWeight.w700,
                color: Colors.black87,
              ),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 2),
            Text(
              amountText,
              style: AppFonts.poppins(
                fontSize: 18,
                fontWeight: FontWeight.w800,
                color: AppColors.primary,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildVerifyingSection() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(vertical: 40, horizontal: 24),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.06),
            blurRadius: 12,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Column(
        children: [
          const CustomLoadingIndicator(size: 40),
          const SizedBox(height: 24),
          Text(
            context.tr('payment.verifying'),
            style: AppFonts.poppins(
              fontSize: 18,
              fontWeight: FontWeight.bold,
              color: Colors.black,
            ),
          ),
          const SizedBox(height: 12),
          Text(
            context.tr('payment.verifying_desc'),
            textAlign: TextAlign.center,
            style: AppFonts.poppins(
              fontSize: 13,
              color: Colors.grey[600],
              height: 1.5,
            ),
          ),
          const SizedBox(height: 12),
          Text(
            '(ငွေလွှဲဖြတ်ပိုင်းကို စစ်ဆေးနေပါသည်။ ခေတ္တစောင့်ဆိုင်းပေးပါ။)',
            textAlign: TextAlign.center,
            style: AppFonts.poppins(fontSize: 12, color: AppColors.primary),
          ),
        ],
      ),
    );
  }

  Widget _buildUploadPlaceholder() {
    return const Padding(
      padding: EdgeInsets.symmetric(vertical: 40),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [_CameraUploadIcon(), SizedBox(height: 16), _UploadText()],
      ),
    );
  }

  Widget _buildReceiptPreview() {
    return Stack(
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(14),
          child: Image.memory(
            _receiptImage!.bytes,
            width: double.infinity,
            fit: BoxFit.cover,
          ),
        ),
        // Change (re-pick) and remove actions so the user can fix a wrongly
        // selected slip before submitting.
        Positioned(
          top: 8,
          right: 8,
          child: Row(
            children: [
              _previewActionButton(
                icon: Icons.refresh_rounded,
                tooltip: context.tr('payment.change_image'),
                onTap: _isUploading ? null : _pickReceiptImage,
              ),
              const SizedBox(width: 8),
              _previewActionButton(
                icon: Icons.close_rounded,
                tooltip: context.tr('payment.remove_image'),
                iconColor: Colors.red,
                onTap: _isUploading ? null : _removeReceiptImage,
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _previewActionButton({
    required IconData icon,
    required String tooltip,
    required VoidCallback? onTap,
    Color iconColor = Colors.black87,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Tooltip(
        message: tooltip,
        child: Container(
          width: 36,
          height: 36,
          decoration: const BoxDecoration(
            color: Colors.white,
            shape: BoxShape.circle,
            boxShadow: [BoxShadow(color: Colors.black26, blurRadius: 6)],
          ),
          child: Icon(
            icon,
            size: 20,
            color: onTap == null ? Colors.grey : iconColor,
          ),
        ),
      ),
    );
  }

  Widget _iconActionButton({required IconData icon, required VoidCallback onTap}) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: 36,
        height: 36,
        decoration: BoxDecoration(
          color: Colors.grey.shade100,
          shape: BoxShape.circle,
        ),
        child: Icon(icon, size: 18, color: Colors.black87),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final bool canSubmit = _receiptImage != null;
    final order = ActiveOrderState.instance.getOrder(widget.orderId);
    final bool isOmise = order?.isOmisePayment == true && !_forceManualSlip;
    final bool isVerifying = order?.isPaymentChecking == true;
    final bool isPaymentRevise = _isPaymentReviseOrder(order);
    // An item revision (unavailable items) still needs the "review items" flow;
    // a payment-only revision behaves like a slip re-upload request.
    final bool isItemRevise = order?.isRevised == true && !isPaymentRevise;
    final bool isReupload = order?.isSlipRequested == true || isPaymentRevise;
    final String pageTitle = isReupload
        ? context.tr('payment.awaiting_title')
        : (isVerifying
            ? context.tr('payment.verifying')
            : context.tr('payment.confirm_title'));

    return PopScope(
      canPop: !(_showUploadSection && !isReupload),
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (_showUploadSection && !isReupload) {
          setState(() => _showUploadSection = false);
          ActiveOrderState.instance.setShowUploadSection(
            false,
            orderId: widget.orderId,
          );
        }
      },
      child: Scaffold(
      backgroundColor: const Color(0xFFF7F8FA),
      appBar: isOmise
          ? AppBar(
              systemOverlayStyle: const SystemUiOverlayStyle(
                statusBarColor: Colors.transparent,
                statusBarIconBrightness: Brightness.dark,
                statusBarBrightness: Brightness.light,
              ),
              backgroundColor: Colors.white,
              elevation: 0,
              scrolledUnderElevation: 0,
              automaticallyImplyLeading: false,
              centerTitle: true,
              title: Text(
                pageTitle,
                style: AppFonts.poppins(
                  fontSize: 17,
                  fontWeight: FontWeight.bold,
                  color: const Color(0xFF0F172A),
                ),
              ),
              leading: IconButton(
                icon: const Icon(Icons.close_rounded, color: Color(0xFF0F172A), size: 22),
                tooltip: 'Close',
                onPressed: _goHome,
              ),
              actions: [
                PopupMenuButton<String>(
                  icon: const Icon(Icons.more_horiz_rounded, color: Color(0xFF64748B), size: 22),
                  offset: const Offset(0, 45),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                  onSelected: (value) {
                    if (value == 'cancel' && !_isCancelling) {
                      _showCancelConfirmationSheet();
                    }
                  },
                  itemBuilder: (context) => [
                    PopupMenuItem(
                      value: 'cancel',
                      child: Text(
                        context.tr('order_tracking.cancel_order'),
                        style: AppFonts.poppins(color: Colors.red, fontWeight: FontWeight.w500),
                      ),
                    ),
                  ],
                ),
                const SizedBox(width: 8),
              ],
              bottom: PreferredSize(
                preferredSize: const Size.fromHeight(1),
                child: Container(
                  color: const Color(0xFFE2E8F0),
                  height: 1,
                ),
              ),
            )
          : AppBar(
              systemOverlayStyle: const SystemUiOverlayStyle(
                statusBarColor: Colors.transparent,
                statusBarIconBrightness: Brightness.light,
                statusBarBrightness: Brightness.dark,
              ),
              elevation: 0,
              scrolledUnderElevation: 0,
              automaticallyImplyLeading: false,
              leading: (_showUploadSection && !isReupload)
                  ? IconButton(
                      icon: const Icon(Icons.arrow_back, color: Colors.white),
                      onPressed: () {
                        setState(() => _showUploadSection = false);
                        ActiveOrderState.instance.setShowUploadSection(
                          false,
                          orderId: widget.orderId,
                        );
                      },
                    )
                  : null,
              centerTitle: false,
              titleSpacing: (_showUploadSection && !isReupload) ? 0 : 20,
              flexibleSpace: Container(
                decoration: const BoxDecoration(gradient: AppColors.primaryGradient),
              ),
              bottom: PreferredSize(
                preferredSize: const Size.fromHeight(54),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
                  child: Row(
                    children: [
                      _buildStepIndicator(
                        stepNum: 1,
                        title: context.tr('payment.step_payment'),
                        isActive: true,
                      ),
                      Expanded(
                        child: Container(
                          margin: const EdgeInsets.symmetric(horizontal: 12),
                          height: 2,
                          color: _showUploadSection ? Colors.white : Colors.white.withValues(alpha: 0.3),
                        ),
                      ),
                      _buildStepIndicator(
                        stepNum: 2,
                        title: context.tr('payment.step_upload'),
                        isActive: _showUploadSection,
                      ),
                    ],
                  ),
                ),
              ),
              title: Text(
                pageTitle,
                style: AppFonts.poppins(
                  fontSize: 20,
                  fontWeight: FontWeight.bold,
                  color: Colors.white,
                ),
              ),
              actions: [
                PopupMenuButton<String>(
                  icon: Container(
                    width: 38,
                    height: 38,
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.2),
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(Icons.more_vert, color: Colors.white, size: 20),
                  ),
                  offset: const Offset(0, 45),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                  onSelected: (value) {
                    if (value == 'cancel' && !_isCancelling) {
                      _showCancelConfirmationSheet();
                    }
                  },
                  itemBuilder: (context) => [
                    PopupMenuItem(
                      value: 'cancel',
                      child: Text(
                        context.tr('order_tracking.cancel_order'),
                        style: AppFonts.poppins(color: Colors.red, fontWeight: FontWeight.w500),
                      ),
                    ),
                  ],
                ),
                Padding(
                  padding: const EdgeInsets.only(right: 20, left: 4),
                  child: GestureDetector(
                    onTap: _goHome,
                    child: Container(
                      width: 38,
                      height: 38,
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.2),
                        shape: BoxShape.circle,
                      ),
                      child: const Icon(Icons.close, color: Colors.white, size: 20),
                    ),
                  ),
                ),
              ],
            ),
      body: isOmise
          ? SafeArea(
              child: OmisePaymentSection(
                order: order!,
                orderId: int.tryParse(
                      order.orderId.replaceAll('#', ''),
                    ) ??
                    _chatOrderId ??
                    0,
                initialMethod: order.preferredOmiseMethod ?? 'PROMPTPAY',
                onPaymentCompleted: () {
                  if (!mounted || _hasNavigated) return;
                  _hasNavigated = true;
                  final activeOrder = ActiveOrderState.instance.getOrder(widget.orderId);
                  if (activeOrder != null) {
                    activeOrder.orderStatus = 2;
                    activeOrder.backendStatus = 'COOKING';
                  }
                  Navigator.pushReplacement(
                    context,
                    MaterialPageRoute(
                      builder: (_) => OrderStatusPage(
                        foodTotal: widget.foodTotal,
                        deliveryFee: order.deliveryFee ?? widget.deliveryFee,
                      ),
                    ),
                  );
                },
                onFallbackToSlip: () {
                  setState(() {
                    _forceManualSlip = true;
                    _showUploadSection = false;
                  });
                  ActiveOrderState.instance.setShowUploadSection(
                    false,
                    orderId: widget.orderId,
                  );
                },
              ),
            )
          : SafeArea(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const SizedBox(height: 10),

                    if (isItemRevise) ...[
                      _buildReviseBanner(order),
                      const SizedBox(height: 14),
                    ] else if (isReupload) ...[
                      _buildSlipRequestBanner(order?.reviseReason),
                      const SizedBox(height: 14),
                    ],

                    // ── Flexible Delivery Note ──
                    if (order?.isFlexibleDelivery == true &&
                        order?.isAwaitingShopConfirmation != true &&
                        order?.isCodPayment != true) ...[
                      FlexibleDeliveryNote(
                        estimatedFee: order?.displayDeliveryFee?.isNotEmpty == true
                            ? order!.displayDeliveryFee!
                            : '฿ ${order?.deliveryFee?.toInt() ?? widget.deliveryFee.toInt()}',
                      ),
                      const SizedBox(height: 16),
                    ],

                    if (isVerifying) ...[
                      _buildVerifyingSection(),
                      const SizedBox(height: 24),
                    ] else ...[
                if (!_showUploadSection) ...[
                  // ── STEP 1: Payment details (account + optional QR) ──
                  Builder(
                    builder: (context) {
                      final qrUrl = _resolveQrUrl(order);
                      final dynamicQrPayload = order?.companyQrPayload?.trim();
                      final hasDynamicQr =
                          dynamicQrPayload != null && dynamicQrPayload.isNotEmpty;
                      final showQr = hasDynamicQr || (qrUrl != null && !_qrLoadFailed);
                      final hasAccount = _hasAccountDetails(order);
                      final isLoadingDetails =
                          !showQr &&
                          !hasAccount &&
                          (order?.paymentMethodId != null ||
                              order?.isCompanySlipPayment == true);

                      return Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(16),
                        decoration: BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(20),
                          boxShadow: [
                            BoxShadow(
                              color: Colors.black.withValues(alpha: 0.06),
                              blurRadius: 12,
                              offset: const Offset(0, 4),
                            ),
                          ],
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if (order?.isOmisePayment == true && _forceManualSlip) ...[
                              Container(
                                margin: const EdgeInsets.only(bottom: 14),
                                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                                decoration: BoxDecoration(
                                  color: const Color(0xFFF0FDF4),
                                  borderRadius: BorderRadius.circular(10),
                                  border: Border.all(color: const Color(0xFFBBF7D0)),
                                ),
                                child: Row(
                                  children: [
                                    const Icon(PhosphorIconsRegular.lightning, size: 16, color: Color(0xFF16A34A)),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: Text(
                                        'PromptPay / TrueMoney ဖြင့် တိုက်ရိုက်ပေးချေမည်လား?',
                                        style: AppFonts.poppins(
                                          fontSize: 11,
                                          fontWeight: FontWeight.w500,
                                          color: const Color(0xFF15803D),
                                        ),
                                      ),
                                    ),
                                    TextButton(
                                      onPressed: () => setState(() => _forceManualSlip = false),
                                      style: TextButton.styleFrom(
                                        padding: EdgeInsets.zero,
                                        minimumSize: Size.zero,
                                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                      ),
                                      child: Text(
                                        'ပြောင်းမည်',
                                        style: AppFonts.poppins(
                                          fontSize: 12,
                                          fontWeight: FontWeight.bold,
                                          color: AppColors.primary,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Text(
                                  context.tr('payment.payment_details'),
                                  style: AppFonts.poppins(
                                    fontSize: 15,
                                    fontWeight: FontWeight.bold,
                                    color: Colors.black87,
                                  ),
                                ),
                                if (showQr)
                                  Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      _iconActionButton(
                                        icon: PhosphorIconsRegular.downloadSimple,
                                        onTap: _saveQrToGallery,
                                      ),
                                      const SizedBox(width: 8),
                                      _iconActionButton(
                                        icon: PhosphorIconsRegular.shareNetwork,
                                        onTap: _shareQrCode,
                                      ),
                                    ],
                                  ),
                              ],
                            ),
                            const SizedBox(height: 16),
                            if (order?.isCompanySlipPayment == true) ...[
                              Container(
                                margin: const EdgeInsets.only(bottom: 12),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 8,
                                ),
                                decoration: BoxDecoration(
                                  color: const Color(0xFFF0FDF4),
                                  borderRadius: BorderRadius.circular(10),
                                  border: Border.all(
                                    color: const Color(0xFFBBF7D0),
                                  ),
                                ),
                                child: Row(
                                  children: [
                                    const Icon(
                                      PhosphorIconsFill.shieldCheck,
                                      size: 16,
                                      color: Color(0xFF16A34A),
                                    ),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: Text(
                                        'MyTogether Official Account • Instant Auto-Verify after slip upload',
                                        style: AppFonts.poppins(
                                          fontSize: 11.5,
                                          fontWeight: FontWeight.w600,
                                          color: const Color(0xFF15803D),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                            if (showQr)
                              Container(
                                width: double.infinity,
                                constraints: const BoxConstraints(minHeight: 200),
                                decoration: BoxDecoration(
                                  color: Colors.white,
                                  borderRadius: BorderRadius.circular(12),
                                ),
                                child: hasDynamicQr && order != null
                                    ? _buildDynamicPromptPayQr(
                                        dynamicQrPayload,
                                        order,
                                      )
                                    : _buildQrImage(qrUrl!),
                              ),
                            if (hasAccount &&
                                order != null &&
                                (!showQr || order.isCompanySlipPayment)) ...[
                              if (showQr) const SizedBox(height: 14),
                              _buildAccountDetails(order),
                            ],
                            if (isLoadingDetails)
                              const Padding(
                                padding: EdgeInsets.symmetric(vertical: 32),
                                child: Center(
                                  child: CustomLoadingIndicator(size: 40),
                                ),
                              ),
                          ],
                        ),
                      );
                    },
                  ),
                ] else ...[
                  // ── STEP 2: Upload Receipt ──
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(20),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.06),
                          blurRadius: 12,
                          offset: const Offset(0, 4),
                        ),
                      ],
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Row(
                              children: [
                                Container(
                                  width: 28,
                                  height: 28,
                                  decoration: const BoxDecoration(
                                    gradient: AppColors.primaryGradient,
                                    shape: BoxShape.circle,
                                  ),
                                  child: const Center(
                                    child: Text(
                                      '2',
                                      style: TextStyle(
                                        color: Colors.white,
                                        fontWeight: FontWeight.bold,
                                        fontSize: 13,
                                      ),
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 10),
                                Text(
                                  context.tr('payment.upload_receipt'),
                                  style: AppFonts.poppins(
                                    fontSize: 15,
                                    fontWeight: FontWeight.bold,
                                    color: Colors.black,
                                  ),
                                ),
                              ],
                            ),
                            // Back Button to return to Step 1
                            if (!isReupload)
                              GestureDetector(
                                onTap: () {
                                  setState(() => _showUploadSection = false);
                                  ActiveOrderState.instance
                                      .setShowUploadSection(
                                        false,
                                        orderId: widget.orderId,
                                      );
                                },
                                child: GradientText(
                                  context.tr('payment.back'),
                                  style: AppFonts.poppins(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                          ],
                        ),
                        const SizedBox(height: 4),
                        Padding(
                          padding: const EdgeInsets.only(left: 38),
                          child: Text(
                            context.tr('payment.upload_hint'),
                            style: AppFonts.poppins(
                              fontSize: 12,
                              color: Colors.grey[600],
                            ),
                          ),
                        ),
                        const SizedBox(height: 14),
                        // Upload box
                        GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: _isUploading ? null : _pickReceiptImage,
                          child: Container(
                            width: double.infinity,
                            constraints: const BoxConstraints(minHeight: 160),
                            decoration: BoxDecoration(
                              color: AppColors.primary.withValues(alpha: 0.05),
                              borderRadius: BorderRadius.circular(14),
                              border: Border.all(
                                color: AppColors.primary,
                                width: 2,
                              ),
                            ),
                            child: _receiptImage == null
                                ? _buildUploadPlaceholder()
                                : _buildReceiptPreview(),
                          ),
                        ),
                        const SizedBox(height: 10),
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Icon(
                              PhosphorIcons.info,
                              size: 14,
                              color: AppColors.primary,
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: GradientText(
                                isReupload
                                    ? context.tr('payment.receipt_requested')
                                    : context.tr('payment.receipt_visible_hint'),
                                style: AppFonts.poppins(
                                  fontSize: 11,
                                  height: 1.5,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ],
              const SizedBox(height: 20),

              // ── Payment Summary Card ──
              Container(
                padding: const EdgeInsets.all(20),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(20),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.06),
                      blurRadius: 12,
                      offset: const Offset(0, 4),
                    ),
                  ],
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () {
                        setState(() {
                          _isOrderSummaryExpanded = !_isOrderSummaryExpanded;
                        });
                      },
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Expanded(
                            child: Text(
                              context.tr('payment.summary'),
                              style: AppFonts.poppins(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: Colors.grey[500],
                                letterSpacing: 0.8,
                              ),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                _isOrderSummaryExpanded ? 'Hide' : 'Details',
                                style: AppFonts.poppins(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w500,
                                  color: AppColors.primary,
                                ),
                              ),
                              const SizedBox(width: 4),
                              Icon(
                                _isOrderSummaryExpanded ? Icons.keyboard_arrow_up : Icons.keyboard_arrow_down,
                                size: 16,
                                color: AppColors.primary,
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    if (_isOrderSummaryExpanded && order != null && order.orderItems.isNotEmpty) ...[
                      const SizedBox(height: 16),
                      ...order.orderItems.map((item) => Padding(
                            padding: const EdgeInsets.only(bottom: 12),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                if (item.imageUrl != null)
                                  ClipRRect(
                                    borderRadius: BorderRadius.circular(8),
                                    child: CachedNetworkImage(memCacheWidth: 120, 
                                      imageUrl: FileUrlUtil.resolve(item.imageUrl!),
                                      width: 40,
                                      height: 40,
                                      fit: BoxFit.cover,
                                      errorWidget: (_, _, _) => Container(
                                        width: 40,
                                        height: 40,
                                        color: Colors.grey.shade200,
                                        child: const Icon(Icons.fastfood, color: Colors.grey, size: 20),
                                      ),
                                    ),
                                  )
                                else
                                  Container(
                                    width: 40,
                                    height: 40,
                                    decoration: BoxDecoration(
                                      color: Colors.grey.shade200,
                                      borderRadius: BorderRadius.circular(8),
                                    ),
                                    child: const Icon(Icons.fastfood, size: 20, color: Colors.grey),
                                  ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        item.title,
                                        style: AppFonts.poppins(fontSize: 13, fontWeight: FontWeight.w500, color: Colors.black87),
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                      if (item.options != null && item.options!.isNotEmpty)
                                        Text(
                                          item.options!,
                                          style: AppFonts.poppins(fontSize: 11, color: Colors.grey.shade600),
                                        ),
                                    ],
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Column(
                                  crossAxisAlignment: CrossAxisAlignment.end,
                                  children: [
                                    Text(
                                      '฿ ${item.total.toInt()}',
                                      style: AppFonts.poppins(fontSize: 13, fontWeight: FontWeight.w600, color: Colors.black87),
                                    ),
                                    Text(
                                      'x${item.quantity}',
                                      style: AppFonts.poppins(fontSize: 11, color: Colors.grey.shade600),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          )),
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 4),
                        child: Divider(color: Color(0xFFEEEEEE)),
                      ),
                    ],
                    const SizedBox(height: 14),
                    _summaryRow(
                      context.tr('payment.food_price'),
                      order?.displayFoodPrice?.toFormattedPrice() ??
                          widget.foodTotal.toFormattedPrice(),
                      isValue: false,
                    ),
                    if ((order?.resolvedTaxEnable ?? true) && (order?.resolvedTaxAmount ?? 0) > 0) ...[
                      const SizedBox(height: 10),
                      _summaryRow(
                        context.tr('order_status.tax'),
                        order?.displayTaxAmount?.toFormattedPrice() ??
                            (order?.resolvedTaxAmount ?? 0).toFormattedPrice(),
                        isValue: false,
                      ),
                    ],
                    if (order?.hasAppliedCoupon == true) ...[
                      const SizedBox(height: 10),
                      OrderCouponDiscountSection(
                        couponName: order?.couponName,
                        discountAmount: order?.discountAmount ?? 0,
                        displayDiscountAmount: order?.displayDiscountAmount,
                        shopCoupon: order?.shopCoupon,
                      ),
                    ],
                    if ((order?.transactionDiscount ?? 0) > 0) ...[
                      const SizedBox(height: 10),
                      _summaryRow(
                        context.tr('order_status.transaction_discount'),
                        '- ${(order?.displayTransactionDiscount ?? order!.transactionDiscount!.toFormattedPrice())}',
                        isValue: false,
                      ),
                    ],
                    const SizedBox(height: 10),
                    if (order?.isPickupFulfillment != true &&
                        order?.hasDeliveryFeeEstimate == true &&
                        order?.isAwaitingShopConfirmation != true &&
                        order?.isFlexibleDelivery != true) ...[
                      _summaryRow(
                        context.tr('order_status.delivery_fee'),
                        '',
                        customValue: Text(
                          () {
                            final o = order!;
                            if (o.isFreeDelivery ||
                                (o.displayDeliveryFee ?? '')
                                    .toUpperCase()
                                    .contains('FREE') ||
                                (o.displayDeliveryFee ?? '').toLowerCase() ==
                                    'free') {
                              return context.tr('common.free');
                            }
                            if (o.displayDeliveryFee != null &&
                                o.displayDeliveryFee!.trim().isNotEmpty) {
                              return o.displayDeliveryFee!.toFormattedPrice();
                            }
                            return o.deliveryFee!.toFormattedPrice();
                          }(),
                          style: AppFonts.poppins(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                            color: (order!.isFreeDelivery ||
                                    (order.displayDeliveryFee ?? '')
                                        .toUpperCase()
                                        .contains('FREE') ||
                                    (order.displayDeliveryFee ?? '')
                                        .toLowerCase() ==
                                        'free')
                                ? const Color(0xFF10B981)
                                : Colors.black,
                          ),
                        ),
                        isValue: false,
                      ),
                    ],
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 12),
                      child: _DottedDivider(color: Color(0xFFCCCCCC)),
                    ),
                    _summaryRow(
                      order?.usesPayNowTotal == true
                          ? context.tr('cart.total_pay_now')
                          : context.tr('cart.total'),
                      order?.usesPayNowTotal == true
                          ? order!
                              .resolvedPayNowTotal(
                                fallbackDeliveryFee: widget.deliveryFee,
                              )
                              .toFormattedPrice()
                          : (order?.displayTotalAmount?.toFormattedPrice() ??
                              order!
                                  .resolvedGrandTotal(
                                    fallbackDeliveryFee:
                                        order.deliveryFee ??
                                            widget.deliveryFee,
                                  )
                                  .toFormattedPrice()),
                      isValue: true,
                    ),

                  ],
                ),
              ),

              const SizedBox(height: 20),

              // ── Rider Info (if available) ──
              if (order?.riderName != null &&
                  order!.riderName!.trim().isNotEmpty) ...[
                _buildRiderInfoCard(),
                const SizedBox(height: 20),
              ],



            ],
          ),
        ),
      ),
      bottomNavigationBar: (isVerifying || order == null || (order.isOmisePayment == true && !_forceManualSlip))
          ? null
          : Container(
              padding: EdgeInsets.fromLTRB(
                20,
                12,
                20,
                12 + MediaQuery.of(context).padding.bottom,
              ),
              decoration: BoxDecoration(
                color: Colors.white,
                border: Border(top: BorderSide(color: Colors.grey.shade200)),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ChatShakeAnimator(
                    orderId: _chatOrderId,
                    child: GestureDetector(
                      onTap: () {
                        final state = ActiveOrderState.instance;
                        _openChat(
                          name: state.restaurantName,
                          subtitle: context.tr('common.restaurant'),
                          avatarUrl: state.logoPath,
                        );
                      },
                      child: Row(
                        children: [
                          Expanded(
                            child: Container(
                              height: 48,
                              decoration: BoxDecoration(
                                color: Colors.white,
                                borderRadius: BorderRadius.circular(24),
                                border: Border.all(
                                  color: const Color(0xFFE2E8F0),
                                  width: 1.2,
                                ),
                                boxShadow: [
                                  BoxShadow(
                                    color: Colors.black.withValues(alpha: 0.05),
                                    blurRadius: 10,
                                    offset: const Offset(0, 3),
                                    spreadRadius: 0,
                                  ),
                                  BoxShadow(
                                    color: const Color(0xFF64748B).withValues(alpha: 0.04),
                                    blurRadius: 3,
                                    offset: const Offset(0, 1),
                                  ),
                                ],
                              ),
                              child: Material(
                                color: Colors.transparent,
                                borderRadius: BorderRadius.circular(24),
                                child: InkWell(
                                  onTap: () {
                                    HapticFeedback.lightImpact();
                                    final state = ActiveOrderState.instance;
                                    _openChat(
                                      name: state.restaurantName,
                                      subtitle: context.tr('common.restaurant'),
                                      avatarUrl: state.logoPath,
                                    );
                                  },
                                  borderRadius: BorderRadius.circular(24),
                                  splashColor: AppColors.primary.withValues(alpha: 0.1),
                                  highlightColor:
                                      AppColors.primary.withValues(alpha: 0.05),
                                  child: Row(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    children: [
                                      ChatUnreadBadge(
                                        orderId: _chatOrderId,
                                        child: const Icon(
                                          PhosphorIcons.chatCircleTextFill,
                                          color: Color(0xFF1E293B),
                                          size: 20,
                                        ),
                                      ),
                                      const SizedBox(width: 12),
                                      Text(
                                        context.tr('order_confirm.chat'),
                                        style: AppFonts.poppins(
                                          fontSize: 14,
                                          fontWeight: FontWeight.w600,
                                          color: const Color(0xFF1E293B),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Container(
                            height: 48,
                            width: 48,
                            decoration: BoxDecoration(
                              color: Colors.white,
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: const Color(0xFFE2E8F0),
                                width: 1.2,
                              ),
                              boxShadow: [
                                BoxShadow(
                                  color: Colors.black.withValues(alpha: 0.05),
                                  blurRadius: 10,
                                  offset: const Offset(0, 3),
                                  spreadRadius: 0,
                                ),
                                BoxShadow(
                                  color: const Color(0xFF64748B).withValues(alpha: 0.04),
                                  blurRadius: 3,
                                  offset: const Offset(0, 1),
                                ),
                              ],
                            ),
                            child: Material(
                              color: Colors.transparent,
                              shape: const CircleBorder(),
                              child: InkWell(
                                onTap: () {
                                  HapticFeedback.lightImpact();
                                  _makeCall(ActiveOrderState.instance.shopPhone);
                                },
                                customBorder: const CircleBorder(),
                                splashColor: AppColors.primary.withValues(alpha: 0.1),
                                highlightColor:
                                    AppColors.primary.withValues(alpha: 0.05),
                                child: const Center(
                                  child: Icon(
                                    PhosphorIcons.phoneFill,
                                    color: Color(0xFF1E293B),
                                    size: 20,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              order.usesPayNowTotal == true ? context.tr('cart.total_pay_now') : context.tr('cart.total'),
                              style: AppFonts.poppins(fontSize: 12, color: Colors.grey[600]),
                            ),
                            Text(
                              (order.isCompanySlipPayment &&
                                      order.expectedPayAmount != null &&
                                      order.expectedPayAmount! > 0)
                                  ? order.expectedPayAmount!.toFormattedPrice()
                                  : order.usesPayNowTotal == true
                                      ? order.resolvedPayNowTotal(fallbackDeliveryFee: widget.deliveryFee).toFormattedPrice()
                                      : (order.displayTotalAmount ?? order.resolvedGrandTotal(fallbackDeliveryFee: order.deliveryFee ?? widget.deliveryFee).toFormattedPrice()),
                              style: AppFonts.poppins(fontSize: 18, fontWeight: FontWeight.bold, color: AppColors.primary),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        flex: 1,
                        child: (!_showUploadSection)
                            ? PrimaryGradientButton(
                                height: 52,
                                onPressed: () {
                                  setState(() => _showUploadSection = true);
                                  ActiveOrderState.instance.setShowUploadSection(
                                    true,
                                    orderId: widget.orderId,
                                  );
                                },
                                child: Text(
                                  context.tr('payment.done_payment'),
                                  textAlign: TextAlign.center,
                                  style: AppFonts.poppins(
                                    fontSize: 14,
                                    fontWeight: FontWeight.w600,
                                    color: Colors.white,
                                  ),
                                ),
                              )
                            : PrimaryGradientButton(
                                height: 52,
                                onPressed: (canSubmit && !_isUploading)
                                    ? _submitReceipt
                                    : null,
                                isLoading: _isUploading,
                                child: Text(
                                  context.tr('payment.submit_receipt'),
                                  style: AppFonts.poppins(
                                    fontSize: 14,
                                    fontWeight: FontWeight.w600,
                                    color: Colors.white,
                                  ),
                                ),
                              ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
      ),
    );
  }

  Widget _summaryRow(
    String label,
    String value, {
    required bool isValue,
    Widget? customValue,
  }) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        if (isValue)
          GradientText(
            label,
            style: AppFonts.poppins(
              fontSize: 15,
              fontWeight: FontWeight.bold,
            ),
          )
        else
          Text(
            label,
            style: AppFonts.poppins(
              fontSize: 14,
              color: Colors.black87,
              fontWeight: FontWeight.normal,
            ),
          ),
        if (customValue != null)
          customValue
        else if (isValue)
          GradientText(
            value,
            style: AppFonts.poppins(
              fontSize: 18,
              fontWeight: FontWeight.bold,
            ),
          )
        else
          Text(
            value,
            style: AppFonts.poppins(
              fontSize: 14,
              color: Colors.black87,
              fontWeight: FontWeight.normal,
            ),
          ),
      ],
    );
  }

  Future<void> _openReviseOrder() async {
    await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => ReviseOrderPage(orderId: widget.orderId ?? ''),
      ),
    );
    // State refreshes via the ActiveOrderState listener after re-submit.
    if (mounted) setState(() {});
  }

  /// Shown when the shop sent the order back asking for a new payment slip.
  /// Surfaces the shop's reason so the user understands what to fix before
  /// re-uploading.
  Widget _buildSlipRequestBanner(String? reason) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.orange.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Colors.orange.withValues(alpha: 0.35)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(PhosphorIcons.warningCircle,
                  color: Colors.orange.shade800, size: 20),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  context.tr('payment.reupload_reason_title'),
                  style: AppFonts.poppins(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    color: Colors.orange.shade900,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            (reason != null && reason.trim().isNotEmpty)
                ? reason
                : context.tr('payment.receipt_requested'),
            style: AppFonts.poppins(fontSize: 13, color: Colors.black87),
          ),
        ],
      ),
    );
  }

  Widget _buildReviseBanner(ActiveOrderItem? order) {
    final resolved = order?.resolvedReviseInfo ??
        (items: const <String>[], reason: '');
    final reasonText = resolved.reason.isNotEmpty
        ? resolved.reason
        : context.tr('revise.banner_message');

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.orange.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Colors.orange.withValues(alpha: 0.35)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(PhosphorIcons.warningCircle,
                  color: Colors.orange.shade800, size: 20),
              const SizedBox(width: 8),
              Text(
                context.tr('revise.banner_title'),
                style: AppFonts.poppins(
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  color: Colors.orange.shade900,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          if (resolved.items.isNotEmpty) ...[
            ReviseUnavailableItemsSection(items: resolved.items),
            const SizedBox(height: 8),
            Text(
              context.tr('revise.reason_title'),
              style: AppFonts.poppins(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: Colors.orange.shade900,
              ),
            ),
            const SizedBox(height: 2),
          ],
          Text(
            reasonText,
            style: AppFonts.poppins(fontSize: 13, color: Colors.black87),
          ),
          const SizedBox(height: 12),
          SizedBox(
            width: double.infinity,
            child: PrimaryGradientButton(
              onPressed: _openReviseOrder,
              child: Text(
                context.tr('revise.review_button'),
                style: AppFonts.poppins(
                  color: Colors.white,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _makeCall(String? phone) async {
    final state = ActiveOrderState.instance;
    final shopId = int.tryParse(state.shopId ?? '');
    
    if (shopId != null && shopId > 0) {
      final shopName = state.displayShopName.isNotEmpty ? state.displayShopName : (state.restaurantName ?? 'Shop');
      final shopImageUrl = state.shopImageUrl ?? state.logoPath;
      
      final success = await CallSession().initiateCall(
        shopId: shopId,
        shopName: shopName,
        shopImageUrl: shopImageUrl,
      );
      
      if (success && mounted) {
        Navigator.push(
          context,
          MaterialPageRoute(
            builder: (_) => CallScreen(
              shopName: shopName,
              shopImageUrl: shopImageUrl,
            ),
          ),
        );
      } else if (mounted) {
        AppDialog.showToast(
          context,
          CallSession().lastErrorMessage ?? context.tr('order_status.could_not_call'),
          gradient: AppColors.primaryGradient,
          icon: Icons.phone_missed_rounded,
        );
      }
    }
  }

  Future<void> _openChat({
    required String? name,
    required String subtitle,
    String? avatarUrl,
  }) async {
    final orderId = _chatOrderId;
    if (orderId == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.tr('chat.order_unavailable'))),
      );
      return;
    }

    ChatUnreadController.instance.clear(orderId);

    final peerName = (name == null || name.trim().isEmpty) ? subtitle : name;
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => ChatPage(
          orderId: orderId,
          peerName: peerName,
          peerSubtitle: subtitle,
          avatarUrl: avatarUrl,
        ),
      ),
    );
  }

  Widget _buildRiderInfoCard() {
    final order = ActiveOrderState.instance.getOrder(widget.orderId);
    final name = order?.riderName ?? context.tr('payment.unknown_rider');
    final phone = order?.riderPhone ?? context.tr('payment.no_phone');

    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.06),
            blurRadius: 12,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Row(
        children: [
          Container(
            width: 50,
            height: 50,
            decoration: BoxDecoration(
              color: AppColors.primary.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(12),
            ),
            child: const GradientIcon(icon: PhosphorIconsFill.moped, size: 28),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  name,
                  style: AppFonts.poppins(
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                    color: Colors.black87,
                  ),
                ),
                Text(
                  phone,
                  style: AppFonts.poppins(
                    fontSize: 13,
                    color: Colors.grey[600],
                  ),
                ),
                if (order?.riderVehicleNumber != null &&
                    order!.riderVehicleNumber!.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: GradientText(
                      context.trArgs('payment.vehicle_no', {'number': order.riderVehicleNumber!}),
                      style: AppFonts.poppins(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
              ],
            ),
          ),
          GestureDetector(
            onTap: () {
              // Call rider logic if needed
            },
            child: Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                gradient: AppColors.primaryGradient,
                borderRadius: BorderRadius.circular(12),
              ),
              child: const Icon(
                PhosphorIconsFill.phoneCall,
                color: Colors.white,
                size: 22,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ── Helpers ──────────────────────────────────────────────────────────────────

class _CameraUploadIcon extends StatelessWidget {
  const _CameraUploadIcon();

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 60,
      height: 60,
      decoration: const BoxDecoration(
        color: Colors.white,
        shape: BoxShape.circle,
        boxShadow: [BoxShadow(color: Colors.black12, blurRadius: 8)],
      ),
      child: GradientIcon(icon: PhosphorIcons.cameraPlus, size: 28),
    );
  }
}

class _UploadText extends StatelessWidget {
  const _UploadText();

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Text(
          context.tr('payment.tap_to_upload'),
          style: AppFonts.poppins(
            fontSize: 15,
            fontWeight: FontWeight.w600,
            color: Colors.black87,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          context.tr('payment.or_take_photo'),
          style: AppFonts.poppins(fontSize: 13, color: Colors.grey[500]),
        ),
      ],
    );
  }
}

Widget _buildStepIndicator({required int stepNum, required String title, required bool isActive}) {
  return Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Container(
        width: 24,
        height: 24,
        decoration: BoxDecoration(
          color: isActive ? Colors.white : Colors.white.withValues(alpha: 0.3),
          shape: BoxShape.circle,
        ),
        child: Center(
          child: Text(
            stepNum.toString(),
            style: AppFonts.poppins(
              fontSize: 12,
              fontWeight: FontWeight.bold,
              color: isActive ? AppColors.primary : Colors.white,
            ),
          ),
        ),
      ),
      const SizedBox(width: 8),
      Text(
        title,
        style: AppFonts.poppins(
          fontSize: 13,
          fontWeight: FontWeight.w600,
          color: isActive ? Colors.white : Colors.white.withValues(alpha: 0.7),
        ),
      ),
    ],
  );
}

class _SlowProgressIndicator extends StatefulWidget {
  const _SlowProgressIndicator();

  @override
  State<_SlowProgressIndicator> createState() => _SlowProgressIndicatorState();
}

class _SlowProgressIndicatorState extends State<_SlowProgressIndicator> with SingleTickerProviderStateMixin {
  late AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(vsync: this, duration: const Duration(milliseconds: 2000))..repeat();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, child) {
        return Align(
          alignment: Alignment(-2.5 + (_controller.value * 5.0), 0),
          child: FractionallySizedBox(
            widthFactor: 0.4,
            child: Container(
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(4),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _DottedDivider extends StatelessWidget {
  final Color color;

  const _DottedDivider({this.color = Colors.grey});

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        const dashWidth = 4.0;
        final dashCount = (constraints.constrainWidth() / (2 * dashWidth))
            .floor();
        return Flex(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          direction: Axis.horizontal,
          children: List.generate(dashCount, (_) {
            return SizedBox(
              width: dashWidth,
              height: 1,
              child: DecoratedBox(decoration: BoxDecoration(color: color)),
            );
          }),
        );
      },
    );
  }
}

