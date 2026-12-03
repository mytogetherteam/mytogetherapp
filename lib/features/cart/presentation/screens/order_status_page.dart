import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:geolocator/geolocator.dart';
import 'package:mytogetherapp/core/localization/app_translations.dart';
import 'package:mytogetherapp/core/notifications/notification_service.dart';
import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:mytogetherapp/core/theme/app_fonts.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import '../../../../core/utils/price_formatter.dart';
import '../../../../core/utils/time_formatter.dart';
import 'package:webview_flutter/webview_flutter.dart';
import '../../../../core/utils/file_url_util.dart';
import 'package:cached_network_image/cached_network_image.dart';
import '../../../../core/theme/app_colors.dart';
import 'dart:ui' as ui;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:phosphoricons_flutter/phosphoricons_flutter.dart';
import '../../../../core/presentation/widgets/gradient_icon.dart';
import '../../../../core/presentation/widgets/gradient_text.dart';
import '../../../../core/network/websocket_service.dart';
import '../../../../core/network/api_client.dart';
import 'package:dio/dio.dart';
import '../../../../core/utils/navigation_controller.dart';
import '../../../../core/presentation/widgets/custom_loading_indicator.dart';
import '../../../../core/presentation/widgets/animated_dots_text.dart';
import '../../data/active_order_state.dart';
import '../../../coupons/presentation/widgets/order_coupon_discount_section.dart';
import '../widgets/flexible_delivery_note.dart';
import 'order_complete_page.dart';
import 'awaiting_payment_page.dart';
import 'order_cancel_page.dart';
import '../../../home/data/repositories/restaurant_repository.dart';
import '../../../home/presentation/widgets/my_together_verified_badge.dart';
import '../../../../core/presentation/widgets/primary_gradient_button.dart';
import '../../../chat/presentation/screens/chat_page.dart';
import '../../../chat/data/services/chat_unread_controller.dart';
import '../../../chat/presentation/widgets/chat_unread_badge.dart';
import '../../../chat/presentation/widgets/chat_shake_animator.dart';
import 'package:url_launcher/url_launcher.dart';
import '../widgets/pickup_order_qr_card.dart';
import '../widgets/order_payment_bottom_sheet.dart';
import '../../../../app.dart';
import 'package:mytogetherapp/features/call/presentation/screens/call_screen.dart';
import '../../../call/data/call_session.dart';
import '../widgets/food_game/food_game_banner.dart';
import '../../../home/data/shop_storage.dart';
import '../../../../core/utils/image_utils.dart';
import '../../data/cart_manager.dart';
import '../../../../core/auth/auth_service.dart';
import '../../../../core/network/media_url.dart';
import '../../../auth/data/auth_remote_data_source.dart';
import '../../../../core/presentation/widgets/app_dialog.dart';

class OrderStatusPage extends StatefulWidget {
  final double foodTotal;
  final double deliveryFee;
  final bool autoShowPaymentSheet;
  final String? orderId;

  static bool isCurrentlyVisible = false;

  const OrderStatusPage({
    super.key,
    required this.foodTotal,
    required this.deliveryFee,
    this.autoShowPaymentSheet = false,
    this.orderId,
  });

  @override
  State<OrderStatusPage> createState() => _OrderStatusPageState();
}

class _OrderStatusPageState extends State<OrderStatusPage>
    with TickerProviderStateMixin, WidgetsBindingObserver, RouteAware {
  int _currentStatus = 1;
  String? _backendStatus;
  static final Set<String> _shownDeliveryFeeOrderIds = {};
  bool _isPaymentSheetShowing = false;

  static void _markDeliveryFeeShown(String orderId) {
    final cleanId = orderId.replaceAll('#', '').trim();
    if (cleanId.isEmpty) return;
    _shownDeliveryFeeOrderIds.add(cleanId);
    _shownDeliveryFeeOrderIds.add(orderId);
    SharedPreferences.getInstance().then((prefs) {
      prefs.setBool('shown_delivery_fee_$cleanId', true);
    }).catchError((_) {});
  }

  Future<void> _openPaymentBottomSheet() async {
    if (_isPaymentSheetShowing || !mounted) return;
    final orderIdStr = widget.orderId ?? ActiveOrderState.instance.orderId;
    final order = ActiveOrderState.instance.getOrder(orderIdStr);
    if (order == null) return;

    _isPaymentSheetShowing = true;
    final intId = _currentOrderId ??
        int.tryParse(order.orderId.replaceAll('#', '')) ??
        0;

    await OrderPaymentBottomSheet.show(
      context,
      order: order,
      orderId: intId,
      foodTotal: widget.foodTotal,
      deliveryFee: ActiveOrderState.instance.deliveryFee ?? widget.deliveryFee,
      onPaymentCompleted: () {
        final active = ActiveOrderState.instance.getOrder(order.orderId);
        if (active != null) {
          active.orderStatus = 2;
          active.backendStatus = 'COOKING';
        }
        if (mounted) {
          setState(() {
            _currentStatus = 2;
            _backendStatus = 'COOKING';
          });
          _animateToStatus(2);
        }
      },
    );

    _isPaymentSheetShowing = false;
    if (mounted) setState(() {});
  }

  GoogleMapController? _mapController;
  // ignore: unused_field
  Set<Marker> _markers = {};
  // ignore: unused_field
  Set<Polyline> _polylines = {};
  BitmapDescriptor? _homeIcon;
  BitmapDescriptor? _shopIcon;
  BitmapDescriptor? _bikeIcon;
  Offset _shopMarkerAnchor = const Offset(0.5, 1.0);
  Offset _userMarkerAnchor = const Offset(0.5, 1.0);
  String? _lastShopMarkerKey;
  String? _lastUserMarkerKey;
  bool _isRebuildingShopMarker = false;
  bool _isRebuildingUserMarker = false;
  String? _cachedGradientRouteKey;
  Set<Polyline> _cachedGradientPolylines = {};
  LatLng? _animatedBikeLocation;
  double _bikeHeading = 0.0;
  Timer? _riderAnimTimer;
  Timer? _sandboxRouteGlideTimer;
  Timer? _liveGpsFallbackTimer;
  DateTime? _lastLiveWsAt;
  DateTime? _lastOffRouteFetchAt;
  bool _isFetchingLiveRiderRoute = false;
  List<LatLng>? _liveRiderRouteOverride;
  double _sandboxRouteProgress = 0.25;
  Timer? _deliveryCountdownTimer;
  bool _isFetchingRoute = false;
  final DraggableScrollableController _sheetController =
      DraggableScrollableController();

  late AnimationController _processingController;

  WebViewController? _webController;
  bool _webViewError = false;
  String? _lastInitedUrl;
  bool _isFullScreenTracking = false;

  StreamSubscription? _orderSubscription;

  /// Remote Order-position banner (waiting/cooking visual). Null = use asset GIF.
  // ignore: unused_field
  String? _orderWaitingImageUrl;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (route is PageRoute) {
      App.routeObserver.subscribe(this, route);
    }
  }

  Future<void> _fetchOrderWaitingBanner() async {
    try {
      final banners = await RestaurantRepository.instance.getBanners(
        position: 'Order',
      );
      if (!mounted || banners.isEmpty) return;
      final url = banners.first.imageUrl;
      if (url.isEmpty) return;
      setState(() => _orderWaitingImageUrl = url);
    } catch (e) {
      if (kDebugMode) debugPrint('order_status_page.dart: ignored error: $e');
    }
  }

  Future<void> _ensureShopLogo() async {
    final state = ActiveOrderState.instance;
    final hasLogo = (state.logoPath != null && state.logoPath!.trim().isNotEmpty) ||
        (state.shopLogo != null && state.shopLogo!.trim().isNotEmpty) ||
        (state.shopImageUrl != null && state.shopImageUrl!.trim().isNotEmpty);
    if (hasLogo) return;

    final rawShopId = state.restaurantId ?? state.shopId;
    final cleanId = rawShopId?.replaceAll(RegExp(r'[^0-9]'), '') ?? '';
    final id = int.tryParse(cleanId);

    if (id != null && id > 0) {
      try {
        final cachedShop = await ShopStorage.getShop(id);
        if (cachedShop != null) {
          final logo = ShopImageResolver.resolveShopAvatarFromJson(cachedShop) ??
              cachedShop['logoUrl']?.toString() ??
              cachedShop['coverUrl']?.toString();
          if (logo != null && logo.isNotEmpty) {
            final fullUrl = FileUrlUtil.resolve(logo);
            if (mounted) {
              setState(() {
                state.logoPath = fullUrl;
                state.shopLogo = fullUrl;
                state.shopImageUrl = fullUrl;
              });
              _rebuildShopMarker();
              return;
            }
          }
        }

        final restaurant = await RestaurantRepository.instance.getShopById(id);
        final resolved = restaurant.logoPath.isNotEmpty
            ? restaurant.logoPath
            : restaurant.imagePath;
        if (resolved.isNotEmpty && mounted) {
          final fullUrl = FileUrlUtil.resolve(resolved);
          if (mounted) {
            setState(() {
              state.logoPath = fullUrl;
              state.shopLogo = fullUrl;
              state.shopImageUrl = fullUrl;
            });
            _rebuildShopMarker();
            return;
          }
        }
      } catch (e) {
        if (kDebugMode) debugPrint('order_status_page.dart: _ensureShopLogo error: $e');
      }
    }

    // Fallback: match shop from CartManager if shopId is not available
    final name = (state.storeName ?? state.restaurantName)?.trim().toLowerCase();
    if (name != null && name.isNotEmpty && name != 'shop') {
      for (final store in CartManager.instance.stores) {
        if (store.name.trim().toLowerCase() == name ||
            store.nameKey.trim().toLowerCase() == name) {
          if (store.shopImageUrl != null && store.shopImageUrl!.isNotEmpty) {
            final fullUrl = FileUrlUtil.resolve(store.shopImageUrl!);
            if (mounted) {
              setState(() {
                state.logoPath = fullUrl;
                state.shopLogo = fullUrl;
                state.shopImageUrl = fullUrl;
                if (store.shopId != null) {
                  state.restaurantId = store.shopId.toString();
                  state.shopId = store.shopId.toString();
                }
              });
              _rebuildShopMarker();
              return;
            }
          }
        }
      }
    }
  }

  Future<void> _ensureUserProfile() async {
    final auth = AuthService();
    if (!auth.isLoggedIn) return;
    final currentAvatar = auth.currentUser?.avatarUrl;
    if (currentAvatar != null && currentAvatar.trim().isNotEmpty) return;

    try {
      final profile = await AuthRemoteDataSource().getUserProfile();
      await auth.updateCurrentUser(profile);
      if (mounted) {
        setState(() {});
        _rebuildUserMarker();
      }
    } catch (e) {
      if (kDebugMode) {
        debugPrint('order_status_page.dart: _ensureUserProfile error: $e');
      }
    }
  }

  @override
  void initState() {
    super.initState();
    OrderStatusPage.isCurrentlyVisible = true;
    if (widget.orderId != null && widget.orderId!.isNotEmpty) {
      ActiveOrderState.instance.focusOrder(widget.orderId!);
    }
    final initialOrderIdStr = widget.orderId ?? ActiveOrderState.instance.orderId;
    if (initialOrderIdStr != null && initialOrderIdStr.isNotEmpty) {
      final clean = initialOrderIdStr.replaceAll('#', '').trim();
      SharedPreferences.getInstance().then((prefs) {
        if (prefs.getBool('shown_delivery_fee_$clean') == true) {
          _shownDeliveryFeeOrderIds.add(clean);
          _shownDeliveryFeeOrderIds.add(initialOrderIdStr);
        }
      }).catchError((_) {});
    }
    _currentStatus = ActiveOrderState.instance.orderStatus.clamp(1, 4);
    _backendStatus = ActiveOrderState.instance.backendStatus;
    _fetchOrderWaitingBanner();
    _ensureShopLogo();
    _ensureUserProfile();

    if ((widget.autoShowPaymentSheet || (_currentStatus == 1 && _isVerifiedShop)) &&
        _isVerifiedShop &&
        !ActiveOrderState.instance.isCodPayment) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _currentStatus == 1 && _isVerifiedShop && !ActiveOrderState.instance.isCodPayment) {
          _openPaymentBottomSheet();
        }
      });
    }

    // Auto-navigate if already completed
    if (ActiveOrderState.instance.orderStatus == 4) {
      Future.delayed(const Duration(seconds: 2), () => _navigateToComplete());
    }

    _buildCustomMarkers().then((_) {
      if (mounted) {
        _fetchRouteIfNeeded();
        _updateMarkers();
        if (_currentStatus >= 3) {
          _syncRealRiderLocation();
        }
      }
    });

    // Processing animation for current segment (repeating 0 -> 1)
    _processingController = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 3),
    )..repeat();

    // Initial animation position based on starting status
    _animateToStatus(_currentStatus);

    // Initialize WebView whenever a real Lalamove Share Link (or external tracking URL) is present
    // so customer sees Lalamove's hosted real-time map with zero REST API polling.
    final state = ActiveOrderState.instance;
    if (_currentStatus >= 2 &&
        !_useNativeLiveMap &&
        state.deliveryTrackingUrl != null &&
        state.deliveryTrackingUrl!.isNotEmpty) {
      _initWebView(state.deliveryTrackingUrl!);
    }

    // Connect to WebSockets with force: true to ensure topic subscriptions are refreshed with the current orderId
    WebSocketService().connect(force: true);

    _deliveryCountdownTimer = Timer.periodic(const Duration(seconds: 30), (_) {
      if (mounted && _currentStatus == 3) {
        setState(() {});
      }
    });

    // Lightweight DB-only reconciliation fallback if WebSocket drops (no Lalamove REST polling).
    _liveGpsFallbackTimer = Timer.periodic(const Duration(seconds: 30), (_) {
      if (!mounted || _currentStatus != 3 || !_isLalamoveOrder) return;
      final lastWs = _lastLiveWsAt;
      if (lastWs == null ||
          DateTime.now().difference(lastWs) >= const Duration(seconds: 30)) {
        _reconcileWithBackend();
      }
    });

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _checkRiderNearAlert();
    });

    // Reconcile with the backend on open and on resume so a stale local status
    // (from missed WebSocket events) can't keep the user on an earlier stage
    // than the order has actually reached.
    WidgetsBinding.instance.addObserver(this);
    _reconcileWithBackend();

    // Track unread chat messages for this order so the chat icon can badge them.
    ChatUnreadController.instance.start();
    final chatOrderId = _currentOrderId;
    if (chatOrderId != null) {
      ChatUnreadController.instance.refreshOrder(chatOrderId);
    }

    _orderSubscription = WebSocketService().orderUpdates.listen((update) {
      if (mounted) {
        _lastLiveWsAt = DateTime.now();
        final state = ActiveOrderState.instance;
        setState(() {
          // Map ActiveOrderState orderStatus (0-4) to local _currentStatus (1-4)
          _currentStatus = state.orderStatus.clamp(1, 4);
          _backendStatus = state.backendStatus;

          if (_currentStatus >= 3) {
            _syncRealRiderLocation();
            _updateMarkers();
          } else {
            _riderAnimTimer?.cancel();
            _riderAnimTimer = null;
            _sandboxRouteGlideTimer?.cancel();
            _sandboxRouteGlideTimer = null;
            _animatedBikeLocation = null;
            _updateMarkers();
          }

          // Trigger WebView init once when Lalamove Share Link (or external tracking URL) arrives.
          // Share Link is portable and self-updating — fetch once per order/link.
          if (_currentStatus >= 2 &&
              !_useNativeLiveMap &&
              state.deliveryTrackingUrl != null &&
              state.deliveryTrackingUrl!.isNotEmpty &&
              state.deliveryTrackingUrl != _lastInitedUrl) {
            _initWebView(state.deliveryTrackingUrl!);
          }
        });
        _checkRiderNearAlert();
        if (state.routePoints.isEmpty) {
          _fetchRouteIfNeeded();
        }

        // Auto-navigate when status becomes COMPLETED (4)
        if (state.orderStatus == 4) {
          Future.delayed(
            const Duration(seconds: 2),
            () => _navigateToComplete(),
          );
        }

        if (state.orderStatus == -1) {
          final order = state.getOrder(state.orderId);
          Navigator.pushReplacement(
            context,
            MaterialPageRoute(
              builder: (_) => OrderCancelPage(
                orderId: state.orderId ?? '',
                reason: order?.cancelReason,
                shopId: order?.shopId,
                shopName:
                    order?.shopName ??
                    order?.restaurantName ??
                    order?.storeName,
                shopNameMm: order?.shopNameMm ?? order?.statusLabelMm,
                shopNameTh: order?.shopNameTh ?? order?.statusLabelTh,
                shopLogo: order?.shopLogo ?? order?.logoPath,
                shopImageUrl: order?.shopImageUrl,
              ),
            ),
          );
          return;
        }

        // Auto-navigate back to Payment ONLY when the shop explicitly requested
        // a (new) payment slip. Gating on isSlipRequested prevents other
        // status-1 states (e.g. payment verified in flight) from bouncing the
        // user off the status screen.
        if (state.orderStatus == 1 &&
            state.isSlipRequested &&
            !state.isPaymentChecking &&
            !state.isCodPayment) {
          if (!state.hasNotifiedSlipRequest) {
            state.setNotifiedSlipRequest(true);
          }
          final currentOrder = state.getOrder(state.orderId);
          if (currentOrder?.isVerified == true) {
            _openPaymentBottomSheet();
          } else if (!AwaitingPaymentPage.isCurrentlyVisible) {
            Navigator.pushReplacement(
              context,
              MaterialPageRoute(
                builder: (_) => AwaitingPaymentPage(
                  orderId: state.orderId,
                  foodTotal: widget.foodTotal,
                  deliveryFee: state.deliveryFee ?? widget.deliveryFee,
                ),
              ),
            );
          }
        }
      }
    });

    // Proactively fetch restaurant address if missing (e.g. on app restart)
    _recoverMissingRestaurantAddress();
  }

  Future<void> _recoverMissingRestaurantAddress() async {
    final state = ActiveOrderState.instance;
    if ((state.restaurantAddress == null || state.restaurantAddress!.isEmpty) &&
        state.restaurantId != null) {
      try {
        final id = int.tryParse(state.restaurantId!);
        if (id != null) {
          final shop = await RestaurantRepository.instance.getShopById(id);
          if (mounted) {
            setState(() {
              state.restaurantAddress =
                  shop.address ?? shop.addressEn ?? shop.addressTh;
              state.saveToPrefs();
            });
          }
        }
      } catch (e) {
        // Ignore error recovering restaurant address
      }
    }
  }

  void _initWebView(String url) {
    _lastInitedUrl = url;
    _webViewError = false;

    // Safety check for scheme
    final uri = Uri.tryParse(url);
    if (uri == null || !uri.hasScheme) {
      if (mounted) setState(() => _webViewError = true);
      return;
    }

    final isLalamoveShare = url.toLowerCase().contains('lalamove');
    _webController = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setNavigationDelegate(
        NavigationDelegate(
          onPageFinished: (_) {
            if (isLalamoveShare && _webController != null) {
              // Cleanly minimize floating branding/download banners so the live map stays focused
              _webController!.runJavaScript('''
                (function() {
                  try {
                    var style = document.createElement('style');
                    style.innerHTML = [
                      '[class*="download-banner"], [class*="DownloadBanner"], [class*="app-banner"], [class*="AppBanner"] { display: none !important; }',
                      'header, [class*="Header"], [class*="floating-btn"], [class*="FloatingButton"] { display: none !important; }'
                    ].join(' ');
                    document.head.appendChild(style);
                  } catch (e) {}
                })();
              ''').catchError((_) {});
            }
          },
          onWebResourceError: (error) {
            if (mounted) {
              setState(() => _webViewError = true);
            }
          },
          onNavigationRequest: (request) => NavigationDecision.navigate,
        ),
      )
      ..loadRequest(uri);
  }

  void _animateToStatus(int status) {
    // This method is now legacy as segment colors update via setState
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _reconcileWithBackend();
    }
  }

  /// Fetches the authoritative order status from the backend and syncs the
  /// stepper / completion navigation, covering cases where live WebSocket
  /// updates were missed while the app was backgrounded or disconnected.
  Future<void> _reconcileWithBackend() async {
    await ActiveOrderState.instance.syncActiveOrder(
      orderId: widget.orderId ?? ActiveOrderState.instance.orderId,
    );
    if (!mounted) return;
    _ensureShopLogo();
    final state = ActiveOrderState.instance;
    final status = state.orderStatus;
    setState(() {
      _currentStatus = status.clamp(1, 4);
      if (_currentStatus >= 2 &&
          !_useNativeLiveMap &&
          state.deliveryTrackingUrl != null &&
          state.deliveryTrackingUrl!.isNotEmpty &&
          state.deliveryTrackingUrl != _lastInitedUrl) {
        _initWebView(state.deliveryTrackingUrl!);
      }
    });
    _checkRiderNearAlert();

    await _fetchRouteIfNeeded();
    if (_currentStatus >= 3) {
      _syncRealRiderLocation();
    } else {
      _riderAnimTimer?.cancel();
      _riderAnimTimer = null;
      _sandboxRouteGlideTimer?.cancel();
      _sandboxRouteGlideTimer = null;
      _animatedBikeLocation = null;
    }
    _updateMarkers();
    _fitBounds();

    if (status == -1) {
      final order = state.getOrder(state.orderId);
      Navigator.pushReplacement(
        context,
        MaterialPageRoute(
          builder: (_) => OrderCancelPage(
            orderId: state.orderId ?? '',
            reason: order?.cancelReason,
            shopId: order?.shopId,
            shopName:
                order?.shopName ?? order?.restaurantName ?? order?.storeName,
            shopNameMm: order?.shopNameMm ?? order?.statusLabelMm,
            shopNameTh: order?.shopNameTh ?? order?.statusLabelTh,
            shopLogo: order?.shopLogo ?? order?.logoPath,
            shopImageUrl: order?.shopImageUrl,
          ),
        ),
      );
      return;
    }

    if (status == 4) {
      Future.delayed(const Duration(seconds: 1), _navigateToComplete);
    }
  }

  @override
  void dispose() {
    OrderStatusPage.isCurrentlyVisible = false;
    _riderAnimTimer?.cancel();
    _sandboxRouteGlideTimer?.cancel();
    _liveGpsFallbackTimer?.cancel();
    _deliveryCountdownTimer?.cancel();
    _mapController?.dispose();
    _sheetController.dispose();
    _processingController.dispose();
    App.routeObserver.unsubscribe(this);
    WidgetsBinding.instance.removeObserver(this);
    _orderSubscription?.cancel();
    super.dispose();
  }

  void _navigateToComplete() {
    if (!mounted) return;
    OrderCompletePage.navigateReplacing(context);
  }

  void _goHome() {
    _orderSubscription?.cancel();
    NavigationController.instance.goToFoodTab();
    Navigator.of(context).popUntil((route) => route.isFirst);
  }

  static final Dio _publicImageDio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 6),
      receiveTimeout: const Duration(seconds: 6),
      responseType: ResponseType.bytes,
      followRedirects: true,
      headers: {'Accept': 'image/*, */*'},
    ),
  );

  Future<ui.Image?> _loadNetworkImage(String url) async {
    final cleanUrl = url.trim();
    if (cleanUrl.isEmpty ||
        (!cleanUrl.startsWith('http://') && !cleanUrl.startsWith('https://'))) {
      return null;
    }

    // 1. Prefer CachedNetworkImageProvider (uses Flutter's shared disk cache
    // and clean HTTP without AuthInterceptor's Bearer token, which S3 rejects).
    try {
      final completer = Completer<ui.Image?>();
      final provider = CachedNetworkImageProvider(cleanUrl);
      final stream = provider.resolve(const ImageConfiguration());
      late ImageStreamListener listener;
      listener = ImageStreamListener(
        (ImageInfo info, bool _) {
          if (!completer.isCompleted) {
            completer.complete(info.image);
          }
          stream.removeListener(listener);
        },
        onError: (Object error, StackTrace? stackTrace) {
          if (!completer.isCompleted) {
            completer.complete(null);
          }
          stream.removeListener(listener);
        },
      );
      stream.addListener(listener);
      final cachedImg = await completer.future
          .timeout(const Duration(seconds: 6), onTimeout: () {
        stream.removeListener(listener);
        return null;
      });
      if (cachedImg != null) return cachedImg;
    } catch (e) {
      if (kDebugMode) {
        debugPrint(
          'order_status_page.dart: CachedNetworkImageProvider failed for $cleanUrl: $e',
        );
      }
    }

    // 2. Clean standalone Dio fallback (NO AuthInterceptor / NO Bearer header)
    try {
      final response = await _publicImageDio.get<List<int>>(cleanUrl);
      final bytes = response.data;
      if (bytes == null || bytes.isEmpty) return null;
      final codec = await ui.instantiateImageCodec(
        Uint8List.fromList(bytes),
        targetWidth: 160,
      );
      final frame = await codec.getNextFrame();
      return frame.image;
    } catch (e) {
      if (kDebugMode) {
        debugPrint(
          'order_status_page.dart: _loadNetworkImage fallback failed for $cleanUrl: $e',
        );
      }
      return null;
    }
  }

  /// Resolves a raw image path/URL and attempts both CDN/S3 (`FileUrlUtil`)
  /// and backend media base (`resolveMediaUrl`) if needed.
  Future<ui.Image?> _loadResolvedImage(String? rawValue) async {
    if (rawValue == null || rawValue.trim().isEmpty) return null;
    final trimmed = rawValue.trim();

    if (trimmed.startsWith('assets/')) {
      try {
        final byteData = await rootBundle.load(trimmed);
        final codec = await ui.instantiateImageCodec(
          byteData.buffer.asUint8List(),
          targetWidth: 160,
        );
        final frame = await codec.getNextFrame();
        return frame.image;
      } catch (_) {
        return null;
      }
    }

    final primaryUrl = FileUrlUtil.resolve(trimmed);
    if (primaryUrl.isNotEmpty) {
      final img = await _loadNetworkImage(primaryUrl);
      if (img != null) return img;
    }

    final fallbackUrl = resolveMediaUrl(trimmed);
    if (fallbackUrl.isNotEmpty && fallbackUrl != primaryUrl) {
      return await _loadNetworkImage(fallbackUrl);
    }
    return null;
  }

  void _paintCircularImage(
    Canvas canvas,
    ui.Image image,
    Offset center,
    double radius,
  ) {
    final src = Rect.fromLTWH(
      0,
      0,
      image.width.toDouble(),
      image.height.toDouble(),
    );
    final scale = math.max(
      (radius * 2) / src.width,
      (radius * 2) / src.height,
    );
    final scaledW = src.width * scale;
    final scaledH = src.height * scale;
    final dst = Rect.fromCenter(
      center: center,
      width: scaledW,
      height: scaledH,
    );

    canvas.save();
    canvas.clipPath(Path()..addOval(Rect.fromCircle(center: center, radius: radius)));
    canvas.drawImageRect(image, src, dst, Paint()..filterQuality = FilterQuality.high);
    canvas.restore();
  }

  Future<BitmapDescriptor> _createBikeMarker() async {
    try {
      final byteData = await rootBundle.load('assets/images/delivery_bike_top.png');
      const double logicalSize = 50.0;
      const double pixelRatio = 2.5;
      final int pixelSize = (logicalSize * pixelRatio).round();

      final codec = await ui.instantiateImageCodec(
        byteData.buffer.asUint8List(),
        targetWidth: pixelSize,
      );
      final frame = await codec.getNextFrame();
      final img = frame.image;

      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder);
      canvas.scale(pixelRatio, pixelRatio);

      // Soft centered drop shadow under the top-down vehicle for realistic depth on Google Map
      canvas.drawOval(
        Rect.fromCenter(
          center: const Offset(logicalSize / 2, logicalSize / 2 + 2.0),
          width: logicalSize * 0.56,
          height: logicalSize * 0.78,
        ),
        Paint()
          ..color = Colors.black.withValues(alpha: 0.22)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 3.0),
      );

      final src = Rect.fromLTWH(0, 0, img.width.toDouble(), img.height.toDouble());
      final dst = Rect.fromLTWH(2, 2, logicalSize - 4, logicalSize - 4);
      canvas.drawImageRect(img, src, dst, Paint()..filterQuality = FilterQuality.high);

      final finalImg = await recorder.endRecording().toImage(pixelSize, pixelSize);
      final pngBytes = await finalImg.toByteData(format: ui.ImageByteFormat.png);
      if (pngBytes != null) {
        return BitmapDescriptor.bytes(
          pngBytes.buffer.asUint8List(),
          imagePixelRatio: pixelRatio,
          width: logicalSize,
          height: logicalSize,
        );
      }
    } catch (e) {
      if (kDebugMode) debugPrint('Error creating bike marker: $e');
    }
    return BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueOrange);
  }

  Future<BitmapDescriptor> _buildShopMarker() async {
    final state = ActiveOrderState.instance;
    final order = state.getOrder(widget.orderId ?? state.orderId);
    String? rawLogo = state.logoPath ??
        state.shopLogo ??
        state.shopImageUrl ??
        order?.logoPath ??
        order?.shopLogo ??
        order?.shopImageUrl;

    // Immediate cached shop lookup if ActiveOrderState hasn't populated logo yet
    if (rawLogo == null || rawLogo.trim().isEmpty) {
      final rawShopId = state.restaurantId ?? state.shopId ?? order?.shopId;
      final cleanId = rawShopId?.replaceAll(RegExp(r'[^0-9]'), '') ?? '';
      final id = int.tryParse(cleanId);
      if (id != null && id > 0) {
        try {
          final cachedShop = await ShopStorage.getShop(id);
          if (cachedShop != null) {
            rawLogo = ShopImageResolver.resolveShopAvatarFromJson(cachedShop) ??
                cachedShop['logoUrl']?.toString() ??
                cachedShop['coverUrl']?.toString();
          }
        } catch (_) {}
      }
    }

    final shopName = state.displayShopName.isNotEmpty
        ? state.displayShopName
        : 'Restaurant';
    _lastShopMarkerKey = '$shopName|${rawLogo?.trim() ?? ''}';

    final logoImage = await _loadResolvedImage(rawLogo);
    return _drawShopBubbleMarker(name: shopName, logoImage: logoImage);
  }

  Future<BitmapDescriptor> _drawShopBubbleMarker({
    required String name,
    ui.Image? logoImage,
  }) async {
    const double pixelRatio = 2.5;
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    canvas.scale(pixelRatio, pixelRatio);

    const double margin = 6.0;
    const double boxHeight = 36.0;
    const double logoSize = 26.0;
    const double leftPad = 6.0;
    const double rightPad = 12.0;
    const double gap = 7.0;
    const double maxTextWidth = 152.0;
    const double dotGap = 5.0;
    const double dotOuterRadius = 7.5;
    const double dotInnerRadius = 5.0;

    final textPainter = TextPainter(
      text: TextSpan(
        text: name,
        style: AppFonts.poppins(
          fontSize: 12.0,
          fontWeight: FontWeight.w700,
          color: const Color(0xFF0F172A),
        ),
      ),
      textDirection: TextDirection.ltr,
      maxLines: 1,
      ellipsis: '...',
    )..layout(maxWidth: maxTextWidth);

    final double boxWidth = leftPad + logoSize + gap + textPainter.width + rightPad;
    final double totalW = boxWidth + margin * 2;
    final double dotCenterY = margin + boxHeight + dotGap + dotOuterRadius;
    final double totalH = dotCenterY + dotOuterRadius + margin;
    final double centerX = totalW / 2;

    // 1. Pill Card with soft unclipped shadow & vibrant pink border
    final pillRect = Rect.fromLTWH(margin, margin, boxWidth, boxHeight);
    final pillRRect = RRect.fromRectAndRadius(
      pillRect,
      const Radius.circular(boxHeight / 2),
    );
    canvas.drawRRect(
      pillRRect.shift(const Offset(0, 2.5)),
      Paint()
        ..color = Colors.black.withValues(alpha: 0.16)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4.5),
    );
    canvas.drawRRect(pillRRect, Paint()..color = Colors.white);
    canvas.drawRRect(
      pillRRect,
      Paint()
        ..color = AppColors.primary
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.6,
    );

    // 2. Shop logo circle inside pill (left)
    final logoCenter = Offset(
      margin + leftPad + logoSize / 2,
      margin + boxHeight / 2,
    );
    if (logoImage != null) {
      canvas.drawCircle(
        logoCenter,
        logoSize / 2 + 0.6,
        Paint()..color = const Color(0xFFE2E8F0),
      );
      _paintCircularImage(canvas, logoImage, logoCenter, logoSize / 2);
    } else {
      final paint = Paint()
        ..shader = AppColors.primaryGradient.createShader(
          Rect.fromCircle(center: logoCenter, radius: logoSize / 2),
        );
      canvas.drawCircle(logoCenter, logoSize / 2, paint);
      final initial = name.isNotEmpty ? name[0].toUpperCase() : 'R';
      final initialPainter = TextPainter(
        text: TextSpan(
          text: initial,
          style: const TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w800,
            color: Colors.white,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      initialPainter.paint(
        canvas,
        Offset(
          logoCenter.dx - initialPainter.width / 2,
          logoCenter.dy - initialPainter.height / 2,
        ),
      );
    }

    // 3. Shop Name text
    textPainter.paint(
      canvas,
      Offset(
        margin + leftPad + logoSize + gap,
        margin + (boxHeight - textPainter.height) / 2,
      ),
    );

    // 4. Clean white-ringed pink anchor dot sitting directly on the route start
    final dotCenter = Offset(centerX, dotCenterY);
    canvas.drawCircle(
      dotCenter.translate(0, 1.5),
      dotOuterRadius,
      Paint()
        ..color = Colors.black.withValues(alpha: 0.22)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 3.0),
    );
    canvas.drawCircle(dotCenter, dotOuterRadius, Paint()..color = Colors.white);
    canvas.drawCircle(
      dotCenter,
      dotInnerRadius,
      Paint()..color = AppColors.primary,
    );

    _shopMarkerAnchor = Offset(0.5, (dotCenterY / totalH).clamp(0.0, 1.0));

    final finalW = (totalW * pixelRatio).ceil();
    final finalH = (totalH * pixelRatio).ceil();
    final img = await recorder.endRecording().toImage(finalW, finalH);
    final byteData = await img.toByteData(format: ui.ImageByteFormat.png);
    if (byteData == null) {
      return BitmapDescriptor.defaultMarker;
    }
    return BitmapDescriptor.bytes(
      byteData.buffer.asUint8List(),
      imagePixelRatio: pixelRatio,
      width: totalW,
      height: totalH,
    );
  }

  Future<BitmapDescriptor> _buildUserMarker() async {
    final currentUser = AuthService().currentUser;
    final rawAvatar = currentUser?.avatarUrl;
    final userName = (currentUser?.fullName != null &&
            currentUser!.fullName.trim().isNotEmpty)
        ? currentUser.fullName.trim()
        : (currentUser?.username != null &&
                currentUser!.username.trim().isNotEmpty
            ? currentUser.username.trim()
            : 'Customer');

    _lastUserMarkerKey = '$userName|${rawAvatar?.trim() ?? ''}';

    final userImage = await _loadResolvedImage(rawAvatar);
    return _drawUserMarker(userName: userName, userImage: userImage);
  }

  Future<BitmapDescriptor> _drawUserMarker({
    required String userName,
    ui.Image? userImage,
  }) async {
    const double pixelRatio = 2.5;
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    canvas.scale(pixelRatio, pixelRatio);

    const Color emerald = Color(0xFF10B981);
    const double margin = 6.0;
    const double pillHeight = 26.0;
    const double pillToAvatarGap = 4.0;
    const double avatarRadius = 21.0;
    const double avatarRing = 3.0;
    const double avatarHalo = 5.0;
    const double avatarToDotGap = 4.0;
    const double dotOuterRadius = 7.5;
    const double dotInnerRadius = 5.0;
    const double maxTextWidth = 115.0;

    final displayName = userName.isNotEmpty ? userName : 'Customer';
    final textPainter = TextPainter(
      text: TextSpan(
        children: [
          const TextSpan(
            text: '📍 ',
            style: TextStyle(fontSize: 11.5),
          ),
          TextSpan(
            text: displayName,
            style: AppFonts.poppins(
              fontSize: 12.0,
              fontWeight: FontWeight.w700,
              color: const Color(0xFF0F172A),
            ),
          ),
        ],
      ),
      textDirection: TextDirection.ltr,
      maxLines: 1,
      ellipsis: '...',
    )..layout(maxWidth: maxTextWidth);

    final double pillWidth = textPainter.width + 20.0;
    final double avatarOuterDiameter = (avatarRadius + avatarHalo) * 2;
    final double contentW = math.max(pillWidth, avatarOuterDiameter);
    final double totalW = contentW + margin * 2;
    final double centerX = totalW / 2;

    final double pillTop = margin;
    final double avatarCenterY =
        pillTop + pillHeight + pillToAvatarGap + avatarRadius + avatarRing;
    final double dotCenterY =
        avatarCenterY + avatarRadius + avatarRing + avatarToDotGap + dotOuterRadius;
    final double totalH = dotCenterY + dotOuterRadius + margin;

    // 1. Top Pill: [ 📍 Name ] with crisp emerald border
    final pillRRect = RRect.fromRectAndRadius(
      Rect.fromCenter(
        center: Offset(centerX, pillTop + pillHeight / 2),
        width: pillWidth,
        height: pillHeight,
      ),
      const Radius.circular(pillHeight / 2),
    );
    canvas.drawRRect(
      pillRRect.shift(const Offset(0, 2.0)),
      Paint()
        ..color = Colors.black.withValues(alpha: 0.15)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4.0),
    );
    canvas.drawRRect(pillRRect, Paint()..color = Colors.white);
    canvas.drawRRect(
      pillRRect,
      Paint()
        ..color = emerald
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.4,
    );
    textPainter.paint(
      canvas,
      Offset(
        centerX - textPainter.width / 2,
        pillTop + (pillHeight - textPainter.height) / 2,
      ),
    );

    // 2. Customer Avatar Circle (soft emerald halo + crisp white ring)
    final avatarCenter = Offset(centerX, avatarCenterY);
    canvas.drawCircle(
      avatarCenter,
      avatarRadius + avatarHalo,
      Paint()
        ..color = emerald.withValues(alpha: 0.18)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 2.5),
    );
    canvas.drawCircle(
      avatarCenter.translate(0, 2.0),
      avatarRadius + avatarRing,
      Paint()
        ..color = Colors.black.withValues(alpha: 0.18)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4.0),
    );
    canvas.drawCircle(
      avatarCenter,
      avatarRadius + avatarRing,
      Paint()..color = Colors.white,
    );
    canvas.drawCircle(
      avatarCenter,
      avatarRadius + avatarRing,
      Paint()
        ..color = emerald.withValues(alpha: 0.55)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2,
    );

    if (userImage != null) {
      _paintCircularImage(canvas, userImage, avatarCenter, avatarRadius);
    } else {
      final avatarPaint = Paint()
        ..shader = const LinearGradient(
          colors: [Color(0xFF10B981), Color(0xFF059669)],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ).createShader(
          Rect.fromCircle(center: avatarCenter, radius: avatarRadius),
        );
      canvas.drawCircle(avatarCenter, avatarRadius, avatarPaint);

      final initial = displayName.isNotEmpty ? displayName[0].toUpperCase() : 'U';
      final initialPainter = TextPainter(
        text: TextSpan(
          text: initial,
          style: const TextStyle(
            fontSize: 17,
            fontWeight: FontWeight.w800,
            color: Colors.white,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      initialPainter.paint(
        canvas,
        Offset(
          avatarCenter.dx - initialPainter.width / 2,
          avatarCenter.dy - initialPainter.height / 2,
        ),
      );
    }

    // 3. Emerald anchor dot sitting directly on the route end
    final dotCenter = Offset(centerX, dotCenterY);
    canvas.drawCircle(
      dotCenter.translate(0, 1.5),
      dotOuterRadius,
      Paint()
        ..color = Colors.black.withValues(alpha: 0.22)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 3.0),
    );
    canvas.drawCircle(dotCenter, dotOuterRadius, Paint()..color = Colors.white);
    canvas.drawCircle(dotCenter, dotInnerRadius, Paint()..color = emerald);

    _userMarkerAnchor = Offset(0.5, (dotCenterY / totalH).clamp(0.0, 1.0));

    final finalW = (totalW * pixelRatio).ceil();
    final finalH = (totalH * pixelRatio).ceil();
    final img = await recorder.endRecording().toImage(finalW, finalH);
    final byteData = await img.toByteData(format: ui.ImageByteFormat.png);
    if (byteData == null) {
      return BitmapDescriptor.defaultMarker;
    }
    return BitmapDescriptor.bytes(
      byteData.buffer.asUint8List(),
      imagePixelRatio: pixelRatio,
      width: totalW,
      height: totalH,
    );
  }

  Future<void> _rebuildShopMarker() async {
    if (_isRebuildingShopMarker) return;
    _isRebuildingShopMarker = true;
    try {
      final icon = await _buildShopMarker();
      if (mounted) {
        setState(() {
          _shopIcon = icon;
        });
        _updateMarkers();
      }
    } finally {
      _isRebuildingShopMarker = false;
    }
  }

  Future<void> _rebuildUserMarker() async {
    if (_isRebuildingUserMarker) return;
    _isRebuildingUserMarker = true;
    try {
      final icon = await _buildUserMarker();
      if (mounted) {
        setState(() {
          _homeIcon = icon;
        });
        _updateMarkers();
      }
    } finally {
      _isRebuildingUserMarker = false;
    }
  }

  Future<void> _buildCustomMarkers() async {
    final bikeFuture = _createBikeMarker();
    final shopFuture = _buildShopMarker();
    final userFuture = _buildUserMarker();

    final results = await Future.wait([bikeFuture, shopFuture, userFuture]);
    if (mounted) {
      setState(() {
        _bikeIcon = results[0];
        _shopIcon = results[1];
        _homeIcon = results[2];
      });
      _updateMarkers();
    }
  }

  Future<BitmapDescriptor> _drawMarkerBitmap({
    required IconData icon,
    required Color bgColor,
    required Color iconColor,
    double size = 75,
    bool isBike = false,
  }) async {
    final pictureRecorder = ui.PictureRecorder();
    final canvas = Canvas(pictureRecorder);
    final double r = size / 2;

    canvas.drawCircle(
      Offset(r, r + 4),
      r * 0.85,
      Paint()..color = Colors.black.withValues(alpha: 0.18),
    );
    canvas.drawCircle(Offset(r, r), r, Paint()..color = Colors.white);

    // Signature MyTogether primary gradient fill for all map markers
    final paint = Paint()
      ..shader = AppColors.primaryGradient.createShader(
        Rect.fromLTWH(0, 0, size, size),
      );
    canvas.drawCircle(Offset(r, r), r - 4, paint);

    final tp = TextPainter(textDirection: TextDirection.ltr)
      ..text = TextSpan(
        text: String.fromCharCode(icon.codePoint),
        style: TextStyle(
          fontSize: size * 0.44,
          fontFamily: icon.fontFamily,
          package: icon.fontPackage,
          color: iconColor,
        ),
      );
    tp.layout();
    tp.paint(canvas, Offset((size - tp.width) / 2, (size - tp.height) / 2 - 2));

    final img = await pictureRecorder.endRecording().toImage(
      size.toInt(),
      size.toInt(),
    );
    final data = await img.toByteData(format: ui.ImageByteFormat.png);
    if (data == null) return BitmapDescriptor.defaultMarker;
    return BitmapDescriptor.bytes(
      data.buffer.asUint8List(),
      imagePixelRatio: 2.0,
      width: size / 2.0,
      height: size / 2.0,
    );
  }

  LatLng? _resolveShopLatLng() {
    final state = ActiveOrderState.instance;
    if (state.restaurantLatLng != null && state.restaurantLatLng!.latitude != 0) {
      return state.restaurantLatLng;
    }
    final order = state.getOrder(widget.orderId ?? state.orderId);
    if (order?.restaurantLatLng != null && order!.restaurantLatLng!.latitude != 0) {
      return order.restaurantLatLng;
    }
    return const LatLng(13.7600, 100.5050);
  }

  LatLng? _resolveUserLatLng() {
    final state = ActiveOrderState.instance;
    if (state.userLocation != null && state.userLocation!.latitude != 0) {
      return state.userLocation;
    }
    final order = state.getOrder(widget.orderId ?? state.orderId);
    if (order?.userLocation != null && order!.userLocation!.latitude != 0) {
      return order.userLocation;
    }
    return const LatLng(13.7563, 100.5018);
  }

  Future<void> _fetchRouteIfNeeded() async {
    if (_isFetchingRoute) return;
    final state = ActiveOrderState.instance;

    final shopId = int.tryParse(state.shopId ?? '');
    if ((state.restaurantLatLng == null || state.restaurantLatLng!.latitude == 0) && shopId != null) {
      try {
        final cached = await ShopStorage.getShop(shopId);
        if (cached != null) {
          final lat = (cached['latitude'] ?? cached['lat']) as num?;
          final lon = (cached['longitude'] ?? cached['lon'] ?? cached['lng']) as num?;
          if (lat != null && lon != null && lat != 0 && lon != 0) {
            state.restaurantLatLng = LatLng(lat.toDouble(), lon.toDouble());
          }
        }
      } catch (_) {}
    }

    final shopPos = state.restaurantLatLng ?? _resolveShopLatLng();
    final userPos = state.userLocation ?? _resolveUserLatLng();

    if (shopPos == null || userPos == null) return;

    if (state.routePoints.isNotEmpty) {
      if (state.routeDurationMins == null || state.routeDurationMins! <= 0) {
        final distanceM = Geolocator.distanceBetween(
          shopPos.latitude,
          shopPos.longitude,
          userPos.latitude,
          userPos.longitude,
        );
        final km = distanceM / 1000.0;
        final mins = (km * 2.5 + 2).ceil().clamp(3, 30);
        state.routeDurationMins = mins;
        state.routeDistanceKm = km;
      }
      _updateMarkers();
      if (_currentStatus >= 3) {
        _syncRealRiderLocation();
      }
      return;
    }

    _isFetchingRoute = true;
    try {
      // Zero-cost OpenStreetMap OSRM full road geometry ($0.00 billing)
      final url =
          'https://router.project-osrm.org/route/v1/driving/${shopPos.longitude},${shopPos.latitude};${userPos.longitude},${userPos.latitude}?geometries=geojson&overview=full';
      final response = await ApiClient().dio.get(url).timeout(const Duration(seconds: 5));
      if (response.statusCode == 200 &&
          response.data != null &&
          response.data['routes'] != null &&
          (response.data['routes'] as List).isNotEmpty) {
        final route = response.data['routes'][0];
        final List coords = route['geometry']['coordinates'];
        final double distanceM = (route['distance'] as num).toDouble();
        final double durationS = (route['duration'] as num).toDouble();

        final List<LatLng> points = coords
            .map<LatLng>((c) => LatLng((c[1] as num).toDouble(), (c[0] as num).toDouble()))
            .toList();

        final polyPoints = [shopPos, ...points, userPos];
        final km = distanceM / 1000.0;
        final mins = (durationS / 60.0).ceil().clamp(2, 35);

        state.updateRouteData(
          points: polyPoints,
          distanceKm: km,
          durationMins: mins,
          fee: state.deliveryFee ?? 0,
        );
        state.routeDurationMins = mins;
        state.routeDistanceKm = km;

        if (mounted) {
          _updateMarkers();
          _fitBounds();
          if (_currentStatus >= 3) {
            _syncRealRiderLocation();
          }
        }
      } else {
        _setFallbackRoute(shopPos, userPos);
      }
    } catch (e) {
      debugPrint('OrderStatusPage: OSRM route fetch error, using fallback: $e');
      _setFallbackRoute(shopPos, userPos);
    } finally {
      _isFetchingRoute = false;
    }
  }

  void _setFallbackRoute(LatLng shopPos, LatLng userPos) {
    final state = ActiveOrderState.instance;
    final fallbackPoints = [shopPos, userPos];
    final distanceM = Geolocator.distanceBetween(
      shopPos.latitude,
      shopPos.longitude,
      userPos.latitude,
      userPos.longitude,
    );
    final km = distanceM / 1000.0;
    final mins = (km * 2.5 + 2).ceil().clamp(3, 30);

    state.updateRouteData(
      points: fallbackPoints,
      distanceKm: km,
      durationMins: mins,
      fee: state.deliveryFee ?? 0,
    );
    state.routeDurationMins = mins;
    state.routeDistanceKm = km;

    if (mounted) {
      _updateMarkers();
      _fitBounds();
      if (_currentStatus >= 3) {
        _syncRealRiderLocation();
      }
    }
  }

  bool _isValidThailandGps(LatLng? pos) {
    if (pos == null) return false;
    return pos.latitude >= 5.5 &&
        pos.latitude <= 20.5 &&
        pos.longitude >= 97.0 &&
        pos.longitude <= 106.5;
  }

  double _computeBearing(LatLng from, LatLng to) {
    final dLon = (to.longitude - from.longitude) * (math.pi / 180.0);
    final lat1 = from.latitude * (math.pi / 180.0);
    final lat2 = to.latitude * (math.pi / 180.0);
    final y = math.sin(dLon) * math.cos(lat2);
    final x = math.cos(lat1) * math.sin(lat2) -
        math.sin(lat1) * math.cos(lat2) * math.cos(dLon);
    final radians = math.atan2(y, x);
    return ((radians * 180.0 / math.pi) + 360.0) % 360.0;
  }

  double _lerpBearing(double start, double end, double t) {
    final diff = ((end - start + 540.0) % 360.0) - 180.0;
    return (start + diff * t + 360.0) % 360.0;
  }

  /// Zero-cost OSRM road re-routing ($0.00) when real Lalamove GPS shows the rider
  /// took a different street/shortcut (>180m off the initial Shop->Customer route).
  /// Throttled to at most once every 25 seconds.
  Future<void> _fetchLiveRiderToCustomerRoute(
    LatLng riderPos,
    LatLng userPos,
  ) async {
    if (_isFetchingLiveRiderRoute) return;
    final now = DateTime.now();
    if (_lastOffRouteFetchAt != null &&
        now.difference(_lastOffRouteFetchAt!) < const Duration(seconds: 25)) {
      return;
    }
    _isFetchingLiveRiderRoute = true;
    _lastOffRouteFetchAt = now;
    try {
      final url =
          'https://router.project-osrm.org/route/v1/driving/${riderPos.longitude},${riderPos.latitude};${userPos.longitude},${userPos.latitude}?geometries=geojson&overview=full';
      final response =
          await ApiClient().dio.get(url).timeout(const Duration(seconds: 5));
      if (response.statusCode == 200 &&
          response.data != null &&
          response.data['routes'] != null &&
          (response.data['routes'] as List).isNotEmpty) {
        final route = response.data['routes'][0];
        final List coords = route['geometry']['coordinates'];
        final double distanceM = (route['distance'] as num).toDouble();
        final double durationS = (route['duration'] as num).toDouble();
        final List<LatLng> pts = coords
            .map<LatLng>(
              (c) => LatLng((c[1] as num).toDouble(), (c[0] as num).toDouble()),
            )
            .toList();
        if (pts.isNotEmpty && mounted) {
          final livePoly = [riderPos, ...pts, userPos];
          final state = ActiveOrderState.instance;
          final km = distanceM / 1000.0;
          final mins = (durationS / 60.0).ceil().clamp(1, 45);
          state.routeDistanceKm = km;
          state.routeDurationMins = mins;
          _liveRiderRouteOverride = livePoly;
          _updateMarkers();
        }
      }
    } catch (e) {
      debugPrint('OrderStatusPage: OSRM live reroute ignored: $e');
    } finally {
      _isFetchingLiveRiderRoute = false;
    }
  }

  /// Projects [pos] onto the closest segment of [route] (zero-cost local math) so
  /// the live polyline splits cleanly into traveled (muted) and remaining (active) road.
  ({
    LatLng snapped,
    int segmentIndex,
    double distanceMeters,
    List<LatLng> completed,
    List<LatLng> remaining,
  })? _projectPointOnRoute(List<LatLng> route, LatLng pos) {
    if (route.length < 2) return null;
    double bestDistSq = double.infinity;
    int bestSeg = 0;
    double bestT = 0.0;
    LatLng bestPt = route.first;

    for (int i = 0; i < route.length - 1; i++) {
      final a = route[i];
      final b = route[i + 1];
      final dx = b.latitude - a.latitude;
      final dy = b.longitude - a.longitude;
      final lenSq = dx * dx + dy * dy;
      double t = 0.0;
      if (lenSq > 1e-12) {
        t = (((pos.latitude - a.latitude) * dx) +
                ((pos.longitude - a.longitude) * dy)) /
            lenSq;
        t = t.clamp(0.0, 1.0);
      }
      final projLat = a.latitude + dx * t;
      final projLng = a.longitude + dy * t;
      final dLat = pos.latitude - projLat;
      final dLng = pos.longitude - projLng;
      final distSq = dLat * dLat + dLng * dLng;
      if (distSq < bestDistSq) {
        bestDistSq = distSq;
        bestSeg = i;
        bestT = t;
        bestPt = LatLng(projLat, projLng);
      }
    }

    final distMeters = Geolocator.distanceBetween(
      pos.latitude,
      pos.longitude,
      bestPt.latitude,
      bestPt.longitude,
    );

    final completed = <LatLng>[
      ...route.sublist(0, bestSeg + 1),
      if (bestT > 0.0) bestPt,
    ];
    final remaining = <LatLng>[
      bestPt,
      ...route.sublist(bestSeg + 1),
    ];

    return (
      snapped: bestPt,
      segmentIndex: bestSeg,
      distanceMeters: distMeters,
      completed: completed,
      remaining: remaining,
    );
  }

  /// Smoothly animates the motorbike along a multi-point road path (following road turns
  /// instead of cutting straight across buildings) at 20 FPS.
  void _animateRiderAlongPath(
    List<LatLng> path, {
    double? finalHeading,
    int durationMs = 2000,
  }) {
    if (path.length < 2) return;
    _riderAnimTimer?.cancel();

    final segDists = <double>[];
    double totalDist = 0.0;
    for (int i = 0; i < path.length - 1; i++) {
      final d = Geolocator.distanceBetween(
        path[i].latitude,
        path[i].longitude,
        path[i + 1].latitude,
        path[i + 1].longitude,
      );
      segDists.add(d);
      totalDist += d;
    }

    if (totalDist < 1.5) {
      _animatedBikeLocation = path.last;
      if (finalHeading != null && finalHeading != 0) _bikeHeading = finalHeading;
      _updateMarkers();
      return;
    }

    const int frameMs = 50;
    final int totalSteps = (durationMs / frameMs).round().clamp(10, 60);
    int step = 0;
    _riderAnimTimer = Timer.periodic(const Duration(milliseconds: frameMs), (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      step++;
      final rawT = (step / totalSteps).clamp(0.0, 1.0);
      final easeT = rawT < 0.5
          ? 2 * rawT * rawT
          : 1 - math.pow(-2 * rawT + 2, 2) / 2;
      final targetDist = easeT * totalDist;

      double accum = 0.0;
      LatLng curPos = path.last;
      double segHeading = _bikeHeading;
      for (int i = 0; i < segDists.length; i++) {
        final segLen = segDists[i];
        if (accum + segLen >= targetDist || i == segDists.length - 1) {
          final frac = segLen > 0 ? ((targetDist - accum) / segLen).clamp(0.0, 1.0) : 0.0;
          curPos = LatLng(
            path[i].latitude + (path[i + 1].latitude - path[i].latitude) * frac,
            path[i].longitude + (path[i + 1].longitude - path[i].longitude) * frac,
          );
          if (segLen > 0.5) {
            segHeading = _computeBearing(path[i], path[i + 1]);
          }
          break;
        }
        accum += segLen;
      }

      _bikeHeading = _lerpBearing(_bikeHeading, segHeading, 0.35);
      _animatedBikeLocation = curPos;
      _updateMarkers();

      if (step >= totalSteps) {
        if (finalHeading != null && finalHeading != 0) {
          _bikeHeading = finalHeading;
        }
        timer.cancel();
      }
    });
  }

  void _animateRiderTo(
    LatLng target,
    double? newHeading, {
    int durationMs = 1000,
    bool linear = false,
  }) {
    _riderAnimTimer?.cancel();
    if (_animatedBikeLocation == null) {
      _animatedBikeLocation = target;
      if (newHeading != null && newHeading != 0) _bikeHeading = newHeading;
      _updateMarkers();
      return;
    }

    final from = _animatedBikeLocation!;
    if ((from.latitude - target.latitude).abs() < 0.000003 &&
        (from.longitude - target.longitude).abs() < 0.000003) {
      if (newHeading != null && newHeading != 0) {
        _bikeHeading = newHeading;
        _updateMarkers();
      }
      return;
    }

    final double startHeading = _bikeHeading;
    final double targetHeading = (newHeading != null && newHeading != 0)
        ? newHeading
        : _computeBearing(from, target);

    const int frameMs = 50;
    final int totalSteps = (durationMs / frameMs).round().clamp(8, 40);
    int step = 0;
    _riderAnimTimer = Timer.periodic(const Duration(milliseconds: frameMs), (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      step++;
      final rawT = (step / totalSteps).clamp(0.0, 1.0);
      final easeT = linear
          ? rawT
          : (rawT < 0.5
              ? 2 * rawT * rawT
              : 1 - math.pow(-2 * rawT + 2, 2) / 2);
      final curLat = from.latitude + (target.latitude - from.latitude) * easeT;
      final curLng = from.longitude + (target.longitude - from.longitude) * easeT;
      final headingT = (rawT * 2.0).clamp(0.0, 1.0);
      _bikeHeading = _lerpBearing(startHeading, targetHeading, headingT);
      _animatedBikeLocation = LatLng(curLat, curLng);
      _updateMarkers();
      if (step >= totalSteps) {
        timer.cancel();
      }
    });
  }

  LatLng _pointAtRouteDistance(
    List<LatLng> points,
    List<double> cumDist,
    double targetDist,
  ) {
    if (targetDist <= 0) return points.first;
    if (targetDist >= cumDist.last) return points.last;
    for (int i = 0; i < cumDist.length - 1; i++) {
      if (targetDist >= cumDist[i] && targetDist <= cumDist[i + 1]) {
        final segLen = cumDist[i + 1] - cumDist[i];
        final frac = segLen > 0 ? (targetDist - cumDist[i]) / segLen : 0.0;
        return LatLng(
          points[i].latitude + (points[i + 1].latitude - points[i].latitude) * frac,
          points[i].longitude + (points[i + 1].longitude - points[i].longitude) * frac,
        );
      }
    }
    return points.last;
  }

  /// Builds a smooth Shop-App-style Pink -> Coral-Orange gradient route with
  /// a soft translucent outer glow halo, cached by route geometry so 50ms bike
  /// glide animation ticks incur zero rebuild overhead.
  Set<Polyline> _buildGradientRoutePolylines(List<LatLng> points) {
    if (points.length < 2) return const {};

    final mid = points[points.length ~/ 2];
    final key =
        '${points.length}|${points.first.latitude.toStringAsFixed(5)},${points.first.longitude.toStringAsFixed(5)}|'
        '${mid.latitude.toStringAsFixed(5)},${mid.longitude.toStringAsFixed(5)}|'
        '${points.last.latitude.toStringAsFixed(5)},${points.last.longitude.toStringAsFixed(5)}';
    if (_cachedGradientRouteKey == key && _cachedGradientPolylines.isNotEmpty) {
      return _cachedGradientPolylines;
    }

    final cumDist = <double>[0.0];
    double total = 0.0;
    for (int i = 1; i < points.length; i++) {
      final dLat = points[i].latitude - points[i - 1].latitude;
      final dLng = points[i].longitude - points[i - 1].longitude;
      total += math.sqrt(dLat * dLat + dLng * dLng);
      cumDist.add(total);
    }

    final result = <Polyline>{};
    if (total <= 1e-9) {
      result.add(
        Polyline(
          polylineId: const PolylineId('route_glow_0'),
          points: points,
          color: AppColors.primary.withValues(alpha: 0.24),
          width: 11,
          zIndex: 1,
          jointType: JointType.round,
          startCap: Cap.roundCap,
          endCap: Cap.roundCap,
        ),
      );
      result.add(
        Polyline(
          polylineId: const PolylineId('route_core_0'),
          points: points,
          color: AppColors.primary,
          width: 5,
          zIndex: 2,
          jointType: JointType.round,
          startCap: Cap.roundCap,
          endCap: Cap.roundCap,
        ),
      );
      _cachedGradientRouteKey = key;
      _cachedGradientPolylines = result;
      return result;
    }

    const int segmentCount = 12;
    for (int k = 0; k < segmentCount; k++) {
      final startD = total * (k / segmentCount);
      final endD = total * ((k + 1) / segmentCount);
      final segPts = <LatLng>[
        _pointAtRouteDistance(points, cumDist, startD),
      ];
      for (int i = 1; i < points.length - 1; i++) {
        if (cumDist[i] > startD && cumDist[i] < endD) {
          segPts.add(points[i]);
        }
      }
      segPts.add(_pointAtRouteDistance(points, cumDist, endD));

      final t = (k + 0.5) / segmentCount;
      final segColor =
          Color.lerp(AppColors.primary, AppColors.secondary, t) ??
              AppColors.primary;

      // Soft outer glow casing
      result.add(
        Polyline(
          polylineId: PolylineId('route_glow_$k'),
          points: segPts,
          color: segColor.withValues(alpha: 0.25),
          width: 11,
          zIndex: 1,
          jointType: JointType.round,
          startCap: Cap.roundCap,
          endCap: Cap.roundCap,
        ),
      );

      // Crisp gradient route core
      result.add(
        Polyline(
          polylineId: PolylineId('route_core_$k'),
          points: segPts,
          color: segColor,
          width: 5,
          zIndex: 2,
          jointType: JointType.round,
          startCap: Cap.roundCap,
          endCap: Cap.roundCap,
        ),
      );
    }

    _cachedGradientRouteKey = key;
    _cachedGradientPolylines = result;
    return result;
  }

  String _localizeDuration(BuildContext context, String raw) {
    final normalized = TimeFormatter.normalizeDisplay(raw);
    final minsUnit = context.tr('order_status.mins_unit');
    return normalized.replaceAllMapped(
      RegExp(r'\b(mins?|minutes?)\b', caseSensitive: false),
      (_) => minsUnit,
    );
  }

  void _updateMarkers() {
    final state = ActiveOrderState.instance;
    final sets = <Marker>{};

    // Reactively rebuild shop/user markers if real logo or avatar arrived after initState
    final currentOrder = state.getOrder(widget.orderId ?? state.orderId);
    final latestShopLogo = (state.logoPath ??
            state.shopLogo ??
            state.shopImageUrl ??
            currentOrder?.logoPath ??
            currentOrder?.shopLogo ??
            currentOrder?.shopImageUrl ??
            '')
        .trim();
    final latestShopName =
        state.displayShopName.isNotEmpty ? state.displayShopName : 'Restaurant';
    final expectedShopKey = '$latestShopName|$latestShopLogo';
    if (_lastShopMarkerKey != null &&
        _lastShopMarkerKey != expectedShopKey &&
        !_isRebuildingShopMarker) {
      _rebuildShopMarker();
    }

    final currentUser = AuthService().currentUser;
    final latestUserAvatar = (currentUser?.avatarUrl ?? '').trim();
    final latestUserName = (currentUser?.fullName != null &&
            currentUser!.fullName.trim().isNotEmpty)
        ? currentUser.fullName.trim()
        : (currentUser?.username != null &&
                currentUser!.username.trim().isNotEmpty
            ? currentUser.username.trim()
            : 'Customer');
    final expectedUserKey = '$latestUserName|$latestUserAvatar';
    if (_lastUserMarkerKey != null &&
        _lastUserMarkerKey != expectedUserKey &&
        !_isRebuildingUserMarker) {
      _rebuildUserMarker();
    }

    // 1. Restaurant Marker (Shop App style: pill with logo + pink anchor dot)
    final shopPos = state.restaurantLatLng ?? _resolveShopLatLng();
    if (shopPos != null && shopPos.latitude != 0) {
      sets.add(
        Marker(
          markerId: const MarkerId('restaurant'),
          position: shopPos,
          icon: _shopIcon ?? BitmapDescriptor.defaultMarker,
          anchor: _shopMarkerAnchor,
          zIndexInt: 5,
          infoWindow: InfoWindow(
            title: state.displayShopName.isNotEmpty ? state.displayShopName : 'Restaurant',
          ),
        ),
      );
    }

    // 2. User Destination Marker (Shop App style: emerald name pill + circular avatar + emerald anchor dot)
    final userPos = state.userLocation ?? _resolveUserLatLng();
    if (userPos != null && userPos.latitude != 0) {
      sets.add(
        Marker(
          markerId: const MarkerId('user'),
          position: userPos,
          icon: _homeIcon ?? BitmapDescriptor.defaultMarker,
          anchor: _userMarkerAnchor,
          zIndexInt: 5,
          infoWindow: InfoWindow(
            title: context.tr('order_status.your_delivery_location'),
            snippet: state.deliveryAddress,
          ),
        ),
      );
    }

    // 3. Top-Down Motorbike Driver Marker (Only when status >= 3 and valid GPS/route exists)
    final LatLng? validRealGps =
        _isValidThailandGps(state.riderLocation) ? state.riderLocation : null;
    final LatLng? riderPos = _animatedBikeLocation ?? validRealGps;

    if (_useNativeLiveMap &&
        _isLalamoveOrder &&
        riderPos != null &&
        riderPos.latitude != 0 &&
        _currentStatus >= 3) {
      sets.add(
        Marker(
          markerId: const MarkerId('rider_bike'),
          position: riderPos,
          icon: _bikeIcon ?? BitmapDescriptor.defaultMarker,
          anchor: const Offset(0.5, 0.5),
          rotation: _bikeHeading != 0 ? _bikeHeading : (state.riderHeading ?? 0),
          flat: true,
          zIndexInt: 15,
          infoWindow: InfoWindow(
            title: state.riderName ?? '${state.displayDeliveryProvider} Delivery Rider',
            snippet: state.riderVehicleNumber ?? 'Motorcycle',
          ),
        ),
      );
    }

    // 4. Polylines — Continuous Shop-App-style Pink -> Coral-Orange gradient route with soft outer glow
    Set<Polyline> polySet = const {};
    final activeRoute = (_liveRiderRouteOverride != null &&
            _liveRiderRouteOverride!.length >= 2)
        ? _liveRiderRouteOverride!
        : state.routePoints;

    if (activeRoute.length >= 2) {
      if (_useNativeLiveMap &&
          _isLalamoveOrder &&
          _currentStatus == 3 &&
          riderPos != null &&
          riderPos.latitude != 0) {
        final proj = _projectPointOnRoute(activeRoute, riderPos);
        if (proj != null && proj.distanceMeters <= 250) {
          polySet = _buildGradientRoutePolylines(activeRoute);
        } else {
          // Rider deviated off initial polyline: connect live rider to customer until OSRM reroute returns
          final offRoutePts = (userPos != null && userPos.latitude != 0)
              ? [riderPos, userPos]
              : activeRoute;
          polySet = _buildGradientRoutePolylines(offRoutePts);
        }
      } else {
        polySet = _buildGradientRoutePolylines(activeRoute);
      }
    }

    if (mounted) {
      setState(() {
        _markers = sets;
        _polylines = polySet;
      });
    }
  }

  void _syncRealRiderLocation() {
    final state = ActiveOrderState.instance;
    // Only verified / Lalamove live driver tracking
    if (!_useNativeLiveMap || state.isOwnFleetDelivery || !_isLalamoveOrder) {
      _sandboxRouteGlideTimer?.cancel();
      _sandboxRouteGlideTimer = null;
      return;
    }
    final order = state.getOrder(widget.orderId ?? state.orderId);
    final bool hasRealThailandGps = _isValidThailandGps(state.riderLocation);
    final bool isSandboxUrl =
        (state.deliveryTrackingUrl ?? '').toLowerCase().contains('sandbox') ||
        (order?.lalamoveOrderId ?? '').startsWith('LLM_');
    final bool isSandboxDemo = isSandboxUrl && !hasRealThailandGps;

    // Sandbox demo glide: ONLY in Sandbox when real Thailand GPS is absent (NEVER in Production!)
    if (isSandboxDemo && _currentStatus == 3 && state.routePoints.length >= 2) {
      _startSandboxRouteGlide();
      return;
    } else {
      _sandboxRouteGlideTimer?.cancel();
      _sandboxRouteGlideTimer = null;
    }

    // Production / Real Lalamove GPS: smoothly glide along the free OSRM road route toward the customer
    if (hasRealThailandGps && state.riderLocation != null) {
      final target = state.riderLocation!;
      final activeRoute = (_liveRiderRouteOverride != null &&
              _liveRiderRouteOverride!.length >= 2)
          ? _liveRiderRouteOverride!
          : state.routePoints;
      final userPos = state.userLocation ?? _resolveUserLatLng();

      if (activeRoute.length >= 2 && _currentStatus == 3) {
        final targetProj = _projectPointOnRoute(activeRoute, target);
        // If real Lalamove rider deviated >180m onto an alternate road, re-fetch free OSRM route ($0.00)
        if (targetProj != null &&
            targetProj.distanceMeters > 180 &&
            userPos != null &&
            userPos.latitude != 0) {
          _fetchLiveRiderToCustomerRoute(target, userPos);
        }

        if (_animatedBikeLocation != null &&
            targetProj != null &&
            targetProj.distanceMeters <= 150) {
          final fromProj = _projectPointOnRoute(activeRoute, _animatedBikeLocation!);
          if (fromProj != null &&
              fromProj.distanceMeters <= 150 &&
              targetProj.segmentIndex >= fromProj.segmentIndex) {
            final moveDist = Geolocator.distanceBetween(
              _animatedBikeLocation!.latitude,
              _animatedBikeLocation!.longitude,
              target.latitude,
              target.longitude,
            );
            if (moveDist >= 5 && moveDist <= 2500) {
              // Build road-following path through intermediate OSRM vertices so bike follows turns
              final roadPath = <LatLng>[
                _animatedBikeLocation!,
                for (int i = fromProj.segmentIndex + 1;
                    i <= targetProj.segmentIndex && i < activeRoute.length;
                    i++)
                  activeRoute[i],
                targetProj.snapped,
              ];
              _animateRiderAlongPath(
                roadPath,
                finalHeading: state.riderHeading,
                durationMs: 2200,
              );
              return;
            }
          }
        }
      }

      _animateRiderTo(
        target,
        state.riderHeading,
        durationMs: 1800,
      );
    } else if (state.riderLocation == null) {
      _riderAnimTimer?.cancel();
      _riderAnimTimer = null;
      _animatedBikeLocation = null;
    }
  }

  void _startSandboxRouteGlide() {
    final state = ActiveOrderState.instance;
    if (state.routePoints.length >= 2 && _animatedBikeLocation == null) {
      final startPt = _pointAlongRoute(state.routePoints, _sandboxRouteProgress);
      final lookAhead = _pointAlongRoute(
        state.routePoints,
        (_sandboxRouteProgress + 0.015).clamp(0.0, 1.0),
      );
      _bikeHeading = _computeBearing(startPt, lookAhead);
      _animatedBikeLocation = startPt;
      _updateMarkers();
      // Immediately kick off the first smooth glide segment so the bike is already moving
      _sandboxRouteProgress = (_sandboxRouteProgress + 0.012).clamp(0.0, 0.96);
      final nextPt = _pointAlongRoute(state.routePoints, _sandboxRouteProgress);
      _animateRiderTo(nextPt, null, durationMs: 1000, linear: true);
    }
    if (_sandboxRouteGlideTimer != null && _sandboxRouteGlideTimer!.isActive) {
      return;
    }
    _sandboxRouteGlideTimer = Timer.periodic(
      const Duration(milliseconds: 1000),
      (timer) {
        if (!mounted) {
          timer.cancel();
          return;
        }
        final st = ActiveOrderState.instance;
        final ord = st.getOrder(widget.orderId ?? st.orderId);
        final isSandbox =
            (st.deliveryTrackingUrl ?? '').toLowerCase().contains('sandbox') ||
            (ord?.lalamoveOrderId ?? '').startsWith('LLM_');
        final hasRealGps = _isValidThailandGps(st.riderLocation);
        if (!isSandbox || hasRealGps || _currentStatus != 3 || st.routePoints.length < 2) {
          timer.cancel();
          _sandboxRouteGlideTimer = null;
          return;
        }
        _sandboxRouteProgress += 0.012;
        if (_sandboxRouteProgress > 0.96) {
          _sandboxRouteProgress = 0.06;
          final resetPt = _pointAlongRoute(st.routePoints, _sandboxRouteProgress);
          final nextLook = _pointAlongRoute(st.routePoints, _sandboxRouteProgress + 0.015);
          _animatedBikeLocation = resetPt;
          _bikeHeading = _computeBearing(resetPt, nextLook);
          _updateMarkers();
          return;
        }
        final pt = _pointAlongRoute(st.routePoints, _sandboxRouteProgress);
        _animateRiderTo(pt, null, durationMs: 1000, linear: true);
      },
    );
  }

  /// Distance-weighted interpolation along polyline so the top-down bike moves
  /// at a steady, realistic speed across both short turns and long road segments.
  LatLng _pointAlongRoute(List<LatLng> pts, double progress) {
    if (pts.isEmpty) return const LatLng(13.7563, 100.5018);
    if (pts.length == 1) return pts.first;
    final clamped = progress.clamp(0.0, 1.0);
    double totalDist = 0.0;
    final segDists = <double>[];
    for (int i = 0; i < pts.length - 1; i++) {
      final d = Geolocator.distanceBetween(
        pts[i].latitude,
        pts[i].longitude,
        pts[i + 1].latitude,
        pts[i + 1].longitude,
      );
      segDists.add(d);
      totalDist += d;
    }
    if (totalDist <= 0.01) return pts.first;
    final targetDist = clamped * totalDist;
    double accum = 0.0;
    for (int i = 0; i < segDists.length; i++) {
      final segLen = segDists[i];
      if (accum + segLen >= targetDist || i == segDists.length - 1) {
        final frac = segLen > 0 ? ((targetDist - accum) / segLen).clamp(0.0, 1.0) : 0.0;
        final lat = pts[i].latitude + (pts[i + 1].latitude - pts[i].latitude) * frac;
        final lng = pts[i].longitude + (pts[i + 1].longitude - pts[i].longitude) * frac;
        return LatLng(lat, lng);
      }
      accum += segLen;
    }
    return pts.last;
  }

  // ignore: unused_element
  void _fitBounds() {
    if (_mapController == null) return;
    final state = ActiveOrderState.instance;
    final shopPos = state.restaurantLatLng ?? _resolveShopLatLng();
    final userPos = state.userLocation ?? _resolveUserLatLng();
    final LatLng? riderPos = _animatedBikeLocation ??
        (_isValidThailandGps(state.riderLocation) ? state.riderLocation : null);
    final all = [
      if (shopPos != null && shopPos.latitude != 0) shopPos,
      if (userPos != null && userPos.latitude != 0) userPos,
      if (riderPos != null && riderPos.latitude != 0) riderPos,
      ...state.routePoints,
    ];
    if (all.isEmpty) return;

    double minLat = all.first.latitude;
    double maxLat = all.first.latitude;
    double minLng = all.first.longitude;
    double maxLng = all.first.longitude;

    for (var p in all) {
      if (p.latitude == 0 && p.longitude == 0) {
        continue; // Ignore invalid points
      }
      if (p.latitude < minLat) minLat = p.latitude;
      if (p.latitude > maxLat) maxLat = p.latitude;
      if (p.longitude < minLng) minLng = p.longitude;
      if (p.longitude > maxLng) maxLng = p.longitude;
    }

    if (minLat == maxLat && minLng == maxLng) {
      _mapController!.animateCamera(
        CameraUpdate.newLatLngZoom(LatLng(minLat, minLng), 15.0),
      );
      return;
    }

    _mapController!.animateCamera(
      CameraUpdate.newLatLngBounds(
        LatLngBounds(
          southwest: LatLng(minLat, minLng),
          northeast: LatLng(maxLat, maxLng),
        ),
        80,
      ),
    );
  }

  bool get _isVerifiedShop {
    final state = ActiveOrderState.instance;
    final order = state.getOrder(widget.orderId ?? state.orderId);
    return order?.isVerified == true || state.isVerified;
  }

  bool get _isLalamoveOrder {
    final state = ActiveOrderState.instance;
    final order = state.getOrder(widget.orderId ?? state.orderId);
    final url = (order?.deliveryTrackingUrl ?? state.deliveryTrackingUrl ?? '').toLowerCase();
    final provider = (order?.deliveryProvider ?? state.deliveryProvider ?? '').toUpperCase();
    return order?.isLalamoveDelivery == true ||
        state.isLalamoveDelivery ||
        provider == 'LALAMOVE' ||
        url.contains('lalamove');
  }

  bool get _hasValidLalamoveShareLink {
    final state = ActiveOrderState.instance;
    final order = state.getOrder(widget.orderId ?? state.orderId);
    final raw = (order?.deliveryTrackingUrl ?? state.deliveryTrackingUrl ?? '').trim();
    final lower = raw.toLowerCase();
    return raw.isNotEmpty &&
        (lower.startsWith('https://') || lower.startsWith('http://')) &&
        lower.contains('lalamove');
  }

  /// Prefer Lalamove's real-time hosted Share Link WebView whenever available
  /// (zero GetOrderDetails/GetDriverDetails polling; portable self-updating map).
  /// Falls back to native GoogleMap before a shareLink is issued or if WebView errors.
  bool get _useNativeLiveMap =>
      !_hasValidLalamoveShareLink && (_isVerifiedShop || _isLalamoveOrder);

  bool get _isPaymentVerified {
    final upper = _backendStatus?.toUpperCase();
    return upper == 'PAID' ||
        upper == 'PAYMENT_VERIFIED' ||
        _currentStatus >= 2;
  }

  String _statusTitle(BuildContext context) {
    if (_currentStatus == -1) return context.tr('order_status.cancelled');
    final isPickup = ActiveOrderState.instance.isPickupFulfillment;
    if (isPickup && ActiveOrderState.instance.isReadyForPickup) {
      return context.tr('order_status.ready_for_pickup');
    }
    if (isPickup && _currentStatus == 4) {
      return context.tr('order_status.picked_up');
    }

    if (_isVerifiedShop) {
      if (!_isPaymentVerified) {
        return context.tr('order.status.waiting_payment');
      }
      final isExplicitPaymentVerified =
          _backendStatus?.toUpperCase() == 'PAYMENT_VERIFIED' ||
              _backendStatus?.toUpperCase() == 'PAID';
      if (_currentStatus == 1 || (_currentStatus == 2 && isExplicitPaymentVerified)) {
        return context.tr('order.status.payment_verified');
      }
      switch (_currentStatus) {
        case 2:
          if (_backendStatus?.toUpperCase() == 'COOKING') {
            return context.tr('order_status.cooking_now');
          }
          return context.tr('order_status.preparing');
        case 3:
          return context.tr('order_status.delivering');
        case 4:
          return context.tr('order_status.arrived');
        default:
          return context.tr('order.status.payment_verified');
      }
    }

    switch (_currentStatus) {
      case 1:
        return context.tr('order_status.checking_payment');
      case 2:
        if (_backendStatus?.toUpperCase() == 'COOKING') {
          return context.tr('order_status.cooking_now');
        }
        return context.tr('order_status.preparing');
      case 3:
        return context.tr('order_status.delivering');
      case 4:
        return context.tr('order_status.arrived');
      default:
        return context.tr('order_status.processing');
    }
  }


  @override
  Widget build(BuildContext context) {
    final state = ActiveOrderState.instance;
    final storeName = state.displayShopName.isNotEmpty
        ? state.displayShopName
        : context.tr('common.restaurant');
    final taxAmount = state.resolvedTaxAmount;
    final delivery = state.deliveryFee ?? widget.deliveryFee;
    final showFlexibleDeliveryFee = state.isFlexibleDelivery && _currentStatus >= 3;
    final currentOrderIdStr = widget.orderId ?? state.orderId;
    final cleanOrderId = currentOrderIdStr?.replaceAll('#', '').trim() ?? '';
    final bool alreadyShownDeliveryFee = cleanOrderId.isNotEmpty &&
        (_shownDeliveryFeeOrderIds.contains(cleanOrderId) ||
            (currentOrderIdStr != null && _shownDeliveryFeeOrderIds.contains(currentOrderIdStr)));

    if (showFlexibleDeliveryFee && delivery > 0 && !alreadyShownDeliveryFee) {
      if (cleanOrderId.isNotEmpty) {
        _markDeliveryFeeShown(cleanOrderId);
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _showDeliveryFeeModal(delivery);
      });
    }
    
    double? adjustedTotalAmount = state.totalAmount;
    bool backendTotalAdjusted = false;
    if (showFlexibleDeliveryFee && adjustedTotalAmount != null) {
      final payNowWithoutDelivery = state.resolvedPayNowTotal(fallbackDeliveryFee: 0);
      if ((adjustedTotalAmount - payNowWithoutDelivery).abs() < 0.01) {
        adjustedTotalAmount += delivery;
        backendTotalAdjusted = true;
      }
    }

    final total = (state.usesPayNowTotal && !showFlexibleDeliveryFee)
        ? state.resolvedPayNowTotal(fallbackDeliveryFee: delivery)
        : (adjustedTotalAmount ??
              state.resolvedGrandTotal(fallbackDeliveryFee: delivery));

    // Grab / Foodpanda Signature Live Tracking Layout when Order is ON THE WAY (Stage 3):
    // 1. Live Map Screen (_buildGrabStyleLiveTrackingScreen):
    //    - If order has a tracking URL (hasTrackingUrl)
    //    - OR if Verified Shop with courier delivery (!isOwnDriver)
    // 2. Full-Screen Status Screen without Map (_buildFullScreenDeliveryStatusScreen):
    //    - If Verified Shop with their own driver and no tracking URL (isOwnDriver && !hasTrackingUrl)
    // 3. Fallback to Standard Stepper Layout:
    //    - Only for Unverified Shop orders without any tracking link (previous version UI)
    if (_currentStatus >= 3 && !state.isPickupFulfillment && _currentStatus != -1) {
      final bool hasTrackingUrl = state.deliveryTrackingUrl != null &&
          state.deliveryTrackingUrl!.trim().isNotEmpty;
      final bool isOwnDriver = state.isOwnFleetDelivery;

      if (hasTrackingUrl || (_useNativeLiveMap && !isOwnDriver)) {
        return _buildGrabStyleLiveTrackingScreen(context, state, storeName, total, delivery);
      } else if (_isVerifiedShop && isOwnDriver) {
        return _buildFullScreenDeliveryStatusScreen(context, state, storeName, total, delivery);
      }
    }

    return Scaffold(
      backgroundColor: Colors.white,
      appBar: AppBar(
        backgroundColor: Colors.white,
        elevation: 0,
        scrolledUnderElevation: 0,
        titleSpacing: 0,
        leading: IconButton(
          icon: const Icon(Icons.close, color: Colors.black),
          onPressed: _goHome,
        ),
        title: Row(
          children: [
            Builder(
              builder: (context) {
                final raw = state.logoPath ?? state.shopLogo ?? state.shopImageUrl;
                final resolved = (raw != null && raw.trim().isNotEmpty)
                    ? FileUrlUtil.resolve(raw.trim())
                    : '';
                return ClipOval(
                  child: SizedBox(
                    width: 32,
                    height: 32,
                    child: resolved.isNotEmpty
                        ? CachedNetworkImage(
                            fadeInDuration: Duration.zero,
                            fadeOutDuration: Duration.zero,
                            imageUrl: resolved,
                            fit: BoxFit.cover,
                            placeholder: (context, url) => Container(
                              color: Colors.grey[100],
                              child: const Center(
                                child: CustomLoadingIndicator(size: 16),
                              ),
                            ),
                            errorWidget: (context, url, error) =>
                                _buildStoreFallbackLogo(),
                          )
                        : _buildStoreFallbackLogo(),
                  ),
                );
              },
            ),
            const SizedBox(width: 12),
            Expanded(
              child: VerifiedRestaurantNameRow(
                name: storeName,
                isVerified: state.isVerified,
                style: AppFonts.poppins(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  color: Colors.black,
                ),
                badgeSize: MyTogetherVerifiedBadge.detailSize,
              ),
            ),
          ],
        ),
      ),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Animated Header text
                AnimatedSwitcher(
                  duration: const Duration(milliseconds: 500),
                  child: _currentStatus == -1
                      ? Text(
                          _statusTitle(context),
                          key: ValueKey<String>('${_currentStatus}_$_backendStatus'),
                          style: AppFonts.poppins(
                            fontSize: 20,
                            fontWeight: FontWeight.bold,
                            color: const Color(0xFFEF4444),
                          ),
                        )
                      : GradientText(
                          _statusTitle(context),
                          key: ValueKey<String>('${_currentStatus}_$_backendStatus'),
                          style: AppFonts.poppins(
                            fontSize: 20,
                            fontWeight: FontWeight.bold,
                            color: Colors.white,
                          ),
                        ),
                ),
                const SizedBox(height: 6),
                if (_currentStatus != -1) ...[
                  if (!(state.isPickupFulfillment && state.isReadyForPickup)) ...[
                    if (_isRiderNearby)
                      Container(
                        margin: const EdgeInsets.only(top: 2),
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                        decoration: BoxDecoration(
                          color: const Color(0xFFF8FAFC),
                          borderRadius: BorderRadius.circular(20),
                          border: Border.all(color: const Color(0xFFE2E8F0), width: 1.0),
                        ),
                        child: Text(
                          context.trArgs(
                            'order_status.rider_nearby_banner',
                            {'mins': '$_deliveryRemainingMinutes'},
                          ),
                          style: AppFonts.poppins(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            color: const Color(0xFF1E293B),
                          ),
                        ),
                      )
                    else if (_currentStatus == 3 &&
                        (_isVerifiedShop ||
                            state.deliveryTrackingUrl == null ||
                            state.deliveryTrackingUrl!.trim().isEmpty))
                      GradientText(
                        '${context.tr('order_status.est_waiting_time')}: ~$_deliveryRemainingMinutes ${context.tr('order_status.mins_unit')}',
                        style: AppFonts.poppins(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                        ),
                      )
                    else if (state.hasPrepTimeEstimate)
                      GradientText(
                        '${context.tr('order_status.est_waiting_time')}: ${_localizeDuration(context, state.estimatedTime!)}',
                        style: AppFonts.poppins(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                        ),
                      )
                    else
                      AnimatedDotsText(
                        baseText: state.isPickupFulfillment
                            ? context.tr('order_status.preparing')
                            : (_isVerifiedShop && !_isPaymentVerified)
                                ? context.tr('order.status.waiting_payment')
                                : context.tr('order_tracking.restaurant_reviewing'),
                        style: AppFonts.poppins(
                          fontSize: 14,
                          color: Colors.grey[700],
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                  ],
                  const SizedBox(height: 24),
                  // Progress Bar
                  if (!(state.isPickupFulfillment && state.isReadyForPickup)) ...[
                    _buildProgressBar(),
                    const SizedBox(height: 32),
                  ],
                ],
              ],
            ),
          ),
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (_currentStatus != -1) ...[

              
              if (state.isFlexibleDelivery &&
                  !state.isAwaitingShopConfirmation &&
                  !state.isCodPayment) ...[
                const SizedBox(height: 16),
                FlexibleDeliveryNote(
                  estimatedFee:
                      state.displayDeliveryFee ??
                      state.deliveryFee!.toFormattedPrice(),
                  isActualFee: _currentStatus >= 3,
                ),
                const SizedBox(height: 16),
              ],
              
              if (state.isPickupFulfillment &&
                  state.isReadyForPickup &&
                  state.orderId != null) ...[
                PickupOrderQrCard(
                  orderId: state.orderId!,
                  lastOrderNo: state.lastOrderNo,
                ),
                const SizedBox(height: 24),
              ],


            ],

            // Map Embed (only if status >= 3)
            AnimatedSwitcher(
              duration: const Duration(milliseconds: 600),
              transitionBuilder: (Widget child, Animation<double> animation) {
                return FadeTransition(
                  opacity: animation,
                  child: SizeTransition(sizeFactor: animation, child: child),
                );
              },
              child: (() {
                if (ActiveOrderState.instance.isPickupFulfillment ||
                    _currentStatus < 3 ||
                    _currentStatus == -1) {
                  return const SizedBox.shrink(key: ValueKey('empty_map'));
                }

                final state = ActiveOrderState.instance;
                final bool hasTrackingUrl =
                    state.deliveryTrackingUrl != null &&
                    state.deliveryTrackingUrl!.isNotEmpty;

                if (!hasTrackingUrl && !_useNativeLiveMap) {
                  return const SizedBox.shrink(key: ValueKey('empty_map'));
                }

                return Column(
                  key: const ValueKey('map_section'),
                  children: [
                    Container(
                      height: 260,
                      width: double.infinity,
                      clipBehavior: Clip.antiAlias,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(24),
                        border: Border.all(
                          color: Colors.grey.withValues(alpha: 0.15),
                        ),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.04),
                            blurRadius: 12,
                            offset: const Offset(0, 4),
                          ),
                        ],
                      ),
                      child: Stack(
                        children: [
                          if (_useNativeLiveMap)
                            RepaintBoundary(
                              child: GoogleMap(
                                initialCameraPosition: CameraPosition(
                                  target: state.restaurantLatLng ??
                                      _resolveShopLatLng() ??
                                      state.userLocation ??
                                      _resolveUserLatLng() ??
                                      const LatLng(13.7563, 100.5018),
                                  zoom: 14.5,
                                ),
                                markers: _markers,
                                polylines: _polylines,
                                onMapCreated: (controller) {
                                  _mapController = controller;
                                  Future.delayed(const Duration(milliseconds: 300), () {
                                    if (mounted) {
                                      _fetchRouteIfNeeded();
                                      _fitBounds();
                                    }
                                  });
                                },
                                myLocationEnabled: false,
                                zoomControlsEnabled: false,
                                mapToolbarEnabled: false,
                                compassEnabled: false,
                              ),
                            )
                          else if (_webController != null && !_webViewError)
                            Positioned.fill(
                              child: WebViewWidget(controller: _webController!),
                            )
                          else
                            Positioned.fill(
                              child: Container(
                                color: Colors.grey[50],
                                child: Center(
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        PhosphorIcons.mapPinLine,
                                        size: 40,
                                        color: Colors.grey[400],
                                      ),
                                      const SizedBox(height: 12),
                                      Text(
                                        context.tr('order_status.tracking_unavailable'),
                                        style: AppFonts.poppins(
                                          color: Colors.grey[600],
                                          fontSize: 13,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          if (_useNativeLiveMap)
                            Positioned(
                              right: 12,
                              bottom: 12,
                              child: FloatingActionButton.small(
                                heroTag: 'map_recenter_btn',
                                backgroundColor: Colors.white,
                                elevation: 3,
                                onPressed: _fitBounds,
                                child: const Icon(
                                  Icons.my_location_rounded,
                                  color: Colors.black87,
                                  size: 18,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                    if (hasTrackingUrl) ...[
                      const SizedBox(height: 12),
                      PrimaryGradientButton(
                        height: 48,
                        onPressed: () {
                          if (state.deliveryTrackingUrl != null) {
                            _openTrackingUrl(state.deliveryTrackingUrl!);
                          }
                        },
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            const Icon(
                              PhosphorIcons.arrowSquareOut,
                              size: 18,
                              color: Colors.white,
                            ),
                            const SizedBox(width: 8),
                            Text(
                              context.trArgs(
                                'order_status.track_with_provider',
                                {'provider': state.displayDeliveryProvider},
                              ),
                              style: AppFonts.poppins(
                                fontWeight: FontWeight.w600,
                                color: Colors.white,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                    const SizedBox(height: 20),
                  ],
                );
              })(),
            ),

            if (_currentStatus == -1) ...[
              Container(
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: const Color(0xFFE2E8F0), width: 1.2),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.04),
                      blurRadius: 16,
                      spreadRadius: 0,
                      offset: const Offset(0, 6),
                    ),
                  ],
                ),
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: AppColors.primary.withValues(alpha: 0.1),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                            color: AppColors.primary.withValues(alpha: 0.2),
                          ),
                        ),
                        child: Row(
                          children: [
                            const Icon(
                              Icons.info_outline,
                              color: Color(0xFFEF4444),
                              size: 20,
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                state.cancelReason ??
                                    context.tr('order_status.cancel_reason'),
                                style: AppFonts.poppins(
                                  fontSize: 13,
                                  color: const Color(0xFFB91C1C),
                                ),
                              ),
                            ),
                          ],
                        ),
                      )
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 16),
            ],

            // Mini Food Game Banner (for engaging user while order is preparing/delivering)
            if (_currentStatus != -1 && _currentStatus < 4) ...[
              const FoodGameBanner(),
              const SizedBox(height: 16),
            ],

            // Order Summary Card (myshop profile top menu border style)
            Container(
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(20),
                border: Border.all(color: const Color(0xFFE2E8F0), width: 1.2),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.04),
                    blurRadius: 16,
                    spreadRadius: 0,
                    offset: const Offset(0, 6),
                  ),
                ],
              ),
              child: Column(
                children: [
                  // ALWAYS VISIBLE PAYMENT BOX
                  Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text(
                              context.tr('order_status.payment_method'),
                              style: AppFonts.poppins(
                                fontSize: 13.5,
                                color: const Color(0xFF64748B),
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 4.5,
                              ),
                              decoration: BoxDecoration(
                                gradient: state.isCodPayment
                                    ? const LinearGradient(
                                        colors: [
                                          Color(0xFFFFF1F5),
                                          Color(0xFFFFF4EE),
                                        ],
                                        begin: Alignment.centerLeft,
                                        end: Alignment.centerRight,
                                      )
                                    : null,
                                color: state.isCodPayment
                                    ? null
                                    : const Color(0xFFF8FAFC),
                                borderRadius: BorderRadius.circular(8),
                                border: Border.all(
                                  color: state.isCodPayment
                                      ? AppColors.primary.withValues(alpha: 0.28)
                                      : const Color(0xFFE2E8F0),
                                  width: 1,
                                ),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  state.isCodPayment
                                      ? const GradientIcon(
                                          icon: PhosphorIcons.money,
                                          size: 15,
                                        )
                                      : Icon(
                                          (state.getOrder(state.orderId)?.preferredOmiseMethod == 'TRUEMONEY' ||
                                                  (state.paymentMethod?.toUpperCase().contains('TRUEMONEY') ?? false))
                                              ? PhosphorIcons.wallet
                                              : PhosphorIcons.qrCode,
                                          size: 15,
                                          color: const Color(0xFF1E3A8A),
                                        ),
                                  const SizedBox(width: 5),
                                  state.isCodPayment
                                      ? GradientText(
                                          context.tr('payment.cod_title'),
                                          style: AppFonts.poppins(
                                            fontSize: 12.5,
                                            fontWeight: FontWeight.w700,
                                          ),
                                        )
                                      : Text(
                                          (state.getOrder(state.orderId)?.preferredOmiseMethod == 'TRUEMONEY' ||
                                                  (state.paymentMethod?.toUpperCase().contains('TRUEMONEY') ?? false))
                                              ? context.tr('payment.truemoney_title')
                                              : context.tr('order_status.qr_promptpay'),
                                          style: AppFonts.poppins(
                                            fontSize: 12.5,
                                            fontWeight: FontWeight.w600,
                                            color: const Color(0xFF1E293B),
                                          ),
                                        ),
                                ],
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 14),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text(
                              state.usesPayNowTotal
                                  ? context.tr('cart.total_pay_now')
                                  : context.tr('cart.total'),
                              style: AppFonts.poppins(
                                fontSize: 13.5,
                                color: const Color(0xFF64748B),
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                            Row(
                              children: [
                                Text(
                                  (backendTotalAdjusted ? null : state.displayTotalAmount) ??
                                      total.toFormattedPrice(),
                                  style: AppFonts.poppins(
                                    fontSize: 16,
                                    fontWeight: FontWeight.w700,
                                    color: const Color(0xFF0F172A),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 9,
                                    vertical: 3.5,
                                  ),
                                  decoration: BoxDecoration(
                                    color: _isPaymentVerified
                                        ? const Color(0xFFDCFCE7)
                                        : const Color(0xFFFEF3C7),
                                    borderRadius: BorderRadius.circular(8),
                                    border: Border.all(
                                      color: _isPaymentVerified
                                          ? const Color(0xFFBBF7D0)
                                          : const Color(0xFFFDE68A),
                                      width: 1,
                                    ),
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Container(
                                        width: 6,
                                        height: 6,
                                        decoration: BoxDecoration(
                                          shape: BoxShape.circle,
                                          color: _isPaymentVerified
                                              ? const Color(0xFF16A34A)
                                              : const Color(0xFFD97706),
                                        ),
                                      ),
                                      const SizedBox(width: 5),
                                      Text(
                                        _isVerifiedShop
                                            ? (_isPaymentVerified
                                                ? context.tr(
                                                    'order.status.payment_verified',
                                                  )
                                                : context.tr(
                                                    'order.status.waiting_payment',
                                                  ))
                                            : ((_backendStatus?.toUpperCase() ==
                                                        'PAID' ||
                                                    _currentStatus >= 2)
                                                ? context.tr('order_status.paid')
                                                : context.tr(
                                                    'order_status.waiting_payment',
                                                  )),
                                        style: AppFonts.poppins(
                                          fontSize: 11,
                                          fontWeight: FontWeight.w700,
                                          color: _isPaymentVerified
                                              ? const Color(0xFF15803D)
                                              : const Color(0xFFB45309),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  const Divider(height: 1, color: Color(0xFFE2E8F0)),
                  Theme(
                    data: Theme.of(
                      context,
                    ).copyWith(dividerColor: Colors.transparent),
                    child: ExpansionTile(
                      initiallyExpanded: false,
                      tilePadding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 2,
                      ),
                      childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                      iconColor: const Color(0xFF64748B),
                      collapsedIconColor: const Color(0xFF64748B),
                      title: Row(
                        children: [
                          Container(
                            padding: const EdgeInsets.all(6),
                            decoration: BoxDecoration(
                              color: const Color(0xFFF1F5F9),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: const Icon(
                              PhosphorIcons.receipt,
                              size: 17,
                              color: Color(0xFF334155),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Text(
                            context.tr('order_status.view_summary'),
                            style: AppFonts.poppins(
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                              color: const Color(0xFF1E293B),
                            ),
                          ),
                        ],
                      ),
                      children: [
                        const Divider(height: 16, color: Color(0xFFF1F5F9)),
                        if (state.orderItems.isEmpty)
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 8),
                            child: Text(
                              context.tr('order_status.no_items'),
                              style: AppFonts.poppins(
                                fontSize: 13,
                                color: const Color(0xFF94A3B8),
                              ),
                            ),
                          )
                        else
                          ...state.orderItems.map(
                            (item) => Padding(
                              padding: const EdgeInsets.symmetric(vertical: 6),
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.center,
                                children: [
                                  ClipRRect(
                                    borderRadius: BorderRadius.circular(8),
                                    child: Container(
                                      width: 42,
                                      height: 42,
                                      decoration: BoxDecoration(
                                        color: const Color(0xFFF8FAFC),
                                        borderRadius: BorderRadius.circular(8),
                                        border: Border.all(
                                          color: const Color(0xFFF1F5F9),
                                          width: 1,
                                        ),
                                      ),
                                      child: CachedNetworkImage(
                                        fadeInDuration: Duration.zero,
                                        fadeOutDuration: Duration.zero,
                                        imageUrl: item.imagePath,
                                        fit: BoxFit.cover,
                                        placeholder: (context, url) =>
                                            const Center(
                                              child: CustomLoadingIndicator(size: 14),
                                            ),
                                        errorWidget: (context, url, error) =>
                                            const Center(
                                              child: Icon(
                                                PhosphorIcons.forkKnife,
                                                size: 18,
                                                color: Color(0xFF94A3B8),
                                              ),
                                            ),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 12),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text.rich(
                                          TextSpan(
                                            children: [
                                              TextSpan(
                                                text: '${item.quantity}x ',
                                                style: AppFonts.poppins(
                                                  fontSize: 13.5,
                                                  fontWeight: FontWeight.w700,
                                                  color: const Color(0xFF0F172A),
                                                ),
                                              ),
                                              TextSpan(
                                                text: item.title,
                                                style: AppFonts.poppins(
                                                  fontSize: 13.5,
                                                  fontWeight: FontWeight.w500,
                                                  color: const Color(0xFF1E293B),
                                                ),
                                              ),
                                            ],
                                          ),
                                          maxLines: 2,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                        if (item.variantName != null &&
                                            item.variantName!.trim().isNotEmpty) ...[
                                          const SizedBox(height: 2),
                                          Text(
                                            item.variantName!,
                                            style: AppFonts.poppins(
                                              fontSize: 12,
                                              color: const Color(0xFF64748B),
                                            ),
                                          ),
                                        ],
                                      ],
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  Text(
                                    (item.price * item.quantity)
                                        .toFormattedPrice(),
                                    style: AppFonts.poppins(
                                      fontSize: 13.5,
                                      fontWeight: FontWeight.w600,
                                      color: const Color(0xFF0F172A),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        const Padding(
                          padding: EdgeInsets.symmetric(vertical: 6),
                          child: Divider(height: 1, color: Color(0xFFF1F5F9)),
                        ),

                        _buildSummaryRow(
                          context.tr('order_status.food_total'),
                          state.displayFoodPrice ??
                              widget.foodTotal.toFormattedPrice(),
                        ),
                        if (state.taxEnable) ...[
                          const SizedBox(height: 4),
                          _buildSummaryRow(
                            context.tr('order_status.tax'),
                            state.displayTaxAmount ??
                                taxAmount.toFormattedPrice(),
                          ),
                        ],
                        if (state.hasAppliedCoupon) ...[
                          const SizedBox(height: 4),
                          OrderCouponDiscountSection(
                            couponName: state.couponName,
                            discountAmount: state.discountAmount,
                            displayDiscountAmount: state.displayDiscountAmount,
                            shopCoupon: state.shopCoupon,
                          ),
                        ],
                        if (state.hasTransactionDiscount) ...[
                          const SizedBox(height: 4),
                          _buildSummaryRow(
                            context.tr('order_status.transaction_discount'),
                            '- ${state.displayTransactionDiscount ?? state.transactionDiscount.toFormattedPrice()}',
                            valueColor: AppColors.primary,
                          ),
                        ],
                        if (!state.isPickupFulfillment &&
                            state.hasDeliveryFeeEstimate &&
                            !state.isAwaitingShopConfirmation &&
                            (!state.isFlexibleDelivery || showFlexibleDeliveryFee)) ...[
                          const SizedBox(height: 4),
                          Builder(
                            builder: (context) {
                              final isFree = (state.displayDeliveryFee?.toUpperCase() == 'FREE') ||
                                  (state.deliveryFee == 0);
                              return _buildSummaryRow(
                                context.tr('order_status.delivery_fee'),
                                isFree ? context.tr('common.free').toUpperCase() : (state.displayDeliveryFee ?? state.deliveryFee!.toFormattedPrice()),
                                valueWidget: isFree
                                    ? Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                                        decoration: BoxDecoration(
                                          color: const Color(0xFFDCFCE7),
                                          borderRadius: BorderRadius.circular(6),
                                          border: Border.all(color: const Color(0xFFBBF7D0), width: 1),
                                        ),
                                        child: Text(
                                          context.tr('common.free').toUpperCase(),
                                          style: AppFonts.poppins(
                                            fontSize: 11,
                                            fontWeight: FontWeight.w800,
                                            color: const Color(0xFF16A34A),
                                          ),
                                        ),
                                      )
                                    : null,
                              );
                            },
                          ),
                        ],
                        const Padding(
                          padding: EdgeInsets.symmetric(vertical: 8),
                          child: Divider(height: 1, thickness: 1.2, color: Color(0xFFE2E8F0)),
                        ),
                        _buildSummaryRow(
                          (state.usesPayNowTotal && !showFlexibleDeliveryFee)
                              ? context.tr('cart.total_pay_now')
                              : context.tr('order_status.total_amount'),
                          (state.usesPayNowTotal && !showFlexibleDeliveryFee)
                              ? total.toFormattedPrice()
                              : ((backendTotalAdjusted ? null : state.displayTotalAmount) ??
                                    total.toFormattedPrice()),
                          isBold: true,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),

            // Reorder/Cancel Actions
            if (_currentStatus == -1)
              PrimaryGradientButton(
                onPressed: () {
                  ActiveOrderState.instance.clearOrder();
                  _goHome();
                },
                child: Text(
                  context.tr('order_status.order_again'),
                  style: AppFonts.poppins(
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                    color: Colors.white,
                  ),
                ),
              ),
            const SizedBox(height: 32),
                  ],
                ),
              ),
            ),
          ],
        ),
      bottomNavigationBar: Container(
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
            if (showFlexibleDeliveryFee && delivery > 0) ...[
              GestureDetector(
                onTap: () => _showDeliveryFeeModal(delivery),
                child: Container(
                  color: Colors.transparent,
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Row(
                        children: [
                          Text(
                            context.tr('order_status.delivery_fee'),
                            style: AppFonts.poppins(
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                              color: Colors.grey[700],
                            ),
                          ),
                          const SizedBox(width: 6),
                          Icon(PhosphorIconsRegular.info, size: 16, color: Colors.grey[400]),
                        ],
                      ),
                      GradientText(
                        delivery.toFormattedPrice(),
                        style: AppFonts.poppins(
                          fontSize: 18,
                          fontWeight: FontWeight.bold,
                          color: Colors.white,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 12),
            ],
            if (ActiveOrderState.instance.isCodPayment) ...[
              Container(
                margin: const EdgeInsets.only(bottom: 14),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(20),
                  gradient: const LinearGradient(
                    colors: [Color(0xFFFFF1F5), Color(0xFFFFF5F0)],
                    begin: Alignment.centerLeft,
                    end: Alignment.centerRight,
                  ),
                  border: Border.all(
                    color: AppColors.primary.withValues(alpha: 0.24),
                    width: 1.2,
                  ),
                ),
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                child: Row(
                  children: [
                    Container(
                      width: 44,
                      height: 44,
                      decoration: BoxDecoration(
                        gradient: AppColors.primaryGradient,
                        borderRadius: BorderRadius.circular(14),
                        boxShadow: [
                          BoxShadow(
                            color: AppColors.primary.withValues(alpha: 0.25),
                            blurRadius: 8,
                            offset: const Offset(0, 3),
                          ),
                        ],
                      ),
                      child: const Center(
                        child: Icon(
                          PhosphorIconsFill.money,
                          color: Colors.white,
                          size: 22,
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Flexible(
                                child: GradientText(
                                  context.tr('payment.cod_title'),
                                  style: AppFonts.poppins(
                                    fontSize: 14,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 6),
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                                decoration: BoxDecoration(
                                  gradient: AppColors.primaryGradient,
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: Text(
                                  context.tr('payment.cod_badge'),
                                  style: AppFonts.poppins(
                                    fontSize: 10,
                                    fontWeight: FontWeight.w700,
                                    color: Colors.white,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 3),
                          Text(
                            context.trArgs(
                              'order_status.cod_prepare_exact',
                              {
                                'amount': (ActiveOrderState.instance.totalAmount ??
                                        (widget.foodTotal + widget.deliveryFee))
                                    .toStringAsFixed(0),
                              },
                            ),
                            style: AppFonts.poppins(
                              color: const Color(0xFF475569),
                              fontSize: 12,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 6),
            ] else if (_currentStatus == 1 && _isVerifiedShop && !_isPaymentVerified) ...[
              Container(
                margin: const EdgeInsets.only(bottom: 14),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(20),
                  boxShadow: [
                    BoxShadow(
                      color: AppColors.primary.withValues(alpha: 0.38),
                      blurRadius: 16,
                      offset: const Offset(0, 6),
                      spreadRadius: 0,
                    ),
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.06),
                      blurRadius: 4,
                      offset: const Offset(0, 2),
                    ),
                  ],
                ),
                child: Material(
                  color: Colors.transparent,
                  borderRadius: BorderRadius.circular(20),
                  child: InkWell(
                    onTap: () {
                      HapticFeedback.lightImpact();
                      _openPaymentBottomSheet();
                    },
                    borderRadius: BorderRadius.circular(20),
                    splashColor: Colors.white.withValues(alpha: 0.2),
                    highlightColor: Colors.white.withValues(alpha: 0.1),
                    child: Ink(
                      decoration: BoxDecoration(
                        gradient: AppColors.primaryGradient,
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(
                          color: Colors.white.withValues(alpha: 0.28),
                          width: 1.2,
                        ),
                      ),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(20),
                        child: Stack(
                          children: [
                            // Ambient glowing background circles for visual depth
                            Positioned(
                              right: -15,
                              top: -20,
                              child: Container(
                                width: 90,
                                height: 90,
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  color: Colors.white.withValues(alpha: 0.08),
                                ),
                              ),
                            ),
                            Positioned(
                              left: 60,
                              bottom: -25,
                              child: Container(
                                width: 65,
                                height: 65,
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  color: Colors.white.withValues(alpha: 0.05),
                                ),
                              ),
                            ),
                            // Content
                            Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 16,
                                vertical: 14,
                              ),
                              child: Row(
                                children: [
                                  // Left Icon Badge with glassmorphic styling
                                  Container(
                                    width: 44,
                                    height: 44,
                                    decoration: BoxDecoration(
                                      color: Colors.white.withValues(alpha: 0.22),
                                      borderRadius: BorderRadius.circular(14),
                                      border: Border.all(
                                        color: Colors.white.withValues(alpha: 0.35),
                                        width: 1.2,
                                      ),
                                    ),
                                    child: const Center(
                                      child: Icon(
                                        PhosphorIconsBold.qrCode,
                                        color: Colors.white,
                                        size: 22,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 12),
                                  // Center Info (Title + Urgent Tag + Methods)
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Row(
                                          children: [
                                            Flexible(
                                              child: Text(
                                                context.tr('order_status.pay_now_title'),
                                                style: AppFonts.poppins(
                                                  color: Colors.white,
                                                  fontSize: 14,
                                                  fontWeight: FontWeight.w700,
                                                  letterSpacing: -0.2,
                                                ),
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                              ),
                                            ),
                                            const SizedBox(width: 6),
                                            Container(
                                              padding: const EdgeInsets.symmetric(
                                                horizontal: 6,
                                                vertical: 2,
                                              ),
                                              decoration: BoxDecoration(
                                                color: Colors.white.withValues(alpha: 0.25),
                                                borderRadius: BorderRadius.circular(6),
                                              ),
                                              child: Text(
                                                context.tr('order_status.pay_now_badge'),
                                                style: AppFonts.poppins(
                                                  color: Colors.white,
                                                  fontSize: 9,
                                                  fontWeight: FontWeight.w800,
                                                  letterSpacing: 0.6,
                                                ),
                                              ),
                                            ),
                                          ],
                                        ),
                                        const SizedBox(height: 3),
                                        Text(
                                          _isVerifiedShop
                                              ? 'PromptPay • TrueMoney • Slip'
                                              : context.tr('order_status.pay_bank_transfer'),
                                          style: AppFonts.poppins(
                                            color: Colors.white.withValues(alpha: 0.92),
                                            fontSize: 11,
                                            fontWeight: FontWeight.w500,
                                          ),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                      ],
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  // Right Price Pill with modern circular arrow button
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                      vertical: 6,
                                    ),
                                    decoration: BoxDecoration(
                                      color: Colors.white.withValues(alpha: 0.18),
                                      borderRadius: BorderRadius.circular(12),
                                      border: Border.all(
                                        color: Colors.white.withValues(alpha: 0.28),
                                        width: 1,
                                      ),
                                    ),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Text(
                                          (state.totalAmount ??
                                                  (widget.foodTotal +
                                                      widget.deliveryFee))
                                              .toFormattedPrice(),
                                          style: AppFonts.poppins(
                                            color: Colors.white,
                                            fontSize: 14,
                                            fontWeight: FontWeight.w800,
                                            letterSpacing: -0.2,
                                          ),
                                        ),
                                        const SizedBox(width: 6),
                                        Container(
                                          width: 18,
                                          height: 18,
                                          decoration: const BoxDecoration(
                                            color: Colors.white,
                                            shape: BoxShape.circle,
                                          ),
                                          child: Center(
                                            child: Icon(
                                              Icons.arrow_forward_ios_rounded,
                                              color: AppColors.primary,
                                              size: 10,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
            Row(
              children: [
                Expanded(
                  child: ChatShakeAnimator(
                    orderId: _currentOrderId,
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
                            _openChat(
                              name: state.shopName ??
                                  state.restaurantName ??
                                  state.storeName ??
                                  'Restaurant',
                              subtitle: context.tr('common.restaurant'),
                              avatarUrl: state.logoPath ?? state.shopLogo,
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
                                orderId: _currentOrderId,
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
                        _makeCall(state.shopPhone);
                      },
                      customBorder: const CircleBorder(),
                      splashColor: AppColors.primary.withValues(alpha: 0.1),
                      highlightColor: AppColors.primary.withValues(alpha: 0.05),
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
          ],
        ),
      ),
    );
  }

  /// Calculates remaining minutes for delivery using live GPS distance, backend ETA, or routing.
  int get _deliveryRemainingMinutes {
    final state = ActiveOrderState.instance;

    // 1. If backend or WebSocket pushed remaining minutes directly
    if (state.riderRemainingMins != null && state.riderRemainingMins! > 0) {
      return state.riderRemainingMins!.clamp(1, 40);
    }

    // 2. Real-time GPS distance calculation between Rider and Customer (if rider GPS position exists)
    final LatLng? riderPos = state.riderLocation ?? _animatedBikeLocation;
    final LatLng? userPos = state.userLocation;
    if (riderPos != null &&
        riderPos.latitude != 0 &&
        riderPos.longitude != 0 &&
        userPos != null &&
        userPos.latitude != 0 &&
        userPos.longitude != 0) {
      final meters = Geolocator.distanceBetween(
        riderPos.latitude,
        riderPos.longitude,
        userPos.latitude,
        userPos.longitude,
      );
      final km = meters / 1000.0;
      // ~2.5 mins per km in city motorcycle delivery
      final mins = (km * 2.5).ceil();
      return mins.clamp(1, 35);
    }

    // 3. Calculated route duration between shop and customer (from OSRM routing)
    if (state.routeDurationMins != null && state.routeDurationMins! > 0) {
      return state.routeDurationMins!.clamp(2, 35);
    }

    // 4. If routeDistanceKm is known from quote or backend
    if (state.routeDistanceKm != null && state.routeDistanceKm! > 0) {
      final mins = (state.routeDistanceKm! * 2.5 + 2).ceil();
      return mins.clamp(3, 30);
    }

    // 5. Calculated distance between Restaurant and Customer (using real locations)
    final shopPos = state.restaurantLatLng;
    if (shopPos != null &&
        shopPos.latitude != 0 &&
        shopPos.longitude != 0 &&
        userPos != null &&
        userPos.latitude != 0 &&
        userPos.longitude != 0) {
      final meters = Geolocator.distanceBetween(
        shopPos.latitude,
        shopPos.longitude,
        userPos.latitude,
        userPos.longitude,
      );
      final km = meters / 1000.0;
      if (km > 0.05 && km < 100) {
        final mins = (km * 2.5 + 2).ceil();
        return mins.clamp(3, 30);
      }
    }

    // 6. Sensible fallback for motorcycle delivery when food is already ON THE WAY.
    // Note: state.estimatedTime is TOTAL prep + wait time (e.g. 44 mins), which has
    // already elapsed. Driving time in city delivery is typically 8–15 mins.
    final match = RegExp(r'(\d+)').firstMatch(state.estimatedTime ?? '');
    if (match != null) {
      final parsed = int.tryParse(match.group(1)!);
      if (parsed != null && parsed > 0) {
        // If parsed value is <= 20, it is already delivery duration
        if (parsed <= 20) return parsed.clamp(3, 20);
        // If it's a large prep/total time (e.g. 40-45 mins), delivery is typically ~25-30% of total
        final deliveryPortion = (parsed * 0.28).round();
        return deliveryPortion.clamp(8, 18);
      }
    }

    return 12; // Standard urban delivery default: ~12 mins
  }

  /// True when order is delivering and rider is within 3 minutes of reaching customer.
  /// (Strictly for verified shops with real Lalamove GPS tracking; unverified shops or own driver deliveries never show this dummy alert)
  bool get _isRiderNearby {
    if (_currentStatus < 3 || _currentStatus >= 4) return false;
    final state = ActiveOrderState.instance;
    // Never show rider nearby alert for unverified shops or own driver deliveries
    if (!_useNativeLiveMap || state.isOwnFleetDelivery || !_isLalamoveOrder) {
      return false;
    }
    if (state.isRiderNear) return true;
    if (state.riderLocation == null) return false;
    return _deliveryRemainingMinutes <= 3;
  }

  bool _isCodBigScreenOpen = false;

  double _resolvePayableTotal() {
    final state = ActiveOrderState.instance;
    final delivery = state.deliveryFee ?? widget.deliveryFee;
    final showFlexibleDeliveryFee = state.isFlexibleDelivery && _currentStatus >= 3;
    double? adjustedTotalAmount = state.totalAmount;
    if (showFlexibleDeliveryFee && adjustedTotalAmount != null) {
      final payNowWithoutDelivery = state.resolvedPayNowTotal(fallbackDeliveryFee: 0);
      if ((adjustedTotalAmount - payNowWithoutDelivery).abs() < 0.01) {
        adjustedTotalAmount += delivery;
      }
    }
    return (state.usesPayNowTotal && !showFlexibleDeliveryFee)
        ? state.resolvedPayNowTotal(fallbackDeliveryFee: delivery)
        : (adjustedTotalAmount ??
              state.resolvedGrandTotal(fallbackDeliveryFee: delivery));
  }

  /// Triggers haptic buzz, local alert notification, and automatic Big-Screen COD modal when rider enters near distance.
  void _checkRiderNearAlert() {
    if (!mounted || !_isRiderNearby) return;
    if (!_isVerifiedShop) return;
    final state = ActiveOrderState.instance;
    if (state.isOwnFleetDelivery || !state.isLalamoveDelivery) return;
    if (state.hasAlertedRiderNear) return;
    state.hasAlertedRiderNear = true;

    // Haptic buzz alert
    HapticFeedback.heavyImpact();

    final orderId = int.tryParse(state.orderId ?? '') ?? 0;
    final mins = _deliveryRemainingMinutes;
    final payableTotal = _resolvePayableTotal();
    final isCod = state.isCodPayment;
    final amountStr = payableTotal.toStringAsFixed(0);

    // Trigger local push notification alert (with exact COD cash amount if COD order)
    NotificationService().showRiderNearbyNotification(
      orderId: orderId,
      title: isCod && payableTotal > 0
          ? context.trArgs('order_status.rider_nearby_noti_title_cod', {'amount': amountStr})
          : context.tr('order_status.rider_nearby_noti_title'),
      body: isCod && payableTotal > 0
          ? context.trArgs('order_status.rider_nearby_noti_body_cod', {'mins': '$mins', 'amount': amountStr})
          : context.trArgs('order_status.rider_nearby_noti_body', {'mins': '$mins'}),
    );

    // Automatically open Big-Screen COD Cash Payment Alert Modal for COD orders
    if (isCod && payableTotal > 0) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _showCodNearbyBigScreenModal(payableTotal);
        }
      });
    }
  }

  void _showCodNearbyBigScreenModal(double totalAmount) {
    if (_isCodBigScreenOpen || !mounted) return;
    _isCodBigScreenOpen = true;
    final state = ActiveOrderState.instance;
    final delivery = state.deliveryFee ?? widget.deliveryFee;
    final foodSubtotal = (totalAmount - delivery).clamp(0.0, double.infinity);
    final mins = _deliveryRemainingMinutes;
    final riderName = (state.riderName ?? '').trim();
    final riderPlate = (state.riderVehicleNumber ?? '').trim();

    showGeneralDialog(
      context: context,
      barrierDismissible: true,
      barrierLabel: 'COD Payment Alert',
      barrierColor: const Color(0xFF0F172A).withValues(alpha: 0.78),
      transitionDuration: const Duration(milliseconds: 260),
      pageBuilder: (dialogContext, anim1, anim2) {
        return SafeArea(
          child: Center(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 24),
              child: Material(
                color: Colors.transparent,
                child: Container(
                  width: double.infinity,
                  padding: const EdgeInsets.fromLTRB(22, 22, 22, 20),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(28),
                    border: Border.all(
                      color: AppColors.primary,
                      width: 2.2,
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: AppColors.primary.withValues(alpha: 0.25),
                        blurRadius: 32,
                        offset: const Offset(0, 12),
                      ),
                    ],
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      // Top Pill: Rider Nearby Status
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                        decoration: BoxDecoration(
                          color: const Color(0xFFFEF2F2),
                          borderRadius: BorderRadius.circular(20),
                          border: Border.all(color: const Color(0xFFFECACA)),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(
                              PhosphorIcons.mopedBold,
                              size: 16,
                              color: Color(0xFFE11D48),
                            ),
                            const SizedBox(width: 6),
                            Text(
                              dialogContext.trArgs(
                                'order_status.rider_nearby_modal_pill',
                                {'mins': '$mins'},
                              ),
                              style: AppFonts.poppins(
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                                color: const Color(0xFFBE123C),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 14),
                      Text(
                        dialogContext.tr('order_status.cod_modal_title'),
                        textAlign: TextAlign.center,
                        style: AppFonts.poppins(
                          fontSize: 16,
                          fontWeight: FontWeight.w800,
                          color: const Color(0xFF0F172A),
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        dialogContext.tr('order_status.cod_modal_subtitle'),
                        textAlign: TextAlign.center,
                        style: AppFonts.poppins(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: const Color(0xFF64748B),
                        ),
                      ),
                      const SizedBox(height: 16),

                      // Giant Big-Screen Cash Amount Box
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.symmetric(vertical: 20, horizontal: 16),
                        decoration: BoxDecoration(
                          gradient: const LinearGradient(
                            colors: [Color(0xFFFFF1F5), Color(0xFFFFF1EB)],
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                          ),
                          borderRadius: BorderRadius.circular(22),
                          border: Border.all(
                            color: AppColors.primary.withValues(alpha: 0.35),
                            width: 1.6,
                          ),
                        ),
                        child: Column(
                          children: [
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
                              decoration: BoxDecoration(
                                gradient: AppColors.primaryGradient,
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Text(
                                dialogContext.tr('order_status.cod_modal_pill'),
                                style: AppFonts.poppins(
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w700,
                                  color: Colors.white,
                                  letterSpacing: 0.4,
                                ),
                              ),
                            ),
                            const SizedBox(height: 8),
                            FittedBox(
                              fit: BoxFit.scaleDown,
                              child: GradientText(
                                '฿${totalAmount.toStringAsFixed(0)}',
                                style: AppFonts.poppins(
                                  fontSize: 54,
                                  fontWeight: FontWeight.w900,
                                  height: 1.1,
                                ),
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              dialogContext.tr('order_status.cod_modal_currency'),
                              style: AppFonts.poppins(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: AppColors.primary,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 14),

                      // Subtotal + Delivery Fee Breakdown
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                        decoration: BoxDecoration(
                          color: const Color(0xFFF8FAFC),
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: const Color(0xFFE2E8F0)),
                        ),
                        child: Column(
                          children: [
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Text(
                                  dialogContext.tr('order_status.food_total'),
                                  style: AppFonts.poppins(
                                    fontSize: 12,
                                    color: const Color(0xFF64748B),
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                                Text(
                                  '฿${foodSubtotal.toStringAsFixed(0)}',
                                  style: AppFonts.poppins(
                                    fontSize: 12.5,
                                    color: const Color(0xFF0F172A),
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 4),
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Text(
                                  dialogContext.tr('order_status.delivery_fee'),
                                  style: AppFonts.poppins(
                                    fontSize: 12,
                                    color: const Color(0xFF64748B),
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                                Text(
                                  '฿${delivery.toStringAsFixed(0)}',
                                  style: AppFonts.poppins(
                                    fontSize: 12.5,
                                    color: const Color(0xFF0F172A),
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ],
                            ),
                            if (riderName.isNotEmpty || riderPlate.isNotEmpty) ...[
                              const Padding(
                                padding: EdgeInsets.symmetric(vertical: 6),
                                child: Divider(height: 1, color: Color(0xFFE2E8F0)),
                              ),
                              Row(
                                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                children: [
                                  Text(
                                    dialogContext.tr('order_status.delivery_rider'),
                                    style: AppFonts.poppins(
                                      fontSize: 11.5,
                                      color: const Color(0xFF64748B),
                                    ),
                                  ),
                                  Flexible(
                                    child: Text(
                                      [
                                        if (riderName.isNotEmpty) riderName,
                                        if (riderPlate.isNotEmpty) '($riderPlate)',
                                      ].join(' '),
                                      overflow: TextOverflow.ellipsis,
                                      style: AppFonts.poppins(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w700,
                                        color: const Color(0xFF0F172A),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ],
                        ),
                      ),
                      const SizedBox(height: 12),
                      Text(
                        dialogContext.trArgs(
                          'order_status.cod_modal_hint',
                          {'amount': totalAmount.toStringAsFixed(0)},
                        ),
                        textAlign: TextAlign.center,
                        style: AppFonts.poppins(
                          fontSize: 11.5,
                          color: const Color(0xFF475569),
                          height: 1.4,
                        ),
                      ),
                      const SizedBox(height: 16),
                      PrimaryGradientButton(
                        height: 48,
                        borderRadius: BorderRadius.circular(16),
                        onPressed: () => Navigator.of(dialogContext).pop(),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            const Icon(
                              Icons.check_circle_rounded,
                              color: Colors.white,
                              size: 20,
                            ),
                            const SizedBox(width: 8),
                            Text(
                              dialogContext.trArgs(
                                'order_status.cod_modal_ready_btn',
                                {'amount': totalAmount.toStringAsFixed(0)},
                              ),
                              style: AppFonts.poppins(
                                fontSize: 14,
                                fontWeight: FontWeight.w700,
                                color: Colors.white,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    ).whenComplete(() {
      _isCodBigScreenOpen = false;
    });
  }

  Widget _buildRiderNearbyAlertCard() {
    final mins = _deliveryRemainingMinutes;
    final state = ActiveOrderState.instance;
    final isCod = state.isCodPayment;
    final payableTotal = _resolvePayableTotal();
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        gradient: isCod
            ? const LinearGradient(
                colors: [Color(0xFFFFF1F5), Color(0xFFFFF5F0)],
                begin: Alignment.centerLeft,
                end: Alignment.centerRight,
              )
            : null,
        color: isCod ? null : Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: isCod
              ? AppColors.primary.withValues(alpha: 0.32)
              : const Color(0xFFE2E8F0),
          width: isCod ? 1.4 : 1.0,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.04),
            blurRadius: 10,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 42,
                height: 42,
                decoration: BoxDecoration(
                  gradient: AppColors.primaryGradient,
                  shape: BoxShape.circle,
                  boxShadow: [
                    BoxShadow(
                      color: const Color(0xFFE11D48).withValues(alpha: 0.22),
                      blurRadius: 8,
                      offset: const Offset(0, 3),
                    ),
                  ],
                ),
                child: const Center(
                  child: Icon(
                    PhosphorIcons.mopedBold,
                    color: Colors.white,
                    size: 22,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            context.tr('order_status.rider_nearby_title'),
                            style: AppFonts.poppins(
                              fontSize: 14,
                              fontWeight: FontWeight.w700,
                              color: const Color(0xFF0F172A),
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                          decoration: BoxDecoration(
                            color: const Color(0xFFF1F5F9),
                            borderRadius: BorderRadius.circular(6),
                            border: Border.all(color: const Color(0xFFE2E8F0), width: 0.8),
                          ),
                          child: Text(
                            '<$mins ${context.tr('order_status.mins_unit')}',
                            style: AppFonts.poppins(
                              fontSize: 10,
                              fontWeight: FontWeight.w700,
                              color: const Color(0xFF334155),
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 3),
                    Text(
                      isCod && payableTotal > 0
                          ? context.trArgs(
                              'order_status.rider_nearby_body_cod',
                              {'amount': payableTotal.toStringAsFixed(0)},
                            )
                          : context.tr('order_status.rider_nearby_body'),
                      style: AppFonts.poppins(
                        fontSize: 12,
                        fontWeight: isCod ? FontWeight.w600 : FontWeight.w400,
                        color: isCod ? const Color(0xFF334155) : const Color(0xFF64748B),
                        height: 1.4,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (isCod && payableTotal > 0) ...[
            const SizedBox(height: 10),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                onPressed: () => _showCodNearbyBigScreenModal(payableTotal),
                icon: const GradientIcon(
                  icon: PhosphorIconsFill.money,
                  size: 16,
                ),
                label: GradientText(
                  context.trArgs(
                    'order_status.cod_view_fullscreen',
                    {'amount': payableTotal.toStringAsFixed(0)},
                  ),
                  style: AppFonts.poppins(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                style: OutlinedButton.styleFrom(
                  backgroundColor: Colors.white,
                  side: BorderSide(
                    color: AppColors.primary.withValues(alpha: 0.45),
                    width: 1.2,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                  padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 12),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildProgressBar() {
    return Stack(
      clipBehavior: Clip.none,
      children: [
        // Background track (Gray line connecting nodes)
        Positioned(
          left: 18,
          right: 18,
          top: 20,
          child: Container(height: 3, color: Colors.grey.shade200),
        ),
        // Animated Segments
        Positioned(
          left: 18,
          right: 18,
          top: 20,
          child: LayoutBuilder(
            builder: (context, constraints) {
              final double availableWidth = (constraints.maxWidth - 36).clamp(
                0.0,
                double.infinity,
              );
              if (availableWidth <= 0) return const SizedBox.shrink();
              final segmentWidth = availableWidth / 3.0;
              return Row(
                children: [
                  _buildSegment(
                    width: segmentWidth,
                    filled: _currentStatus > 1,
                    isProcessing: _currentStatus == 1,
                  ),
                  _buildSegment(
                    width: segmentWidth,
                    filled: _currentStatus > 2,
                    isProcessing: _currentStatus == 2,
                  ),
                  _buildSegment(
                    width: segmentWidth,
                    filled: _currentStatus > 3,
                    isProcessing: _currentStatus == 3,
                  ),
                ],
              );
            },
          ),
        ),
        // The nodes
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            _buildStepNode(1, PhosphorIcons.packageFill),
            _buildStepNode(2, PhosphorIcons.cookingPotFill),
            _buildStepNode(
              3,
              ActiveOrderState.instance.isPickupFulfillment
                  ? PhosphorIcons.packageFill
                  : PhosphorIcons.mopedFill,
            ),
            _buildStepNode(4, PhosphorIcons.house),
          ],
        ),
      ],
    );
  }

  Widget _buildSegment({
    required double width,
    required bool filled,
    bool isProcessing = false,
  }) {
    return SizedBox(
      width: width,
      height: 3,
      child: Stack(
        children: [
          if (filled)
            Container(
              decoration: BoxDecoration(
                gradient: AppColors.primaryGradient,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          if (isProcessing)
            AnimatedBuilder(
              animation: _processingController,
              builder: (context, child) {
                return Stack(
                  children: [
                    // Growing fill line
                    Container(
                      width: width * _processingController.value,
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          colors: [
                            AppColors.primary.withValues(alpha: 0.1),
                            AppColors.primary,
                            AppColors.secondary,
                          ],
                        ),
                      ),
                    ),
                    // Moving dot/glow at the tip
                    Positioned(
                      left: width * _processingController.value - 6,
                      top: -1.5,
                      child: Container(
                        width: 6,
                        height: 6,
                        decoration: BoxDecoration(
                          gradient: AppColors.primaryGradient,
                          shape: BoxShape.circle,
                          boxShadow: [
                            BoxShadow(
                              color: AppColors.primary.withValues(alpha: 0.5),
                              blurRadius: 6,
                              spreadRadius: 2,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                );
              },
            ),
        ],
      ),
    );
  }

  Widget _buildStepNode(int stepIndex, IconData icon) {
    final isCompleted = _currentStatus >= stepIndex;

    return Container(
      width: 40,
      height: 40,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: isCompleted ? AppColors.primaryGradient : null,
        color: isCompleted ? null : Colors.grey.shade200,
        boxShadow: isCompleted
            ? [
                BoxShadow(
                  color: AppColors.primary.withValues(alpha: 0.3),
                  blurRadius: 8,
                  offset: const Offset(0, 2),
                ),
              ]
            : null,
      ),
      child: Center(
        child: Icon(
          icon,
          size: 20,
          color: isCompleted ? Colors.white : Colors.grey.shade500,
        ),
      ),
    );
  }

  // ignore: unused_element
  Widget _buildSmallCircleButton(IconData icon, {VoidCallback? onTap}) {
    final button = Container(
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: AppColors.primary.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(10),
      ),
      child: GradientIcon(icon: icon, size: 18),
    );

    if (onTap == null) return button;
    return GestureDetector(onTap: onTap, child: button);
  }

  Future<void> _callRider(String? phone) async {
    final raw = (phone ?? ActiveOrderState.instance.riderPhone)?.trim();
    if (raw == null || raw.isEmpty || raw == '-') {
      if (mounted) {
        AppDialog.showToast(
          context,
          context.tr('order_status.no_phone_number'),
          gradient: AppColors.primaryGradient,
          icon: Icons.phone_disabled_rounded,
        );
      }
      return;
    }
    final cleanPhone = raw.replaceAll(RegExp(r'[^\d+]'), '');
    if (cleanPhone.isEmpty) return;
    final uri = Uri(scheme: 'tel', path: cleanPhone);
    try {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {
      if (mounted) {
        AppDialog.showToast(
          context,
          context.tr('order_status.could_not_call'),
          gradient: AppColors.primaryGradient,
          icon: Icons.phone_missed_rounded,
        );
      }
    }
  }

  Future<void> _makeCall(String? phone) async {
    final state = ActiveOrderState.instance;
    final shopId = int.tryParse(state.shopId ?? '');
    
    if (shopId != null && shopId > 0) {
      final shopName = state.displayShopName.isNotEmpty ? state.displayShopName : context.tr('common.restaurant');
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
        // Fallback to phone dialer if in-app VoIP call could not connect
        final fallbackNumber = (phone?.trim().isNotEmpty == true ? phone : state.shopPhone)?.trim() ?? '';
        final cleanPhone = fallbackNumber.replaceAll(RegExp(r'[^\d+]'), '');
        if (cleanPhone.isNotEmpty) {
          final uri = Uri(scheme: 'tel', path: cleanPhone);
          try {
            await launchUrl(uri, mode: LaunchMode.externalApplication);
            return;
          } catch (_) {}
        }
        AppDialog.showToast(
          context,
          context.tr('order_status.could_not_call'),
          gradient: AppColors.primaryGradient,
          icon: Icons.phone_missed_rounded,
        );
      }
      return;
    }

    final number = phone?.trim() ?? '';
    final cleanPhone = number.replaceAll(RegExp(r'[^\d+]'), '');
    if (cleanPhone.isEmpty) {
      if (mounted) {
        AppDialog.showToast(
          context,
          context.tr('order_status.no_phone_number'),
          gradient: AppColors.primaryGradient,
          icon: Icons.phone_disabled_rounded,
        );
      }
      return;
    }
    final uri = Uri(scheme: 'tel', path: cleanPhone);
    try {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {
      if (mounted) {
        AppDialog.showToast(
          context,
          context.tr('order_status.could_not_call'),
          gradient: AppColors.primaryGradient,
          icon: Icons.phone_missed_rounded,
        );
      }
    }
  }

  /// Parsed integer id of the active order, or null when unavailable.
  int? get _currentOrderId {
    final orderIdStr = ActiveOrderState.instance.orderId?.replaceAll('#', '');
    final orderId = int.tryParse(orderIdStr ?? '');
    return (orderId != null && orderId > 0) ? orderId : null;
  }

  Future<void> _openChat({
    required String? name,
    required String subtitle,
    String? avatarUrl,
    IconData fallbackIcon = Icons.storefront_rounded,
  }) async {
    final orderId = _currentOrderId;
    if (orderId == null) {
      if (mounted) {
        AppDialog.showToast(
          context,
          context.tr('chat.order_unavailable'),
          gradient: AppColors.primaryGradient,
          icon: Icons.chat_bubble_outline_rounded,
        );
      }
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
          fallbackIcon: fallbackIcon,
        ),
      ),
    );
    if (!mounted) return;
    await ChatUnreadController.instance.refreshOrder(orderId);
  }

  Widget _buildNoImageAvatar() {
    return Container(
      width: 42,
      height: 42,
      decoration: BoxDecoration(
        color: Colors.grey[100],
        shape: BoxShape.circle,
      ),
      child: const Icon(Icons.person, color: Colors.grey),
    );
  }

  Widget _buildSummaryRow(
    String label,
    String value, {
    bool isBold = false,
    Color? valueColor,
    Widget? valueWidget,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2.5),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(
            label,
            style: AppFonts.poppins(
              fontSize: isBold ? 14.5 : 13.5,
              color: isBold ? const Color(0xFF0F172A) : const Color(0xFF64748B),
              fontWeight: isBold ? FontWeight.bold : FontWeight.w500,
            ),
          ),
          if (valueWidget != null)
            valueWidget
          else
            Text(
              value,
              style: isBold
                  ? AppFonts.poppins(
                      fontSize: 16.5,
                      fontWeight: FontWeight.w800,
                      color: valueColor ?? const Color(0xFF0F172A),
                    )
                  : AppFonts.poppins(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w600,
                      color: valueColor ?? const Color(0xFF1E293B),
                    ),
            ),
        ],
      ),
    );
  }

  void _showDeliveryFeeModal(double delivery) {
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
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
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: AppColors.primary.withValues(alpha: 0.1),
                shape: BoxShape.circle,
              ),
              child: const GradientIcon(icon: PhosphorIcons.mopedFill, size: 40),
            ),
            const SizedBox(height: 16),
            Text(
              context.tr('order_status.delivery_fee'),
              style: AppFonts.poppins(
                fontSize: 16,
                fontWeight: FontWeight.w600,
                color: Colors.grey[800],
              ),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 8),
            GradientText(
              delivery.toFormattedPrice(),
              style: AppFonts.poppins(
                fontSize: 32,
                fontWeight: FontWeight.bold,
                color: Colors.white,
              ),
            ),
            const SizedBox(height: 24),
            Container(
              width: double.infinity,
              height: 50,
              decoration: BoxDecoration(
                gradient: AppColors.primaryGradient,
                borderRadius: BorderRadius.circular(25),
              ),
              child: ElevatedButton(
                onPressed: () => Navigator.pop(context),
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.transparent,
                  shadowColor: Colors.transparent,
                  elevation: 0,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(25),
                  ),
                ),
                child: Text(
                  'OK',
                  style: AppFonts.poppins(
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                    color: Colors.white,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  // -------------------------------------------------------------
  // Grab & Foodpanda Signature Professional Live Tracking Screen
  // -------------------------------------------------------------
  Widget _buildGrabStyleLiveTrackingScreen(
    BuildContext context,
    ActiveOrderState state,
    String storeName,
    double total,
    double delivery,
  ) {
    final bool hasTrackingUrl =
        state.deliveryTrackingUrl != null &&
        state.deliveryTrackingUrl!.isNotEmpty;

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop) {
          if (_isFullScreenTracking) {
            setState(() => _isFullScreenTracking = false);
            return;
          }
          _goHome();
        }
      },
      child: Scaffold(
        backgroundColor: Colors.white,
        body: Stack(
          children: [
            // 1. Full Hero Google Map / WebView in the background
            Positioned.fill(
              child: _buildHeroGoogleMap(hasTrackingUrl),
            ),

            // 2. Floating Top Bar
            if (_isFullScreenTracking) ...[
              // Floating Header & Close Button when in Full View
              Positioned(
                top: MediaQuery.of(context).padding.top + 8,
                left: 16,
                right: 16,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(
                          color: const Color(0xFFE2E8F0),
                          width: 0.8,
                        ),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.12),
                            blurRadius: 10,
                            offset: const Offset(0, 3),
                          ),
                        ],
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            width: 8,
                            height: 8,
                            decoration: const BoxDecoration(
                              color: Color(0xFF10B981),
                              shape: BoxShape.circle,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            context.tr('order_status.live_tracking'),
                            style: AppFonts.poppins(
                              fontSize: 13,
                              fontWeight: FontWeight.w700,
                              color: const Color(0xFF0F172A),
                            ),
                          ),
                        ],
                      ),
                    ),
                    Material(
                      color: Colors.transparent,
                      shape: const CircleBorder(),
                      child: InkWell(
                        onTap: () {
                          HapticFeedback.lightImpact();
                          setState(() => _isFullScreenTracking = false);
                        },
                        customBorder: const CircleBorder(),
                        child: Container(
                          width: 40,
                          height: 40,
                          decoration: BoxDecoration(
                            color: Colors.white,
                            shape: BoxShape.circle,
                            border: Border.all(
                              color: const Color(0xFFE2E8F0),
                              width: 0.8,
                            ),
                            boxShadow: [
                              BoxShadow(
                                color: Colors.black.withValues(alpha: 0.15),
                                blurRadius: 10,
                                offset: const Offset(0, 3),
                              ),
                            ],
                          ),
                          child: const Center(
                            child: Icon(
                              Icons.close_rounded,
                              size: 20,
                              color: Color(0xFF0F172A),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ] else ...[
              // Standard Floating Top Bar: Left = MyTogether Icon, Right = Close Circle Button
              Positioned(
                top: MediaQuery.of(context).padding.top + 8,
                left: 16,
                right: 16,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    // Left: MyTogether Icon in a clean floating circle
                    Container(
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(
                        color: Colors.white,
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: const Color(0xFFE2E8F0),
                          width: 0.8,
                        ),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.10),
                            blurRadius: 10,
                            offset: const Offset(0, 3),
                          ),
                        ],
                      ),
                      child: Center(
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(8),
                          child: Image.asset(
                            'assets/images/app_icon_small.png',
                            width: 26,
                            height: 26,
                            fit: BoxFit.contain,
                          ),
                        ),
                      ),
                    ),

                    // Right: Close Circle Button
                    Material(
                      color: Colors.transparent,
                      shape: const CircleBorder(),
                      child: InkWell(
                        onTap: _goHome,
                        customBorder: const CircleBorder(),
                        child: Container(
                          width: 40,
                          height: 40,
                          decoration: BoxDecoration(
                            color: Colors.white,
                            shape: BoxShape.circle,
                            border: Border.all(
                              color: const Color(0xFFE2E8F0),
                              width: 0.8,
                            ),
                            boxShadow: [
                              BoxShadow(
                                color: Colors.black.withValues(alpha: 0.10),
                                blurRadius: 10,
                                offset: const Offset(0, 3),
                              ),
                            ],
                          ),
                          child: const Center(
                            child: Icon(
                              Icons.close_rounded,
                              size: 20,
                              color: Color(0xFF0F172A),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],

            // 3. Grab/Foodpanda Signature Smooth Draggable Bottom Sheet
            if (!_isFullScreenTracking)
              DraggableScrollableSheet(
                controller: _sheetController,
                initialChildSize: 0.36,
                minChildSize: 0.26,
                maxChildSize: 0.72,
                snap: false,
                builder: (context, scrollController) {
                  return Container(
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius:
                          const BorderRadius.vertical(top: Radius.circular(28)),
                      boxShadow: [
                        BoxShadow(
                          color: const Color(0xFF0F172A).withValues(alpha: 0.10),
                          blurRadius: 24,
                          offset: const Offset(0, -6),
                        ),
                        BoxShadow(
                          color: const Color(0xFF0F172A).withValues(alpha: 0.04),
                          blurRadius: 6,
                          offset: const Offset(0, -1),
                        ),
                      ],
                    ),
                    child: ListView(
                      controller: scrollController,
                      physics: const ClampingScrollPhysics(),
                      padding: EdgeInsets.fromLTRB(
                        20,
                        10,
                        20,
                        MediaQuery.of(context).padding.bottom + 24,
                      ),
                      children: [
                        // Drag Handle
                        Center(
                          child: Container(
                            width: 40,
                            height: 4,
                            decoration: BoxDecoration(
                              color: const Color(0xFFCBD5E1),
                              borderRadius: BorderRadius.circular(2),
                            ),
                          ),
                        ),
                        const SizedBox(height: 14),
                        ..._buildDeliveryStatusCards(
                          context,
                          state,
                          storeName,
                          total,
                        ),
                      ],
                    ),
                  );
                },
              ),

            // 4. Floating Recenter Current Location / Full View Button
            // Standard Default Position: Bottom-Right of visible map, floating right above the bottom sheet
            if (!_isFullScreenTracking)
              ListenableBuilder(
                listenable: _sheetController,
                builder: (context, child) {
                  final currentExtent = _sheetController.isAttached
                      ? _sheetController.size
                      : 0.36;
                  if (currentExtent > 0.65) return const SizedBox.shrink();

                  final bottomOffset =
                      (MediaQuery.of(context).size.height * currentExtent) + 14.0;
                  return Positioned(
                    right: 16,
                    bottom: bottomOffset,
                    child: child!,
                  );
                },
                child: Material(
                  color: Colors.transparent,
                  shape: const CircleBorder(),
                  child: InkWell(
                    onTap: () {
                      if (!_useNativeLiveMap && hasTrackingUrl) {
                        HapticFeedback.lightImpact();
                        if (_webController != null && !_webViewError) {
                          setState(() => _isFullScreenTracking = true);
                        } else if (state.deliveryTrackingUrl != null) {
                          _openTrackingUrl(state.deliveryTrackingUrl!);
                        }
                      } else {
                        _fitBounds();
                      }
                    },
                    customBorder: const CircleBorder(),
                    child: Container(
                      width: 44,
                      height: 44,
                      decoration: BoxDecoration(
                        color: Colors.white,
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: const Color(0xFFE2E8F0),
                          width: 0.8,
                        ),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.12),
                            blurRadius: 10,
                            offset: const Offset(0, 3),
                          ),
                        ],
                      ),
                      child: Center(
                        child: Icon(
                          (!_useNativeLiveMap && hasTrackingUrl)
                              ? Icons.fullscreen_rounded
                              : Icons.my_location_rounded,
                          color: const Color(0xFF0F172A),
                          size: (!_useNativeLiveMap && hasTrackingUrl) ? 24 : 20,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  // -------------------------------------------------------------
  // Full-Screen Order & Delivery Status Screen (For Own Driver / No Tracking URL)
  // -------------------------------------------------------------
  Widget _buildFullScreenDeliveryStatusScreen(
    BuildContext context,
    ActiveOrderState state,
    String storeName,
    double total,
    double delivery,
  ) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop) _goHome();
      },
      child: Scaffold(
        backgroundColor: Colors.white,
        body: SafeArea(
          bottom: false,
          child: Column(
            children: [
              // Top Bar matching style: Left = MyTogether Icon, Right = Close Circle Button
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    // Left: MyTogether Icon in a clean circle
                    Container(
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(
                        color: Colors.white,
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: const Color(0xFFE2E8F0),
                          width: 0.8,
                        ),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.08),
                            blurRadius: 8,
                            offset: const Offset(0, 2),
                          ),
                        ],
                      ),
                      child: Center(
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(8),
                          child: Image.asset(
                            'assets/images/app_icon_small.png',
                            width: 26,
                            height: 26,
                            fit: BoxFit.contain,
                          ),
                        ),
                      ),
                    ),

                    // Right: Close Circle Button
                    Material(
                      color: Colors.transparent,
                      shape: const CircleBorder(),
                      child: InkWell(
                        onTap: _goHome,
                        customBorder: const CircleBorder(),
                        child: Container(
                          width: 40,
                          height: 40,
                          decoration: BoxDecoration(
                            color: Colors.white,
                            shape: BoxShape.circle,
                            border: Border.all(
                              color: const Color(0xFFE2E8F0),
                              width: 0.8,
                            ),
                            boxShadow: [
                              BoxShadow(
                                color: Colors.black.withValues(alpha: 0.08),
                                blurRadius: 8,
                                offset: const Offset(0, 2),
                              ),
                            ],
                          ),
                          child: const Center(
                            child: Icon(
                              Icons.close_rounded,
                              size: 20,
                              color: Color(0xFF0F172A),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),

              // Full-screen scrollable order & delivery details
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(20, 10, 20, 32),
                  children: _buildDeliveryStatusCards(
                    context,
                    state,
                    storeName,
                    total,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // -------------------------------------------------------------
  // Shared Delivery & Order Status Cards (Shared between Map Sheet & Full Screen)
  // -------------------------------------------------------------
  List<Widget> _buildDeliveryStatusCards(
    BuildContext context,
    ActiveOrderState state,
    String storeName,
    double total,
  ) {
    final bool hasTrackingUrl = state.deliveryTrackingUrl != null &&
        state.deliveryTrackingUrl!.trim().isNotEmpty;
    return [
      // Status Badge Row
      Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(
                horizontal: 11, vertical: 4.5),
            decoration: BoxDecoration(
              gradient: AppColors.primaryGradient,
              borderRadius: BorderRadius.circular(20),
              boxShadow: [
                BoxShadow(
                  color: AppColors.primary.withValues(alpha: 0.28),
                  blurRadius: 8,
                  offset: const Offset(0, 2),
                ),
              ],
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(
                  PhosphorIconsFill.moped,
                  color: Colors.white,
                  size: 14,
                ),
                const SizedBox(width: 5),
                Text(
                  _currentStatus == 4
                      ? context.tr('order_status.badge_arrived')
                      : context.tr('order_status.badge_on_the_way'),
                  style: AppFonts.poppins(
                    fontSize: 11,
                    fontWeight: FontWeight.w800,
                    color: Colors.white,
                    letterSpacing: 0.5,
                  ),
                ),
              ],
            ),
          ),
          if (state.isCodPayment)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4.5),
              decoration: BoxDecoration(
                gradient: const LinearGradient(
                  colors: [Color(0xFFFFF1F5), Color(0xFFFFF4EE)],
                  begin: Alignment.centerLeft,
                  end: Alignment.centerRight,
                ),
                borderRadius: BorderRadius.circular(20),
                border: Border.all(
                  color: AppColors.primary.withValues(alpha: 0.28),
                  width: 1,
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const GradientIcon(
                    icon: PhosphorIconsFill.money,
                    size: 14,
                  ),
                  const SizedBox(width: 5),
                  GradientText(
                    '${context.tr('payment.cod_badge')} • ฿${total.toStringAsFixed(0)}',
                    style: AppFonts.poppins(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
      const SizedBox(height: 12),

      // Main Status Title & Estimated Time
      Text(
        _currentStatus == 4
            ? context.tr('order_status.arrived')
            : (_isRiderNearby
                ? context.tr('order_status.rider_arriving_soon')
                : context.tr('order_status.on_the_way_heading')),
        style: AppFonts.poppins(
          fontSize: 18.5,
          fontWeight: FontWeight.w800,
          color: const Color(0xFF0F172A),
          letterSpacing: -0.3,
        ),
      ),
      const SizedBox(height: 4),
      if (_currentStatus != 4) ...[
        if (_isRiderNearby)
          Container(
            padding: const EdgeInsets.symmetric(
                horizontal: 10, vertical: 4.5),
            decoration: BoxDecoration(
              color: const Color(0xFFF8FAFC),
              borderRadius: BorderRadius.circular(20),
              border: Border.all(
                color: const Color(0xFFE2E8F0),
                width: 1.0,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 7,
                  height: 7,
                  decoration: const BoxDecoration(
                    gradient: AppColors.primaryGradient,
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    context.trArgs(
                      'order_status.rider_nearby_sub',
                      {'mins': '$_deliveryRemainingMinutes'},
                    ),
                    style: AppFonts.poppins(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: const Color(0xFF334155),
                    ),
                  ),
                ),
              ],
            ),
          )
        else if (_useNativeLiveMap || !hasTrackingUrl)
          Row(
            children: [
              Text(
                '${context.tr('order_status.est_waiting_time')}: ',
                style: AppFonts.poppins(
                  fontSize: 13,
                  fontWeight: FontWeight.w500,
                  color: const Color(0xFF64748B),
                ),
              ),
              ShaderMask(
                shaderCallback: (bounds) =>
                    AppColors.primaryGradient.createShader(bounds),
                child: Text(
                  '~$_deliveryRemainingMinutes ${context.tr('order_status.mins_unit')}',
                  style: AppFonts.poppins(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w800,
                    color: Colors.white,
                  ),
                ),
              ),
            ],
          ),
      ],
      if (_isRiderNearby && _currentStatus != 4) ...[
        const SizedBox(height: 12),
        _buildRiderNearbyAlertCard(),
      ],

      // Professional Rider Card (Shown for Verified / Lalamove delivery orders)
      if (_useNativeLiveMap && !state.isPickupFulfillment) ...[
        const SizedBox(height: 16),
        Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(20),
          boxShadow: [
            BoxShadow(
              color:
                  const Color(0xFF0F172A).withValues(alpha: 0.07),
              blurRadius: 18,
              spreadRadius: 0,
              offset: const Offset(0, 6),
            ),
            BoxShadow(
              color:
                  const Color(0xFF0F172A).withValues(alpha: 0.04),
              blurRadius: 5,
              spreadRadius: 0,
              offset: const Offset(0, 1),
            ),
            BoxShadow(
              color:
                  const Color(0xFF0F172A).withValues(alpha: 0.02),
              blurRadius: 1,
              spreadRadius: 0,
              offset: const Offset(0, 0),
            ),
          ],
        ),
        child: Row(
          children: [
            // Rider Avatar with online green dot
            Stack(
              children: [
                ClipOval(
                  child: Container(
                    width: 48,
                    height: 48,
                    color: const Color(0xFFFFF7ED),
                    child: (state.riderProfileUrl != null &&
                            state.riderProfileUrl!.isNotEmpty)
                        ? CachedNetworkImage(
                            imageUrl: FileUrlUtil.resolve(
                                state.riderProfileUrl!),
                            fit: BoxFit.cover,
                            placeholder: (context, url) =>
                                const Center(
                              child: CustomLoadingIndicator(
                                  size: 14),
                            ),
                            errorWidget: (context, url, error) =>
                                Padding(
                              padding: const EdgeInsets.all(5),
                              child: Image.asset(
                                'assets/images/delivery_bike.png',
                                fit: BoxFit.contain,
                              ),
                            ),
                          )
                        : Padding(
                            padding: const EdgeInsets.all(5),
                            child: Image.asset(
                              'assets/images/delivery_bike.png',
                              fit: BoxFit.contain,
                            ),
                          ),
                  ),
                ),
                Positioned(
                  right: 0,
                  bottom: 0,
                  child: Container(
                    width: 13,
                    height: 13,
                    decoration: BoxDecoration(
                      color: (state.riderPhone != null &&
                              state.riderPhone!.isNotEmpty)
                          ? const Color(0xFF10B981)
                          : const Color(0xFFF59E0B),
                      shape: BoxShape.circle,
                      border: Border.all(
                          color: Colors.white, width: 2),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(width: 12),
            // Rider Details
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          (state.riderName != null &&
                                  state.riderName!.trim().isNotEmpty)
                              ? state.riderName!
                              : context.trArgs(
                                  'order_status.provider_driver',
                                  {'provider': state.displayDeliveryProvider},
                                ),
                          style: AppFonts.poppins(
                            fontSize: 14.5,
                            fontWeight: FontWeight.w700,
                            color: const Color(0xFF0F172A),
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      const SizedBox(width: 4),
                      const Text('🛵',
                          style: TextStyle(fontSize: 13)),
                    ],
                  ),
                  const SizedBox(height: 2),
                  Row(
                    children: [
                      const Icon(
                        PhosphorIcons.motorcycle,
                        size: 13,
                        color: Color(0xFF64748B),
                      ),
                      const SizedBox(width: 4),
                      Flexible(
                        child: Text(
                          (state.riderVehicleNumber != null &&
                                  state.riderVehicleNumber!.trim().isNotEmpty)
                              ? state.riderVehicleNumber!
                              : ((state.riderPhone != null &&
                                      state.riderPhone!.trim().isNotEmpty)
                                  ? context.tr('order_status.motorcycle')
                                  : (state.isOwnFleetDelivery
                                      ? context.tr('order_status.own_fleet_delivery')
                                      : 'Lalamove')),
                          style: AppFonts.poppins(
                            fontSize: 12,
                            fontWeight: FontWeight.w500,
                            color: const Color(0xFF64748B),
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(width: 10),
            // ONLY CALL BUTTON for Rider
            Material(
              color: Colors.transparent,
              shape: const CircleBorder(),
              child: InkWell(
                onTap: () {
                  HapticFeedback.lightImpact();
                  _callRider(state.riderPhone);
                },
                customBorder: const CircleBorder(),
                child: Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    gradient: AppColors.primaryGradient,
                    shape: BoxShape.circle,
                    boxShadow: [
                      BoxShadow(
                        color: AppColors.primary
                            .withValues(alpha: 0.35),
                        blurRadius: 8,
                        offset: const Offset(0, 3),
                      ),
                    ],
                  ),
                  child: const Center(
                    child: Icon(
                      PhosphorIconsFill.phone,
                      color: Colors.white,
                      size: 19,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
      ],
      // Cash on Delivery (COD) Reminder Card when Rider is on the way
      if (state.isCodPayment && _currentStatus != 4) ...[
        const SizedBox(height: 12),
        InkWell(
          onTap: () => _showCodNearbyBigScreenModal(total),
          borderRadius: BorderRadius.circular(18),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            decoration: BoxDecoration(
              gradient: const LinearGradient(
                colors: [Color(0xFFFFF1F5), Color(0xFFFFF5F0)],
                begin: Alignment.centerLeft,
                end: Alignment.centerRight,
              ),
              borderRadius: BorderRadius.circular(18),
              border: Border.all(
                color: AppColors.primary.withValues(alpha: 0.24),
                width: 1.2,
              ),
            ),
            child: Row(
              children: [
                Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    gradient: AppColors.primaryGradient,
                    borderRadius: BorderRadius.circular(12),
                    boxShadow: [
                      BoxShadow(
                        color: AppColors.primary.withValues(alpha: 0.25),
                        blurRadius: 8,
                        offset: const Offset(0, 3),
                      ),
                    ],
                  ),
                  child: const Center(
                    child: Icon(
                      PhosphorIconsFill.money,
                      color: Colors.white,
                      size: 20,
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Flexible(
                            child: GradientText(
                              context.tr('payment.cod_title'),
                              style: AppFonts.poppins(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          const SizedBox(width: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1.5),
                            decoration: BoxDecoration(
                              gradient: AppColors.primaryGradient,
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              context.tr('payment.cod_badge'),
                              style: AppFonts.poppins(
                                fontSize: 10,
                                fontWeight: FontWeight.w700,
                                color: Colors.white,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 2),
                      Text(
                        context.trArgs(
                          'order_status.cod_prepare_exact',
                          {'amount': total.toStringAsFixed(0)},
                        ),
                        style: AppFonts.poppins(
                          color: const Color(0xFF475569),
                          fontSize: 11.5,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: AppColors.primary.withValues(alpha: 0.35),
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const GradientIcon(
                        icon: Icons.fullscreen_rounded,
                        size: 16,
                      ),
                      const SizedBox(width: 2),
                      GradientText(
                        '฿${total.toStringAsFixed(0)}',
                        style: AppFonts.poppins(
                          fontSize: 12,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
      const SizedBox(height: 14),

      // Food Game Card (Like other order status page)
      if (_currentStatus != -1 && _currentStatus < 4) ...[
        const FoodGameBanner(),
        const SizedBox(height: 14),
      ],

      // Route Summary Timeline (Store -> Customer Location)
      Container(
        padding: const EdgeInsets.symmetric(
            horizontal: 14, vertical: 14),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(18),
          boxShadow: [
            BoxShadow(
              color:
                  const Color(0xFF0F172A).withValues(alpha: 0.07),
              blurRadius: 18,
              spreadRadius: 0,
              offset: const Offset(0, 6),
            ),
            BoxShadow(
              color:
                  const Color(0xFF0F172A).withValues(alpha: 0.04),
              blurRadius: 5,
              spreadRadius: 0,
              offset: const Offset(0, 1),
            ),
            BoxShadow(
              color:
                  const Color(0xFF0F172A).withValues(alpha: 0.02),
              blurRadius: 1,
              spreadRadius: 0,
              offset: const Offset(0, 0),
            ),
          ],
        ),
        child: Column(
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Builder(
                  builder: (context) {
                    final rawLogo = state.logoPath ??
                        state.shopLogo ??
                        state.shopImageUrl;
                    final logoUrl = (rawLogo != null &&
                            rawLogo.trim().isNotEmpty)
                        ? FileUrlUtil.resolve(rawLogo.trim())
                        : '';
                    return Container(
                      margin: const EdgeInsets.only(top: 2),
                      width: 24,
                      height: 24,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: Colors.white,
                        border: Border.all(
                          color: const Color(0xFFE2E8F0),
                          width: 1,
                        ),
                      ),
                      child: ClipOval(
                        child: logoUrl.isNotEmpty
                            ? CachedNetworkImage(
                                imageUrl: logoUrl,
                                fit: BoxFit.cover,
                                placeholder: (context, url) =>
                                    Container(
                                  color: const Color(0xFFF1F5F9),
                                  child: const Center(
                                    child: CustomLoadingIndicator(
                                        size: 10),
                                  ),
                                ),
                                errorWidget:
                                    (context, url, error) =>
                                        Center(
                                  child: Icon(
                                    Icons.storefront_rounded,
                                    size: 13,
                                    color: AppColors.primary,
                                  ),
                                ),
                              )
                            : Center(
                                child: Icon(
                                  Icons.storefront_rounded,
                                  size: 13,
                                  color: AppColors.primary,
                                ),
                              ),
                      ),
                    );
                  },
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        storeName,
                        style: AppFonts.poppins(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w700,
                          color: const Color(0xFF0F172A),
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      if (state.restaurantAddress != null &&
                          state.restaurantAddress!.isNotEmpty) ...[
                        const SizedBox(height: 2),
                        Text(
                          state.restaurantAddress!,
                          style: AppFonts.poppins(
                            fontSize: 11.5,
                            color: const Color(0xFF94A3B8),
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
            Padding(
              padding: const EdgeInsets.only(left: 10),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Container(
                  height: 16,
                  width: 2,
                  decoration: BoxDecoration(
                    color: const Color(0xFFE2E8F0),
                    borderRadius: BorderRadius.circular(1),
                  ),
                ),
              ),
            ),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _buildCustomerDestinationIcon(),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        context.tr('order_status.delivery_address'),
                        style: AppFonts.poppins(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w700,
                          color: const Color(0xFF0F172A),
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        state.deliveryAddress ??
                            context.tr('order_status.customer_location'),
                        style: AppFonts.poppins(
                          fontSize: 11.5,
                          color: const Color(0xFF94A3B8),
                        ),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
      const SizedBox(height: 14),

      // Order Summary Compact Card
      Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(18),
          boxShadow: [
            BoxShadow(
              color:
                  const Color(0xFF0F172A).withValues(alpha: 0.07),
              blurRadius: 18,
              spreadRadius: 0,
              offset: const Offset(0, 6),
            ),
            BoxShadow(
              color:
                  const Color(0xFF0F172A).withValues(alpha: 0.04),
              blurRadius: 5,
              spreadRadius: 0,
              offset: const Offset(0, 1),
            ),
            BoxShadow(
              color:
                  const Color(0xFF0F172A).withValues(alpha: 0.02),
              blurRadius: 1,
              spreadRadius: 0,
              offset: const Offset(0, 0),
            ),
          ],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  context.tr('order_status.order_summary'),
                  style: AppFonts.poppins(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                    color: const Color(0xFF0F172A),
                  ),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(
                      horizontal: 8, vertical: 2.5),
                  decoration: BoxDecoration(
                    color: AppColors.primary
                        .withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    context.trArgs(
                      'order_status.items_count_total',
                      {
                        'count': '${state.orderItems.length}',
                        'total': total.toFormattedPrice(),
                      },
                    ),
                    style: AppFonts.poppins(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                      color: AppColors.primary,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            const Divider(height: 1, color: Color(0xFFF1F5F9)),
            const SizedBox(height: 8),
            ...state.orderItems.take(4).map(
              (item) => Padding(
                padding: const EdgeInsets.symmetric(vertical: 3.5),
                child: Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 5, vertical: 1),
                      decoration: BoxDecoration(
                        color: const Color(0xFFF1F5F9),
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: Text(
                        '${item.quantity}x',
                        style: AppFonts.poppins(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w700,
                          color: AppColors.primary,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        item.title,
                        style: AppFonts.poppins(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w500,
                          color: const Color(0xFF334155),
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    Text(
                      (item.price * item.quantity).toFormattedPrice(),
                      style: AppFonts.poppins(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: const Color(0xFF0F172A),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            if (state.orderItems.length > 4) ...[
              const SizedBox(height: 4),
              Text(
                context.trArgs(
                  'order_status.more_items',
                  {'count': '${state.orderItems.length - 4}'},
                ),
                style: AppFonts.poppins(
                  fontSize: 11,
                  fontWeight: FontWeight.w500,
                  color: const Color(0xFF94A3B8),
                ),
              ),
            ],
          ],
        ),
      ),
      const SizedBox(height: 16),

      // Shop Contact Section (Chat & Call - Same Style as Other Tracking States)
      Row(
        children: [
          Expanded(
            child: ChatShakeAnimator(
              orderId: _currentOrderId,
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
                      color: const Color(0xFF0F172A)
                          .withValues(alpha: 0.05),
                      blurRadius: 10,
                      offset: const Offset(0, 3),
                    ),
                    BoxShadow(
                      color: const Color(0xFF0F172A)
                          .withValues(alpha: 0.02),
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
                      _openChat(
                        name: state.shopName ??
                            state.restaurantName ??
                            state.storeName ??
                            storeName,
                        subtitle: context.tr('common.restaurant'),
                        avatarUrl: state.logoPath ?? state.shopLogo,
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
                          orderId: _currentOrderId,
                          child: const Icon(
                            PhosphorIcons.chatCircleTextFill,
                            color: Color(0xFF1E293B),
                            size: 20,
                          ),
                        ),
                        const SizedBox(width: 10),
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
                  color: const Color(0xFF0F172A)
                      .withValues(alpha: 0.05),
                  blurRadius: 10,
                  offset: const Offset(0, 3),
                ),
                BoxShadow(
                  color: const Color(0xFF0F172A)
                      .withValues(alpha: 0.02),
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
                  _makeCall(state.shopPhone);
                },
                customBorder: const CircleBorder(),
                splashColor: AppColors.primary.withValues(alpha: 0.1),
                highlightColor: AppColors.primary.withValues(alpha: 0.05),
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
    ];
  }

  Widget _buildHeroGoogleMap(bool hasTrackingUrl) {
    final state = ActiveOrderState.instance;
    final shopPos = state.restaurantLatLng ?? _resolveShopLatLng();
    final userPos = state.userLocation ?? _resolveUserLatLng();

    // Render Lalamove's hosted live Share Link WebView (recommended by Lalamove to eliminate
    // REST polling) or an unverified shop's external tracking URL whenever available.
    // Fallback to native GoogleMap only before a Share Link exists or for non-Lalamove deliveries.
    if (!_useNativeLiveMap && hasTrackingUrl && _webController != null && !_webViewError) {
      return WebViewWidget(controller: _webController!);
    }

    if (_useNativeLiveMap || (_webController == null || _webViewError)) {
      return RepaintBoundary(
        child: GoogleMap(
          initialCameraPosition: CameraPosition(
            target: shopPos ?? userPos ?? const LatLng(13.7563, 100.5018),
            zoom: 15.0,
          ),
          markers: _markers,
          polylines: _polylines,
          padding: const EdgeInsets.only(bottom: 240),
          onMapCreated: (controller) {
            _mapController = controller;
            Future.delayed(const Duration(milliseconds: 300), () {
              if (mounted) {
                _fetchRouteIfNeeded();
                _fitBounds();
              }
            });
          },
          myLocationEnabled: false,
          zoomControlsEnabled: false,
          mapToolbarEnabled: false,
          compassEnabled: false,
        ),
      );
    } else if (_webController != null && !_webViewError) {
      return WebViewWidget(controller: _webController!);
    } else {
      return Container(
        color: const Color(0xFFF1F5F9),
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(PhosphorIcons.mapPinLine, size: 40, color: Colors.grey[400]),
              const SizedBox(height: 12),
              Text(
                context.tr('order_status.tracking_unavailable'),
                style: AppFonts.poppins(color: Colors.grey[600], fontSize: 13),
              ),
            ],
          ),
        ),
      );
    }
  }

  Widget _buildStoreFallbackLogo() {
    return Container(
      width: 36,
      height: 36,
      decoration: BoxDecoration(
        color: AppColors.primary.withValues(alpha: 0.1),
        shape: BoxShape.circle,
      ),
      child: const Center(
        child: Icon(
          Icons.storefront_rounded,
          size: 19,
          color: AppColors.primary,
        ),
      ),
    );
  }

  Widget _buildCustomerDestinationIcon() {
    final rawAvatar = AuthService().currentUser?.avatarUrl;
    final avatarUrl = (rawAvatar != null && rawAvatar.trim().isNotEmpty)
        ? FileUrlUtil.resolve(rawAvatar.trim())
        : '';

    Widget locationFallback() {
      return Container(
        width: 24,
        height: 24,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          gradient: AppColors.primaryGradient,
          boxShadow: [
            BoxShadow(
              color: AppColors.primary.withValues(alpha: 0.35),
              blurRadius: 4,
              offset: const Offset(0, 1),
            ),
          ],
        ),
        child: const Center(
          child: Icon(
            Icons.location_on_rounded,
            size: 13.5,
            color: Colors.white,
          ),
        ),
      );
    }

    if (avatarUrl.isEmpty) {
      return Container(
        margin: const EdgeInsets.only(top: 2),
        child: locationFallback(),
      );
    }

    return Container(
      margin: const EdgeInsets.only(top: 2),
      width: 24,
      height: 24,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: Colors.white,
        border: Border.all(
          color: const Color(0xFFE2E8F0),
          width: 1,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.04),
            blurRadius: 4,
            offset: const Offset(0, 1),
          ),
        ],
      ),
      child: ClipOval(
        child: CachedNetworkImage(
          imageUrl: avatarUrl,
          fit: BoxFit.cover,
          placeholder: (context, url) => Container(
            color: const Color(0xFFF1F5F9),
            child: const Center(
              child: CustomLoadingIndicator(size: 10),
            ),
          ),
          errorWidget: (context, url, error) => locationFallback(),
        ),
      ),
    );
  }



  Future<void> _openTrackingUrl(String rawUrl) async {
    final uri = Uri.tryParse(rawUrl.trim());
    if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
      return;
    }
    try {
      final launched =
          await launchUrl(uri, mode: LaunchMode.inAppBrowserView);
      if (!launched) {
        await launchUrl(uri, mode: LaunchMode.externalApplication);
      }
    } catch (e) {
      try {
        await launchUrl(uri, mode: LaunchMode.externalApplication);
      } catch (e) {
        if (kDebugMode) debugPrint('order_status_page.dart: ignored error: $e');
      }
    }
  }
}
