import 'package:cached_network_image/cached_network_image.dart';
import 'package:video_player/video_player.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:mytogetherapp/core/localization/app_translations.dart';
import 'package:mytogetherapp/core/presentation/widgets/app_dialog.dart';
import 'package:mytogetherapp/core/theme/app_fonts.dart';
import 'package:mytogetherapp/core/theme/app_colors.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:geolocator/geolocator.dart';
import 'package:dio/dio.dart';
import 'dart:async';
import 'dart:ui' as ui;
import 'dart:math' as math;
import 'package:flutter/services.dart';
import 'package:mytogetherapp/core/network/media_url.dart';
import '../../data/cart_manager.dart';
import '../../../coupons/presentation/widgets/order_coupon_discount_section.dart';
import '../../data/active_order_state.dart';
import '../../../home/data/restaurant_data.dart' show Restaurant;
import '../../../home/presentation/widgets/my_together_verified_badge.dart';
import 'awaiting_payment_page.dart';
import 'order_cancel_page.dart';
import 'order_complete_page.dart';
import 'order_status_page.dart';
import '../widgets/food_game/food_game_banner.dart';
import '../widgets/food_game/food_scramble_game_sheet.dart';
import '../../../../core/network/websocket_service.dart';
import '../../../../core/network/api_client.dart';
import '../../../../core/presentation/widgets/primary_gradient_button.dart';
import '../../../../core/presentation/widgets/gradient_text.dart';
import '../../../../core/utils/price_formatter.dart';
import '../../../../core/utils/delivery_fee_estimate.dart';
import 'package:phosphoricons_flutter/phosphoricons_flutter.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../../chat/presentation/screens/chat_page.dart';
import '../../../chat/data/services/chat_unread_controller.dart';
import '../../../chat/presentation/widgets/chat_unread_badge.dart';
import '../../../../app.dart';
import 'package:mytogetherapp/features/call/presentation/screens/call_screen.dart';
import '../../../call/data/call_session.dart';
import '../../../home/data/repositories/restaurant_repository.dart';

class _OrderAdSlide {
  final String imageUrl;
  final String? videoUrl;

  const _OrderAdSlide({required this.imageUrl, this.videoUrl});

  bool get hasVideo => videoUrl != null && videoUrl!.isNotEmpty;
}

class OrderTrackingPage extends StatefulWidget {
  final CartStore store;
  final Restaurant? restaurant;
  final int foodTotal;
  final double? deliveryFee;
  final bool allowVideo;

  const OrderTrackingPage({
    super.key,
    required this.store,
    this.restaurant,
    this.foodTotal = 0,
    this.deliveryFee,
    this.allowVideo = true,
  });

  @override
  State<OrderTrackingPage> createState() => _OrderTrackingPageState();
}

class _OrderTrackingPageState extends State<OrderTrackingPage>
    with TickerProviderStateMixin, WidgetsBindingObserver, RouteAware {
  GoogleMapController? _mapController;
  LatLng? _currentLocation;
  List<LatLng> _routePoints = [];
  // ignore: unused_field
  bool _isRouting = false;
  // ignore: unused_field
  bool _showMap = false;
  StreamSubscription<Position>? _positionStreamSubscription;

  late AnimationController _dotsAnimController;
  late AnimationController _radarAnimController;
  bool _isBottomSheetExpanded = false;

  /// When the user landed on this screen; drives calming micro-stage copy
  /// without showing a stressful countdown or loading bar.
  late final DateTime _waitingStartedAt;
  Timer? _waitingHintTimer;
  int _waitStage = 0;

  double? _deliveryFee;
  bool _isCancelling = false;
  bool _showCancelLoading = false;

  int _currentImageIndex = 0;
  Timer? _slideshowTimer;
  List<_OrderAdSlide> _adSlides = [];
  VideoPlayerController? _adVideo;
  int _adVideoGeneration = 0;
  bool _adVideoReady = false;
  bool _adVideoCompletionHandled = false;
  final Set<VideoPlayerController> _disposedAdVideos = {};

  int _currentMenuItemImageIndex = 0;
  Timer? _menuItemSlideshowTimer;
  List<String> _menuItemImages = [];

  late final Dio _dio;

  static const LatLng _defaultLocation = LatLng(13.7563, 100.5018);

  String get _restaurantName {
    final state = ActiveOrderState.instance;
    if (state.displayShopName.isNotEmpty) return state.displayShopName;
    final restaurant = widget.restaurant;
    if (restaurant != null && restaurant.name.isNotEmpty) {
      return restaurant.name;
    }
    return widget.store.name;
  }

  String? get _restaurantLogoUrl {
    final state = ActiveOrderState.instance;
    final raw = state.shopLogo ??
        state.logoPath ??
        widget.restaurant?.logoPath ??
        widget.store.shopImageUrl;
    final url = resolveMediaUrl(raw);
    return url.isNotEmpty ? url : null;
  }

  // ignore: unused_element
  String? get _foodImageUrl {
    if (widget.store.items.isNotEmpty) {
      for (final item in widget.store.items) {
        if (item.imageUrl != null && item.imageUrl!.isNotEmpty) {
          return item.imageUrl;
        } else if (item.imagePath.isNotEmpty) {
          return item.imagePath;
        }
      }
    }
    return null;
  }

  LatLng get _rawRestaurantLatLng {
    final lat = widget.restaurant?.latitude;
    final lon = widget.restaurant?.longitude;
    if (lat != null && lon != null && lat != 0) {
      return LatLng(lat, lon);
    }
    final fromState = ActiveOrderState.instance.restaurantLatLng;
    if (fromState != null && fromState.latitude != 0) {
      return fromState;
    }
    return const LatLng(13.7600, 100.5050);
  }

  LatLng get _homeLatLng {
    final saved = ActiveOrderState.instance.userLocation;
    if (saved != null && saved.latitude != 0 && saved.longitude != 0) {
      return saved;
    }

    if (_routePoints.length >= 2) {
      final first = _routePoints.first;
      final last = _routePoints.last;
      final restaurant = _rawRestaurantLatLng;
      final dFirst = Geolocator.distanceBetween(
        first.latitude,
        first.longitude,
        restaurant.latitude,
        restaurant.longitude,
      );
      final dLast = Geolocator.distanceBetween(
        last.latitude,
        last.longitude,
        restaurant.latitude,
        restaurant.longitude,
      );
      // Pin home to the route endpoint that is not the restaurant.
      return dFirst <= dLast ? last : first;
    }

    if (_routePoints.isNotEmpty) return _routePoints.first;
    return _currentLocation ?? _defaultLocation;
  }

  LatLng get _restaurantLatLng {
    final restaurant = _rawRestaurantLatLng;

    // Demo Safety: If the restaurant is way too far (e.g. in Yangon while user is in Bangkok),
    // we fallback to a local Bangkok location for a realistic demo route.
    if (restaurant.latitude != 0) {
      final userLat = _homeLatLng.latitude;
      final userLon = _homeLatLng.longitude;

      final dist = Geolocator.distanceBetween(
        restaurant.latitude,
        restaurant.longitude,
        userLat,
        userLon,
      );
      if (dist > 100000) {
        // > 100km
        return LatLng(userLat + 0.005, userLon + 0.005); // Move shop near user
      }
      return restaurant;
    }
    return const LatLng(13.7600, 100.5050);
  }

  StreamSubscription? _orderSubscription;
  Timer? _statusPollTimer;
  int? _lastReconciledOrderStatus;
  // ignore: unused_field
  Set<Marker> _markers = {};
  // ignore: unused_field
  Set<Polyline> _polylines = {};
  BitmapDescriptor? _homeIcon;
  BitmapDescriptor? _shopIcon;
  BitmapDescriptor? _restaurantBubbleIcon;

  static final Set<int> _ordersWithVideoPlayed = {};

  bool get _canPlayVideoForThisOrder {
    if (!widget.allowVideo) return false;
    final id = _currentOrderId;
    if (id != null && _ordersWithVideoPlayed.contains(id)) return false;
    return true;
  }

  bool _showAdScreen = false;
  Timer? _adTimer;
  bool _isAdVideoMuted = false;

  bool get _currentAdHasVideo =>
      _showAdScreen && _canPlayVideoForThisOrder && (_currentAdSlide?.hasVideo ?? false);

  void _pauseAdVideo() {
    final video = _adVideo;
    if (video != null && video.value.isInitialized && video.value.isPlaying) {
      video.pause();
    }
  }

  void _resumeAdVideo() {
    final video = _adVideo;
    if (video != null &&
        video.value.isInitialized &&
        !video.value.isPlaying &&
        _showAdScreen &&
        _currentAdHasVideo) {
      video.play();
    }
  }

  void _toggleAdVideoMute() {
    setState(() {
      _isAdVideoMuted = !_isAdVideoMuted;
    });
    _adVideo?.setVolume(_isAdVideoMuted ? 0.0 : 1.0);
  }

  void _startAdTimer() {
    _adTimer?.cancel();
    // Do not auto-skip waiting screen on a timer. User can skip manually.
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

    final itemUrls = <String>{};
    if (widget.store.items.isNotEmpty) {
      for (final item in widget.store.items) {
        if (item.imageUrl != null && item.imageUrl!.isNotEmpty) {
          itemUrls.add(item.imageUrl!);
        } else if (item.imagePath.isNotEmpty) {
          itemUrls.add(item.imagePath);
        }
      }
    }
    _menuItemImages = itemUrls.toList();
    if (_menuItemImages.length > 1) {
      _menuItemSlideshowTimer = Timer.periodic(const Duration(seconds: 3), (_) {
        if (mounted) setState(() => _currentMenuItemImageIndex++);
      });
    }

    _initSlideImages();
    if (ActiveOrderState.instance.shopPhone == null || ActiveOrderState.instance.shopPhone!.isEmpty) {
      if (widget.restaurant?.phone != null && widget.restaurant!.phone!.isNotEmpty) {
        ActiveOrderState.instance.shopPhone = widget.restaurant!.phone;
      }
    }

    _waitingStartedAt = DateTime.now();
    _waitingHintTimer = Timer.periodic(const Duration(seconds: 10), (_) {
      if (!mounted) return;
      final elapsedSec = DateTime.now().difference(_waitingStartedAt).inSeconds;
      final nextStage = elapsedSec < 20
          ? 0
          : elapsedSec < 55
          ? 1
          : elapsedSec < 150
          ? 2
          : 3;
      if (nextStage != _waitStage) {
        setState(() => _waitStage = nextStage);
      }
    });

    _radarAnimController = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 2),
    )..repeat();

    _dotsAnimController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1100),
      lowerBound: 0.35,
      upperBound: 1.0,
    )..repeat(reverse: true);

    WebSocketService().connect(force: true);

    // Live WebSocket order events can be missed entirely: the backend's STOMP
    // broker drops messages for any user whose socket isn't connected at that
    // instant (no durable queue). To avoid getting stuck on "awaiting
    // confirmation" for minutes, reconcile against the backend on open, when
    // the app resumes, and on a short poll while we wait.
    WidgetsBinding.instance.addObserver(this);
    _lastReconciledOrderStatus = ActiveOrderState.instance.orderStatus;
    _reconcileWithBackend(forceNavigation: true);
    _statusPollTimer = Timer.periodic(
      const Duration(seconds: 12),
      (_) => _reconcileWithBackend(),
    );

    _orderSubscription = WebSocketService().orderUpdates.listen((update) {
      if (!mounted) return;

      // Handle the server wrapper: { "type": "ORDER_UPDATE", "order": { ... } }
      Map<String, dynamic> data = update;
      if (update.containsKey('order') && update['order'] is Map) {
        data = update['order'] as Map<String, dynamic>;
      } else if (update.containsKey('data') && update['data'] is Map) {
        data = update['data'] as Map<String, dynamic>;
      }
      final status = (data['status'] as String?) ?? (update['type'] as String?);

      if (mounted) {
        setState(() {});
      }

      if (status != null) {
        final upperStatus = status.toUpperCase();

        if (ActiveOrderState.isPaymentTransitionStatus(upperStatus)) {
          final state = ActiveOrderState.instance;
          if (upperStatus == 'PAYMENT_SLIP_REQUESTED') {
            if (!state.hasNotifiedSlipRequest) {
              state.setNotifiedSlipRequest(true);
            }
          }
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) {
              final order = state.getOrder(state.orderId);
              final isVerified = order?.isVerified ??
                  widget.restaurant?.isVerified ??
                  widget.store.isVerified;
              if (isVerified) {
                _navigateToOrderStatus(autoShowPaymentSheet: !state.isCodPayment);
              } else {
                _navigateToPayment();
              }
            }
          });
        } else if (ActiveOrderState.isCookingTransitionStatus(upperStatus) ||
            upperStatus == 'ON_THE_WAY' ||
            upperStatus == 'DELIVERING') {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _navigateToOrderStatus();
          });
        } else if (upperStatus == 'CANCELLED' ||
            upperStatus == 'CANCELED' ||
            status == '-1') {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _navigateToCancelPage();
          });
        }
      }
    });

    _dio = Dio();

    _checkCachedData();
    _fetchLalamoveQuotationIfNeeded();
    if (_routePoints.isNotEmpty) {
      _showMap = true;
    }

    // Pre-build custom marker icons
    if (ActiveOrderState.instance.isPickupFulfillment) {
      if (mounted) setState(() => _showMap = false);
    } else {
      _buildCustomMarkers().then((_) {
        _updateRestaurantBubbleBitmap();
        _initLocationAndRoute();
      });
    }
  }

  void _checkCachedData() {
    final state = ActiveOrderState.instance;
    _deliveryFee = widget.deliveryFee ?? state.deliveryFee ?? _deliveryFee;
    if (state.routePoints.isNotEmpty) {
      _routePoints = state.routePoints;
    }
    final savedUser = state.userLocation;
    if (savedUser != null &&
        savedUser.latitude != 0 &&
        savedUser.longitude != 0) {
      _currentLocation = savedUser;
    }
  }

  Future<void> _fetchLalamoveQuotationIfNeeded() async {
    final state = ActiveOrderState.instance;
    final isVerifiedShop = state.isVerified || (widget.restaurant?.isVerified ?? false);
    if (!isVerifiedShop || state.isFreeDelivery || state.isPickupFulfillment) return;
    if ((_deliveryFee != null && _deliveryFee! > 0) ||
        (state.deliveryFee != null && state.deliveryFee! > 0)) {
      return;
    }

    final rawShopId = state.shopId ?? widget.restaurant?.id.toString();
    final shopId = int.tryParse(rawShopId ?? '');
    final lat = state.userLocation?.latitude ?? _currentLocation?.latitude;
    final lon = state.userLocation?.longitude ?? _currentLocation?.longitude;

    if (shopId == null || lat == null || lon == null || (lat == 0 && lon == 0)) return;

    try {
      final response = await ApiClient().dio.post(
        '${ApiClient.apiPrefix}/user/orders/delivery-quotation',
        data: {
          'shopId': shopId,
          'lat': lat,
          'lon': lon,
          if (state.userLocationName != null) 'address': state.userLocationName,
        },
      );
      final body = response.data;
      final data = body is Map && body['data'] is Map
          ? Map<String, dynamic>.from(body['data'] as Map)
          : (body is Map ? Map<String, dynamic>.from(body) : null);
      final fee = (data?['deliveryFee'] as num?)?.toDouble() ??
          (data?['originalFee'] as num?)?.toDouble() ??
          (data?['fee'] as num?)?.toDouble();
      if (fee != null && fee > 0 && mounted) {
        setState(() {
          _deliveryFee = fee;
        });
        state.deliveryFee = fee;
        state.displayDeliveryFee = fee.toFormattedPrice();
      }
      final durationMins = (data?['durationMins'] as num?)?.toInt() ??
          (data?['duration'] as num?)?.toInt();
      if (durationMins != null && durationMins > 0) {
        state.routeDurationMins = durationMins;
        state.estimatedTime = '$durationMins mins';
      }
    } catch (_) {}
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _resumeAdVideo();
      // Socket may have been torn down while backgrounded; force a reconnect
      // and immediately catch up via REST in case an update was missed.
      WebSocketService().connect(force: true);
      _reconcileWithBackend(forceNavigation: true);
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive) {
      _pauseAdVideo();
    }
  }

  /// Syncs order state from the API. Navigation only runs when [forceNavigation]
  /// is true (app resume) or when status advances past "awaiting shop" (0→…)
  /// so the 12s poll does not repeatedly replace routes.
  Future<void> _reconcileWithBackend({bool forceNavigation = false}) async {
    await ActiveOrderState.instance.syncActiveOrder();
    if (!mounted) return;

    final state = ActiveOrderState.instance;
    final status = state.orderStatus;
    final previousStatus = _lastReconciledOrderStatus;
    _lastReconciledOrderStatus = status;

    if (mounted) setState(() {});

    final advancedFromAwaitingShop =
        previousStatus == 0 && status != 0;
    final advancedToCooking = previousStatus == 1 && status == 2;
    final shouldNavigate = (forceNavigation ||
            advancedFromAwaitingShop ||
            advancedToCooking) &&
        status != 0;

    if (!shouldNavigate) return;

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (status == 1) {
        final order = state.getOrder(state.orderId);
        final isVerified = order?.isVerified ??
            widget.restaurant?.isVerified ??
            widget.store.isVerified;
        if (isVerified) {
          _navigateToOrderStatus(autoShowPaymentSheet: !state.isCodPayment);
        } else if (!AwaitingPaymentPage.isCurrentlyVisible) {
          _navigateToPayment();
        }
      } else if (status == 2 || status == 3) {
        if (!OrderStatusPage.isCurrentlyVisible) {
          _navigateToOrderStatus();
        }
      } else if (status == 4 && !OrderCompletePage.isCurrentlyVisible) {
        Navigator.pushReplacement(
          context,
          MaterialPageRoute(builder: (_) => const OrderCompletePage()),
        );
      } else if (status == -1) {
        if (state.wasCancelledByUser(state.orderId)) {
          Navigator.popUntil(context, (route) => route.isFirst);
        } else {
          _navigateToCancelPage();
        }
      }
    });
  }

  void _navigateToCancelPage() {
    if (!mounted) return;
    _endAdScreen();
    _statusPollTimer?.cancel();
    final cancelledOrder = ActiveOrderState.instance.getOrder(ActiveOrderState.instance.orderId);
    Navigator.pushReplacement(
      context,
      MaterialPageRoute(
        builder: (_) => OrderCancelPage(
          orderId: cancelledOrder?.orderId ?? '',
          reason: cancelledOrder?.cancelReason,
          shopId: cancelledOrder?.shopId,
          shopName: cancelledOrder?.shopNameEn ??
              cancelledOrder?.shopName ??
              cancelledOrder?.restaurantName ??
              cancelledOrder?.storeName,
          shopNameMm: cancelledOrder?.shopNameMm,
          shopNameTh: cancelledOrder?.shopNameTh,
          shopLogo: cancelledOrder?.shopLogo ?? cancelledOrder?.logoPath,
          shopImageUrl: cancelledOrder?.shopImageUrl,
          cancelledByUser: ActiveOrderState.instance.wasCancelledByUser(cancelledOrder?.orderId),
        ),
      ),
    );
  }

  @override
  void dispose() {
    _menuItemSlideshowTimer?.cancel();
    _adTimer?.cancel();
    _radarAnimController.dispose();
    App.routeObserver.unsubscribe(this);
    WidgetsBinding.instance.removeObserver(this);
    _statusPollTimer?.cancel();
    _waitingHintTimer?.cancel();
    _slideshowTimer?.cancel();
    _releaseAdVideo();
    _positionStreamSubscription?.cancel();
    _orderSubscription?.cancel();
    _mapController?.dispose();
    _dotsAnimController.dispose();
    super.dispose();
  }

  @override
  void didPushNext() {
    _pauseAdVideo();
    super.didPushNext();
  }

  @override
  void didPopNext() {
    _resumeAdVideo();
    super.didPopNext();
  }

  void _initSlideImages() {
    _adSlides = [];
    _currentImageIndex = 0;
    // Only show ad screen if order waiting banners exist from API;
    // otherwise normally show wave style screen.
    _fetchOrderWaitingBanner();
  }

  _OrderAdSlide? get _currentAdSlide {
    if (_adSlides.isEmpty) return null;
    return _adSlides[_currentImageIndex % _adSlides.length];
  }

  void _endAdScreen() {
    _adTimer?.cancel();
    _slideshowTimer?.cancel();
    if (!mounted) {
      _releaseAdVideo();
      return;
    }
    setState(() => _showAdScreen = false);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _releaseAdVideo();
    });
  }

  void _startAdSlide() {
    _slideshowTimer?.cancel();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_showAdScreen) return;
      unawaited(_syncAdVideo());
      _scheduleAdAdvance();
    });
  }

  void _scheduleAdAdvance({bool force = false}) {
    _slideshowTimer?.cancel();
    if (!_showAdScreen || _adSlides.length <= 1) return;
    final slide = _currentAdSlide;
    if (!force && slide != null && slide.hasVideo) return;
    _slideshowTimer = Timer(const Duration(seconds: 5), () {
      if (!mounted || !_showAdScreen) return;
      _advanceAdSlide();
    });
  }

  void _advanceAdSlide() {
    if (!mounted || !_showAdScreen || _adSlides.length <= 1) return;
    setState(() {
      _currentImageIndex = (_currentImageIndex + 1) % _adSlides.length;
      _adVideoReady = false;
    });
    _startAdSlide();
  }

  void _releaseAdVideo() {
    _adVideoGeneration++;
    _adVideoReady = false;
    _adVideoCompletionHandled = true;
    final controller = _adVideo;
    _adVideo = null;
    unawaited(_disposeAdVideo(controller));
  }

  Future<void> _disposeAdVideo(VideoPlayerController? controller) async {
    if (controller == null || _disposedAdVideos.contains(controller)) return;
    _disposedAdVideos.add(controller);
    controller.removeListener(_onAdVideoTick);
    await controller.dispose();
  }

  Future<void> _syncAdVideo() async {
    final generation = ++_adVideoGeneration;
    final previous = _adVideo;
    _adVideo = null;
    _adVideoReady = false;
    _adVideoCompletionHandled = false;
    await _disposeAdVideo(previous);
    if (!mounted || generation != _adVideoGeneration || !_showAdScreen) return;
    if (!_canPlayVideoForThisOrder) return;

    final url = _currentAdSlide?.videoUrl;
    if (url == null || url.isEmpty) return;

    final controller = VideoPlayerController.networkUrl(
      Uri.parse(url),
      videoPlayerOptions: VideoPlayerOptions(mixWithOthers: true),
    );
    _adVideo = controller;
    try {
      await controller.initialize();
      if (!mounted || generation != _adVideoGeneration || !_showAdScreen) {
        await _disposeAdVideo(controller);
        if (identical(_adVideo, controller)) _adVideo = null;
        return;
      }
      await controller.setLooping(true);
      await controller.setVolume(_isAdVideoMuted ? 0.0 : 1.0);
      controller.addListener(_onAdVideoTick);
      await controller.play();
      final id = _currentOrderId;
      if (id != null) {
        _ordersWithVideoPlayed.add(id);
      }
      if (!mounted || generation != _adVideoGeneration) return;
      setState(() => _adVideoReady = true);
    } catch (_) {
      await _disposeAdVideo(controller);
      if (identical(_adVideo, controller)) _adVideo = null;
      if (!mounted || generation != _adVideoGeneration || !_showAdScreen) return;
      if (_adSlides.length > 1) _scheduleAdAdvance(force: true);
    }
  }

  void _onAdVideoTick() {
    final controller = _adVideo;
    if (controller == null ||
        _adVideoCompletionHandled ||
        !_showAdScreen ||
        !controller.value.isInitialized) {
      return;
    }
    final duration = controller.value.duration;
    if (duration == Duration.zero) return;
    final ended =
        controller.value.position >= duration - const Duration(milliseconds: 200);
    if (!ended) return;
    _adVideoCompletionHandled = true;
    if (_adSlides.length <= 1) return;
    Future.microtask(() {
      if (!mounted || !_showAdScreen) return;
      _advanceAdSlide();
    });
  }

  Future<void> _fetchOrderWaitingBanner() async {
    try {
      final banners = await RestaurantRepository.instance.getBanners(
        position: 'Order',
      );
      if (!mounted || banners.isEmpty) return;
      final slides = <_OrderAdSlide>[];
      for (final banner in banners) {
        final imageUrl = banner.imageUrl;
        final videoUrl = banner.videoUrl;
        if (imageUrl.isEmpty && (videoUrl == null || videoUrl.isEmpty)) {
          continue;
        }
        slides.add(
          _OrderAdSlide(
            imageUrl: imageUrl,
            videoUrl: _canPlayVideoForThisOrder && videoUrl != null && videoUrl.isNotEmpty ? videoUrl : null,
          ),
        );
      }
      if (slides.isEmpty) return;

      _slideshowTimer?.cancel();
      if (!mounted) return;
      setState(() {
        _adSlides = slides;
        _currentImageIndex = 0;
        _adVideoReady = false;
        _showAdScreen = true;
      });
      _startAdTimer();
      _startAdSlide();
    } catch (_) {
      // Keep normal wave style screen when banners cannot be loaded.
    }
  }

  Future<void> _initLocationAndRoute() async {
    bool serviceEnabled = await Geolocator.isLocationServiceEnabled();
    LocationPermission permission = await Geolocator.checkPermission();
    if (permission == LocationPermission.denied) {
      permission = await Geolocator.requestPermission();
    }

    LatLng? userLoc;
    if (serviceEnabled &&
        permission != LocationPermission.denied &&
        permission != LocationPermission.deniedForever) {
      // Last-known position is fast on mobile but unsupported on web.
      if (!kIsWeb) {
        try {
          final last = await Geolocator.getLastKnownPosition();
          if (last != null &&
              ActiveOrderState.instance.userLocation == null &&
              _routePoints.isEmpty) {
            userLoc = LatLng(last.latitude, last.longitude);
            if (mounted) setState(() => _currentLocation = userLoc);
          }
        } catch (e) {
          if (kDebugMode) debugPrint('order_tracking_page.dart: ignored error: $e');
        }
      }

      // Start continuous updates in background
      _positionStreamSubscription =
          Geolocator.getPositionStream(
            locationSettings: const LocationSettings(
              accuracy: LocationAccuracy.medium,
              distanceFilter: 15,
            ),
          ).listen((pos) {
            // Keep the home pin on the saved delivery address / route endpoint.
            // Emulator GPS often drifts to a default city center and breaks alignment.
            if (ActiveOrderState.instance.userLocation != null ||
                _routePoints.isNotEmpty) {
              return;
            }
            final newLoc = LatLng(pos.latitude, pos.longitude);
            if (mounted) {
              setState(() {
                _currentLocation = newLoc;
                _updateMarkersAndPolylines();
              });
            }
          });
    }

    final startLoc = _homeLatLng;
    if (mounted) setState(() => _currentLocation ??= startLoc);

    if (_routePoints.isEmpty) {
      // Show map immediately with skeleton/default state, then fetch route
      if (mounted) setState(() => _showMap = true);
      await _fetchRoute(startLoc);
    } else {
      _buildInitialMarkersAndPolylines();
      _updateRestaurantBubbleBitmap();
      if (mounted) setState(() => _showMap = true);
      // Zoom to cached route
      Future.delayed(const Duration(milliseconds: 400), () {
        if (mounted && _routePoints.isNotEmpty && _mapController != null) {
          _fitBounds(_routePoints);
        }
      });
    }
  }

  void _buildInitialMarkersAndPolylines() {
    _updateMarkersAndPolylines();
  }

  // ---------------------------------------------------------------------------
  // Custom Marker Builders
  // ---------------------------------------------------------------------------

  Future<void> _buildCustomMarkers() async {
    _homeIcon = await _drawMarkerBitmap(
      icon: Icons.home_rounded,
      bgColor: AppColors.primary,
      iconColor: Colors.white,
      size: 45, // Reduced from 60
    );
    _shopIcon = await _drawMarkerBitmap(
      icon: Icons.restaurant,
      bgColor: AppColors.primary,
      iconColor: Colors.white,
      size: 45, // Reduced from 60
    );
    if (mounted) setState(() {});
  }

  Future<BitmapDescriptor> _drawMarkerBitmap({
    required IconData icon,
    required Color bgColor,
    required Color iconColor,
    double size = 75,
  }) async {
    final pictureRecorder = ui.PictureRecorder();
    final canvas = Canvas(pictureRecorder);
    final double r = size / 2;

    // Shadow
    canvas.drawCircle(
      Offset(r, r + 4),
      r * 0.85,
      Paint()..color = Colors.black.withValues(alpha: 0.18),
    );

    // White border ring
    canvas.drawCircle(Offset(r, r), r, Paint()..color = Colors.white);

    // Gradient fill
    final paint = Paint()
      ..shader = AppColors.primaryGradient.createShader(
        Rect.fromLTWH(0, 0, size, size),
      );
    canvas.drawCircle(Offset(r, r), r - 4, paint);

    // Icon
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
    return BitmapDescriptor.bytes(data!.buffer.asUint8List());
  }

  Future<void> _updateRestaurantBubbleBitmap() async {
    final bmp = await _drawRestaurantBubbleBitmap(
      name: _restaurantName,
      logoUrl: _restaurantLogoUrl,
    );

    if (mounted) {
      setState(() {
        _restaurantBubbleIcon = bmp;
        _updateMarkersAndPolylines();
      });
    }
  }

  Future<ui.Image?> _loadNetworkImage(String url) async {
    try {
      final response = await _dio.get<List<int>>(
        url,
        options: Options(responseType: ResponseType.bytes),
      );
      final bytes = response.data;
      if (bytes == null || bytes.isEmpty) return null;
      final codec = await ui.instantiateImageCodec(Uint8List.fromList(bytes));
      final frame = await codec.getNextFrame();
      return frame.image;
    } catch (_) {
      return null;
    }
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
    canvas.drawImageRect(image, src, dst, Paint());
    canvas.restore();
  }

  Future<BitmapDescriptor> _drawRestaurantBubbleBitmap({
    required String name,
    String? logoUrl,
  }) async {
    final ui.PictureRecorder pictureRecorder = ui.PictureRecorder();
    final Canvas canvas = Canvas(pictureRecorder);

    const double boxHeight = 52.0;
    const double pointerWidth = 16.0;
    const double pointerHeight = 10.0;
    const double shadowBottomPadding = 4.0;
    const double bubbleLogoSize = 28.0;
    const double bubblePadding = 12.0;
    const double bubbleLogoGap = 8.0;
    const double maxBubbleTextWidth = 150.0;

    final ui.Image? logoImage =
        logoUrl != null ? await _loadNetworkImage(logoUrl) : null;

    final TextPainter namePainter = TextPainter(
      text: TextSpan(
        text: name,
        style: AppFonts.poppins(
          fontSize: 14,
          fontWeight: FontWeight.w600,
          color: Colors.white,
        ),
      ),
      textDirection: TextDirection.ltr,
      maxLines: 1,
      ellipsis: '…',
    )..layout(maxWidth: maxBubbleTextWidth);

    final double bubbleContentWidth = (logoImage != null
            ? bubbleLogoSize + bubbleLogoGap
            : 0) +
        namePainter.width;
    final double boxWidth = bubbleContentWidth + bubblePadding * 2;
    final double totalWidth = boxWidth;
    final double totalHeight = boxHeight + pointerHeight + shadowBottomPadding;
    final double centerX = totalWidth / 2;

    final RRect bubbleRRect = RRect.fromRectAndRadius(
      Rect.fromLTWH(centerX - boxWidth / 2, 0, boxWidth, boxHeight),
      const Radius.circular(12),
    );
    canvas.drawRRect(
      bubbleRRect.shift(const Offset(0, 8)),
      Paint()
        ..color = Colors.black.withValues(alpha: 0.18)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 12),
    );

    final Path pointerPath = Path()
      ..moveTo(centerX - pointerWidth / 2, boxHeight - 2)
      ..lineTo(centerX + pointerWidth / 2, boxHeight - 2)
      ..lineTo(centerX, boxHeight + pointerHeight)
      ..close();

    final Path fullBubble = Path.combine(
      PathOperation.union,
      Path()..addRRect(bubbleRRect),
      pointerPath,
    );

    canvas.drawPath(
      fullBubble,
      Paint()
        ..shader = AppColors.primaryGradient.createShader(
          Rect.fromLTWH(0, 0, totalWidth, boxHeight),
        ),
    );
    canvas.drawPath(
      fullBubble,
      Paint()
        ..color = Colors.white
        ..style = PaintingStyle.stroke
        ..strokeWidth = 4,
    );

    final double bubbleContentStartX = centerX - bubbleContentWidth / 2;
    final double bubbleContentCenterY = boxHeight / 2;

    if (logoImage != null) {
      final logoCenter = Offset(
        bubbleContentStartX + bubbleLogoSize / 2,
        bubbleContentCenterY,
      );
      canvas.drawCircle(
        logoCenter,
        bubbleLogoSize / 2,
        Paint()..color = Colors.white,
      );
      _paintCircularImage(
        canvas,
        logoImage,
        logoCenter,
        bubbleLogoSize / 2 - 2,
      );
    }

    namePainter.paint(
      canvas,
      Offset(
        bubbleContentStartX +
            (logoImage != null ? bubbleLogoSize + bubbleLogoGap : 0),
        bubbleContentCenterY - namePainter.height / 2,
      ),
    );

    final ui.Image img = await pictureRecorder.endRecording().toImage(
      totalWidth.toInt(),
      totalHeight.toInt(),
    );
    final ByteData? data = await img.toByteData(format: ui.ImageByteFormat.png);
    return BitmapDescriptor.bytes(data!.buffer.asUint8List());
  }

  // ---------------------------------------------------------------------------

  void _updateMarkersAndPolylines() {
    final sets = <Marker>{};

    sets.add(
      Marker(
        markerId: const MarkerId('restaurant'),
        position: _restaurantLatLng,
        icon:
            _shopIcon ??
            BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueRose),
        anchor: const Offset(0.5, 0.5),
      ),
    );

    if (_restaurantBubbleIcon != null) {
      sets.add(
        Marker(
          markerId: const MarkerId('restaurant_bubble'),
          position: _restaurantLatLng,
          icon: _restaurantBubbleIcon!,
          anchor: const Offset(0.5, 1.15),
          zIndexInt: 3,
        ),
      );
    }

    if (_homeLatLng.latitude != 0) {
      sets.add(
        Marker(
          markerId: const MarkerId('user'),
          position: _homeLatLng,
          icon:
              _homeIcon ??
              BitmapDescriptor.defaultMarkerWithHue(
                BitmapDescriptor.hueAzure,
              ),
          anchor: const Offset(0.5, 0.5),
        ),
      );
    }

    final polySet = <Polyline>{};
    if (_routePoints.isNotEmpty) {
      // Primary app pink route to match the image
      polySet.add(
        Polyline(
          polylineId: const PolylineId('route'),
          points: _routePoints,
          color: AppColors.primary,
          width: 3,
          jointType: JointType.round,
          startCap: Cap.roundCap,
          endCap: Cap.roundCap,
        ),
      );
    }

    if (mounted) {
      setState(() {
        _markers = sets;
        _polylines = polySet;
      });
    }
  }

  void _fitBounds(List<LatLng> points) {
    if (points.isEmpty || _mapController == null) return;

    // Include both user and restaurant in the bounds
    final all = [...points, _restaurantLatLng, _homeLatLng];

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

    final bounds = LatLngBounds(
      southwest: LatLng(minLat, minLng),
      northeast: LatLng(maxLat, maxLng),
    );

    _mapController!.animateCamera(CameraUpdate.newLatLngBounds(bounds, 150));
  }

  Future<void> _fetchRoute(LatLng start) async {
    final dest = _restaurantLatLng;
    setState(() => _isRouting = true);

    try {
      // Route in actual delivery direction: shop (dest) -> customer (start)
      final url =
          'https://router.project-osrm.org/route/v1/driving/${dest.longitude},${dest.latitude};${start.longitude},${start.latitude}?geometries=geojson';
      final response = await _dio
          .get(url)
          .timeout(const Duration(seconds: 5)); // Reduced from 10s

      if (response.statusCode == 200 &&
          response.data['routes'] != null &&
          (response.data['routes'] as List).isNotEmpty) {
        final route = response.data['routes'][0];
        final List coords = route['geometry']['coordinates'];
        final double distanceM = (route['distance'] as num).toDouble();
        final double durationS = (route['duration'] as num).toDouble();

        final List<LatLng> points = coords
            .map<LatLng>((c) => LatLng(c[1], c[0]))
            .toList();

        final km = distanceM / 1000;
        final mins = (durationS / 60).ceil();

        // Prefer backend delivery fee from WebSocket / quotation if available;
        // only estimate an upfront fixed fee for Verified Shops.
        final isVerifiedShop = ActiveOrderState.instance.isVerified ||
            (widget.restaurant?.isVerified ?? widget.store.isVerified);
        final backendFee = ActiveOrderState.instance.deliveryFee ?? widget.deliveryFee ?? _deliveryFee;
        final double? fee = (backendFee != null && backendFee > 0 && backendFee < 1000)
            ? backendFee
            : (isVerifiedShop ? (DeliveryFeeEstimate.midFee(km) + 10) : null);

        if (mounted) {
          final polyPoints = [dest, ...points, start];
          setState(() {
            _routePoints = polyPoints;
            if (fee != null) _deliveryFee = fee;
            _isRouting = false;
            if (ActiveOrderState.instance.userLocation == null) {
              _currentLocation = start;
            }
            _updateMarkersAndPolylines();
          });

          // Cache in global state
          ActiveOrderState.instance.updateRouteData(
            points: polyPoints,
            distanceKm: km,
            durationMins: mins,
            fee: fee,
          );

          Future.delayed(const Duration(milliseconds: 500), () {
            if (mounted) {
              _fitBounds(polyPoints);
            }
          });
        }
      } else {
        if (mounted) setState(() => _isRouting = false);
      }
    } catch (e) {
      if (mounted) {
        final fallbackPoints = [start, dest];
        final distanceM = Geolocator.distanceBetween(
          dest.latitude,
          dest.longitude,
          start.latitude,
          start.longitude,
        );
        // Apply 1.4x urban routing detour factor (mirrors backend ROUTING_DETOUR_FACTOR)
        final km = (distanceM / 1000) * 1.4;
        final mins = (km * 2).ceil(); // Rough estimate: 2 mins per km

        // Use backend fee or estimate (Verified shops only)
        final isVerifiedShop = ActiveOrderState.instance.isVerified ||
            (widget.restaurant?.isVerified ?? widget.store.isVerified);
        final backendFee = ActiveOrderState.instance.deliveryFee ?? widget.deliveryFee ?? _deliveryFee;
        final double? fee = (backendFee != null && backendFee > 0)
            ? backendFee
            : (isVerifiedShop ? (DeliveryFeeEstimate.midFee(km) + 10) : null);

        setState(() {
          _routePoints = fallbackPoints;
          if (fee != null) _deliveryFee = fee;
          _isRouting = false;
          if (ActiveOrderState.instance.userLocation == null) {
            _currentLocation = start;
          }
          _updateMarkersAndPolylines();
        });

        ActiveOrderState.instance.updateRouteData(
          points: fallbackPoints,
          distanceKm: km,
          durationMins: mins,
          fee: fee,
        );

        Future.delayed(const Duration(milliseconds: 300), () {
          if (mounted && _mapController != null) {
            _fitBounds(fallbackPoints);
          }
        });
      }
    }
  }

  void _goHome() {
    Navigator.of(context).popUntil((route) => route.isFirst);
  }

  void _navigateToPayment() {
    if (!mounted || AwaitingPaymentPage.isCurrentlyVisible) return;
    _endAdScreen();
    _statusPollTimer?.cancel();
    _dotsAnimController.stop();
    final fee = _effectiveDeliveryFee;
    Navigator.pushReplacement(
      context,
      MaterialPageRoute(
        builder: (_) => AwaitingPaymentPage(
          orderId: ActiveOrderState.instance.orderId,
          foodTotal: widget.foodTotal.toDouble(),
          deliveryFee: fee,
        ),
      ),
    );
  }

  void _navigateToOrderStatus({bool autoShowPaymentSheet = false}) {
    if (!mounted || OrderStatusPage.isCurrentlyVisible) return;
    _endAdScreen();
    _statusPollTimer?.cancel();
    final fee = _effectiveDeliveryFee;
    Navigator.pushReplacement(
      context,
      MaterialPageRoute(
        builder: (_) => OrderStatusPage(
          foodTotal: widget.foodTotal.toDouble(),
          deliveryFee: fee,
          autoShowPaymentSheet: autoShowPaymentSheet,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        children: [
          // ── FULL-BLEED WAITING ADS (~72%) ──────────────────────────────────
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            bottom: 0,
            child: _showAdScreen ? _buildShopImageBackground() : _buildPostAdBackground(),
          ),

          if (!_showAdScreen)
            Positioned(
              top: MediaQuery.of(context).padding.top + 10,
              right: 16,
              child: GestureDetector(
                onTap: _goHome,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(20),
                  child: BackdropFilter(
                    filter: ui.ImageFilter.blur(sigmaX: 12, sigmaY: 12),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 7,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.92),
                        borderRadius: BorderRadius.circular(20),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.14),
                            blurRadius: 10,
                          ),
                        ],
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(
                            Icons.keyboard_arrow_down_rounded,
                            color: Color(0xFF1E293B),
                            size: 18,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            context.tr('order_tracking.browse_home'),
                            style: AppFonts.poppins(
                              color: const Color(0xFF1E293B),
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),

          // ── TOP-LEFT CLOSE WAITING STATE (DOWN ICON BUTTON) ────────────────
          if (_showAdScreen)
            Positioned(
              top: MediaQuery.of(context).padding.top + 10,
              left: 16,
              child: GestureDetector(
                onTap: _endAdScreen,
                child: ClipOval(
                  child: BackdropFilter(
                    filter: ui.ImageFilter.blur(sigmaX: 12, sigmaY: 12),
                    child: Container(
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.45),
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: Colors.white.withValues(alpha: 0.25),
                          width: 1,
                        ),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.2),
                            blurRadius: 8,
                          ),
                        ],
                      ),
                      child: const Center(
                        child: Icon(
                          Icons.keyboard_arrow_down_rounded,
                          color: Colors.white,
                          size: 26,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),

          // ── TOP-RIGHT WAITING ACTIONS (MUTE & SKIP) ────────────────────────
          if (_showAdScreen)
            Positioned(
              top: MediaQuery.of(context).padding.top + 10,
              right: 16,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (_currentAdHasVideo) ...[
                    GestureDetector(
                      onTap: _toggleAdVideoMute,
                      child: ClipOval(
                        child: BackdropFilter(
                          filter: ui.ImageFilter.blur(sigmaX: 12, sigmaY: 12),
                          child: Container(
                            width: 38,
                            height: 38,
                            decoration: BoxDecoration(
                              color: Colors.black.withValues(alpha: 0.45),
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: Colors.white.withValues(alpha: 0.25),
                                width: 1,
                              ),
                              boxShadow: [
                                BoxShadow(
                                  color: Colors.black.withValues(alpha: 0.2),
                                  blurRadius: 8,
                                ),
                              ],
                            ),
                            child: Center(
                              child: Icon(
                                _isAdVideoMuted
                                    ? Icons.volume_off_rounded
                                    : Icons.volume_up_rounded,
                                color: Colors.white,
                                size: 18,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                  ],
                  GestureDetector(
                    onTap: _endAdScreen,
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(20),
                      child: BackdropFilter(
                        filter: ui.ImageFilter.blur(sigmaX: 12, sigmaY: 12),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 8,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.black.withValues(alpha: 0.45),
                            borderRadius: BorderRadius.circular(20),
                            border: Border.all(
                              color: Colors.white.withValues(alpha: 0.25),
                              width: 1,
                            ),
                            boxShadow: [
                              BoxShadow(
                                color: Colors.black.withValues(alpha: 0.2),
                                blurRadius: 8,
                              ),
                            ],
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                context.tr('order_tracking.skip'),
                                style: AppFonts.poppins(
                                  color: Colors.white,
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              const SizedBox(width: 4),
                              const Icon(
                                Icons.arrow_forward_ios_rounded,
                                color: Colors.white,
                                size: 11,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),

          // ── COMPACT ORDER BOTTOM SHEET ─────────────────────────────────────
          Positioned(
            bottom: 0,
            left: 0,
            right: 0,
            child: GestureDetector(
              onVerticalDragEnd: (details) {
                if (details.primaryVelocity != null) {
                  if (details.primaryVelocity! < -50) {
                    setState(() => _isBottomSheetExpanded = true);
                  } else if (details.primaryVelocity! > 50) {
                    setState(() => _isBottomSheetExpanded = false);
                  }
                }
              },
              child: Container(
                decoration: const BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black12,
                      blurRadius: 20,
                      offset: Offset(0, -4),
                    ),
                  ],
                ),
                child: SafeArea(
                  top: false,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      // Drag handle
                      GestureDetector(
                        onTap: () {
                          setState(() => _isBottomSheetExpanded = !_isBottomSheetExpanded);
                        },
                        behavior: HitTestBehavior.opaque,
                        child: Padding(
                          padding: const EdgeInsets.only(top: 10, bottom: 4),
                          child: Container(
                            width: 40,
                            height: 4,
                            decoration: BoxDecoration(
                              color: const Color(0xFFCBD5E1),
                              borderRadius: BorderRadius.circular(2),
                            ),
                          ),
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(20, 4, 20, 14),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              crossAxisAlignment: CrossAxisAlignment.center,
                              children: [
                                AnimatedBuilder(
                                  animation: _dotsAnimController,
                                  builder: (context, _) {
                                    final t = _dotsAnimController.value;
                                    return Container(
                                      width: 10,
                                      height: 10,
                                      decoration: BoxDecoration(
                                        shape: BoxShape.circle,
                                        gradient: AppColors.primaryGradient,
                                        boxShadow: [
                                          BoxShadow(
                                            color: AppColors.primary.withValues(
                                              alpha: 0.45 * t,
                                            ),
                                            blurRadius: 6 + (4 * t),
                                            spreadRadius: 1.5 * t,
                                          ),
                                        ],
                                      ),
                                    );
                                  },
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: AnimatedSwitcher(
                                    duration: const Duration(milliseconds: 350),
                                    child: Align(
                                      key: ValueKey('stage_title_$_waitStage'),
                                      alignment: Alignment.centerLeft,
                                      child: Text(
                                        context.tr(_stageTitleKey),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: AppFonts.poppins(
                                          fontSize: 17.5,
                                          fontWeight: FontWeight.w700,
                                          color: const Color(0xFF1E293B),
                                          letterSpacing: -0.3,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                GestureDetector(
                                  onTap: () => setState(
                                    () => _isBottomSheetExpanded =
                                        !_isBottomSheetExpanded,
                                  ),
                                  behavior: HitTestBehavior.opaque,
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                      vertical: 5,
                                    ),
                                    decoration: BoxDecoration(
                                      color: const Color(0xFFF1F5F9),
                                      borderRadius: BorderRadius.circular(999),
                                    ),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        GradientText(
                                          _calculateTotalAmount
                                              .toFormattedPrice(),
                                          style: AppFonts.poppins(
                                            fontSize: 12.5,
                                            fontWeight: FontWeight.w700,
                                          ),
                                        ),
                                        const SizedBox(width: 3),
                                        Icon(
                                          _isBottomSheetExpanded
                                              ? Icons.keyboard_arrow_down_rounded
                                              : Icons.keyboard_arrow_up_rounded,
                                          size: 16,
                                          color: const Color(0xFF475569),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 5),
                            AnimatedSwitcher(
                              duration: const Duration(milliseconds: 350),
                              child: Align(
                                key: ValueKey('stage_sub_$_waitStage'),
                                alignment: Alignment.centerLeft,
                                child: Text(
                                  context.tr(_stageSubtitleKey),
                                  style: AppFonts.poppins(
                                    fontSize: 12.5,
                                    color: const Color(0xFF64748B),
                                    height: 1.4,
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(height: 12),
                            if (!_showAdScreen) ...[
                              const FoodGameBanner(),
                              const SizedBox(height: 12),
                            ],
                            _buildSheetActionStrip(context),

                            AnimatedSize(
                              duration: const Duration(milliseconds: 300),
                              curve: Curves.easeInOut,
                              child: !_isBottomSheetExpanded
                                  ? const SizedBox(width: double.infinity)
                                  : ConstrainedBox(
                                      constraints: BoxConstraints(
                                        maxHeight:
                                            MediaQuery.of(context).size.height *
                                            0.46,
                                      ),
                                      child: SingleChildScrollView(
                                        physics:
                                            const BouncingScrollPhysics(),
                                        child: Column(
                                          children: [
                                            if (_showAdScreen) ...[
                                              const SizedBox(height: 14),
                                              const FoodGameBanner(),
                                            ],
                                            const SizedBox(height: 14),
                                            Container(
                                              padding: const EdgeInsets.all(16),
                                              decoration: BoxDecoration(
                                                color: const Color(0xFFF8FAFC),
                                                borderRadius:
                                                    BorderRadius.circular(16),
                                                border: Border.all(
                                                  color: const Color(0xFFE2E8F0),
                                                ),
                                              ),
                                              child: Column(
                                                children: [
                                                  _buildInfoRow(
                                                    label: context.tr(
                                                      'order_status.food_total',
                                                    ),
                                                    value:
                                                        _formatWithoutCurrency(
                                                          ActiveOrderState
                                                                  .instance
                                                                  .displayFoodPrice ??
                                                              widget.foodTotal
                                                                  .toFormattedPrice(),
                                                        ),
                                                    valueColor: const Color(
                                                      0xFF334155,
                                                    ),
                                                  ),

                                                  if (ActiveOrderState
                                                      .instance
                                                      .taxEnable) ...[
                                                    const SizedBox(height: 12),
                                                    _buildInfoRow(
                                                      label: context.tr(
                                                        'order_status.tax',
                                                      ),
                                                      value: _formatWithoutCurrency(
                                                        ActiveOrderState
                                                                .instance
                                                                .displayTaxAmount ??
                                                            ActiveOrderState
                                                                .instance
                                                                .resolvedTaxAmount
                                                                .toFormattedPrice(),
                                                      ),
                                                      valueColor: const Color(
                                                        0xFF334155,
                                                      ),
                                                    ),
                                                  ],

                                                  if (ActiveOrderState
                                                      .instance
                                                      .hasAppliedCoupon) ...[
                                                    const SizedBox(height: 12),
                                                    OrderCouponDiscountSection(
                                                      couponName:
                                                          ActiveOrderState
                                                              .instance
                                                              .couponName,
                                                      discountAmount:
                                                          ActiveOrderState
                                                              .instance
                                                              .discountAmount,
                                                      displayDiscountAmount:
                                                          ActiveOrderState
                                                              .instance
                                                              .displayDiscountAmount,
                                                      shopCoupon:
                                                          ActiveOrderState
                                                              .instance
                                                              .shopCoupon,
                                                      showCurrencySymbol: false,
                                                    ),
                                                  ],
                                                  if (ActiveOrderState
                                                      .instance
                                                      .hasTransactionDiscount) ...[
                                                    const SizedBox(height: 12),
                                                    _buildInfoRow(
                                                      label: context.tr(
                                                        'order_status.transaction_discount',
                                                      ),
                                                      value:
                                                          '- ${_formatWithoutCurrency(ActiveOrderState.instance.displayTransactionDiscount ?? ActiveOrderState.instance.transactionDiscount.toFormattedPrice())}',
                                                      valueColor: const Color(
                                                        0xFFED3973,
                                                      ),
                                                    ),
                                                  ],

                                                  if (!ActiveOrderState
                                                      .instance
                                                      .isPickupFulfillment) ...[
                                                    const SizedBox(height: 12),
                                                    _buildDeliveryFeeRow(),
                                                  ],

                                                  const Padding(
                                                    padding:
                                                        EdgeInsets.symmetric(
                                                          vertical: 12,
                                                        ),
                                                    child: Divider(
                                                      height: 1,
                                                      thickness: 1,
                                                      color: Color(0xFFE2E8F0),
                                                    ),
                                                  ),

                                                  _buildInfoRow(
                                                    label: context.tr(
                                                      'cart.total',
                                                    ),
                                                    value:
                                                        _calculateTotalAmount
                                                            .toFormattedPrice(),
                                                    isGradientValue: true,
                                                    isBold: true,
                                                    fontSize: 16,
                                                  ),
                                                ],
                                              ),
                                            ),

                                            const SizedBox(height: 14),

                                            Row(
                                              mainAxisAlignment:
                                                  MainAxisAlignment.center,
                                              children: [
                                                const Icon(
                                                  Icons.info_outline,
                                                  size: 16,
                                                  color: Color(0xFF64748B),
                                                ),
                                                const SizedBox(width: 8),
                                                Flexible(
                                                  child: Text(
                                                    context.tr(
                                                      _waitStage >= 3
                                                          ? 'order_tracking.taking_longer'
                                                          : 'order_tracking.usually_takes',
                                                    ),
                                                    style: AppFonts.poppins(
                                                      fontSize: 12.5,
                                                      fontWeight:
                                                          FontWeight.w500,
                                                      color: const Color(
                                                        0xFF64748B,
                                                      ),
                                                    ),
                                                    maxLines: 2,
                                                    overflow:
                                                        TextOverflow.ellipsis,
                                                  ),
                                                ),
                                              ],
                                            ),

                                            const SizedBox(height: 14),

                                            Center(
                                              child: TextButton(
                                                onPressed: _showCancelConfirm,
                                                style: TextButton.styleFrom(
                                                  foregroundColor: const Color(
                                                    0xFF94A3B8,
                                                  ),
                                                  padding:
                                                      const EdgeInsets.symmetric(
                                                        horizontal: 18,
                                                        vertical: 8,
                                                      ),
                                                ),
                                                child: Text(
                                                  context.tr(
                                                    'order_tracking.cancel_order',
                                                  ),
                                                  style: AppFonts.poppins(
                                                    fontSize: 13,
                                                    fontWeight: FontWeight.w500,
                                                    color: const Color(
                                                      0xFF94A3B8,
                                                    ),
                                                  ),
                                                ),
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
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
        ],
      ),
    ));
  }



  int? get _currentOrderId {
    final orderIdStr = ActiveOrderState.instance.orderId?.replaceAll('#', '');
    final orderId = int.tryParse(orderIdStr ?? '');
    return (orderId != null && orderId > 0) ? orderId : null;
  }

  Future<void> _makeCall(String? phone) async {
    final state = ActiveOrderState.instance;
    final shopId = int.tryParse(state.shopId ?? '');
    
    if (shopId != null && shopId > 0) {
      final shopName = state.displayShopName.isNotEmpty ? state.displayShopName : widget.store.name;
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
          context.tr('order_status.could_not_call'),
          gradient: AppColors.primaryGradient,
          icon: Icons.phone_missed_rounded,
        );
      }
      return;
    }

    final number = phone?.trim() ?? '';
    if (number.isEmpty || number == '-') {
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
    final uri = Uri(scheme: 'tel', path: number);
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

  Future<void> _openChat({
    required String? name,
    required String subtitle,
    String? avatarUrl,
  }) async {
    final orderId = _currentOrderId;
    if (orderId == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.tr('chat.order_unavailable'))),
      );
      return;
    }

    ChatUnreadController.instance.clear(orderId);

    _pauseAdVideo();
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
    _resumeAdVideo();
  }

  Widget _buildInfoRow({
    required String label,
    required String value,
    Color? valueColor,
    bool isGradientValue = false,
    bool isBold = false,
    double fontSize = 14,
  }) {
    final weight = isBold ? FontWeight.w700 : FontWeight.w600;
    final labelWeight = isBold ? FontWeight.w600 : FontWeight.w400;
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Text(
          label,
          style: AppFonts.poppins(
            fontSize: fontSize,
            fontWeight: labelWeight,
            color: isBold ? const Color(0xFF0F172A) : Colors.black87,
          ),
        ),
        if (isGradientValue)
          GradientText(
            value,
            style: AppFonts.poppins(
              fontSize: fontSize,
              fontWeight: weight,
              color: Colors.white,
            ),
          )
        else
          Text(
            value,
            style: AppFonts.poppins(
              fontSize: fontSize,
              fontWeight: weight,
              color: valueColor ?? (isBold ? const Color(0xFF0F172A) : Colors.black),
            ),
          ),
      ],
    );
  }

  double get _effectiveDeliveryFee {
    final state = ActiveOrderState.instance;
    if (state.isFreeDelivery ||
        state.isPickupFulfillment ||
        (state.displayDeliveryFee?.toUpperCase() == 'FREE')) {
      return 0.0;
    }
    final isVerifiedShop = state.isVerified ||
        (widget.restaurant?.isVerified ?? widget.store.isVerified);
    final fee = _deliveryFee ?? widget.deliveryFee ?? state.deliveryFee;
    if (fee != null && fee > 0) return fee;

    if (!isVerifiedShop) {
      return 0.0;
    }

    final km = state.routeDistanceKm ?? 0.0;
    if (km > 0.0) {
      return DeliveryFeeEstimate.midFee(km) + 10;
    }
    return 0.0;
  }

  String _getEstimatedDeliveryFeeText() {
    final state = ActiveOrderState.instance;
    if (state.isFreeDelivery ||
        (state.displayDeliveryFee?.toUpperCase() == 'FREE')) {
      return 'FREE';
    }
    final isVerifiedShop = state.isVerified ||
        (widget.restaurant?.isVerified ?? widget.store.isVerified);
    final fee = _effectiveDeliveryFee;
    if (fee <= 0) {
      if (!isVerifiedShop && !state.isPickupFulfillment) {
        final km = state.routeDistanceKm ?? 0.0;
        if (km > 0.0) {
          return DeliveryFeeEstimate.rangeLabel(km);
        }
      }
      if (state.displayDeliveryFee != null &&
          state.displayDeliveryFee!.isNotEmpty &&
          !state.displayDeliveryFee!.contains('-')) {
        return state.displayDeliveryFee!;
      }
      return 0.0.toFormattedPrice();
    }
    return fee.toFormattedPrice();
  }

  double get _calculateTotalAmount {
    final state = ActiveOrderState.instance;
    final delivery = _effectiveDeliveryFee;

    double? adjustedTotalAmount = state.totalAmount;
    if (delivery > 0 && adjustedTotalAmount != null) {
      final payNowWithoutDelivery =
          state.resolvedPayNowTotal(fallbackDeliveryFee: 0);
      if ((adjustedTotalAmount - payNowWithoutDelivery).abs() < 0.01) {
        adjustedTotalAmount += delivery;
      }
    }

    return adjustedTotalAmount ??
        state.resolvedGrandTotal(fallbackDeliveryFee: delivery);
  }

  String _formatWithoutCurrency(String? raw) {
    if (raw == null || raw.isEmpty) return '0.00';
    final trimmed = raw.trim();
    if (trimmed.toUpperCase() == 'FREE') return trimmed;
    return trimmed.replaceAll('฿', '').replaceAll('THB', '').trim();
  }

  Widget _buildDeliveryFeeRow() {
    final state = ActiveOrderState.instance;
    final isPickup = state.isPickupFulfillment;
    final feeValue = _getEstimatedDeliveryFeeText();

    return _buildInfoRow(
      label: isPickup
          ? context.tr('order_status.pickup_fee')
          : context.tr('order_status.delivery_fee'),
      value: _formatWithoutCurrency(feeValue),
      valueColor: const Color(0xFF334155),
    );
  }

  String get _stageTitleKey {
    switch (_waitStage) {
      case 0:
        return 'order_tracking.stage_0_title';
      case 1:
        return 'order_tracking.stage_1_title';
      case 2:
        return 'order_tracking.stage_2_title';
      default:
        return 'order_tracking.stage_3_title';
    }
  }

  String get _stageSubtitleKey {
    switch (_waitStage) {
      case 0:
        return 'order_tracking.stage_0_sub';
      case 1:
        return 'order_tracking.stage_1_sub';
      case 2:
        return 'order_tracking.stage_2_sub';
      default:
        return 'order_tracking.stage_3_sub';
    }
  }

  String get _livePillKey {
    if (_waitStage == 0) return 'order_tracking.live_pill_sent';
    if (_waitStage <= 2) return 'order_tracking.live_pill_reviewing';
    return 'order_tracking.live_pill_holding';
  }

  String? _buildRouteEtaText(BuildContext context) {
    final state = ActiveOrderState.instance;
    if (state.isPickupFulfillment) {
      return context.tr('order_tracking.pickup_order');
    }
    final km = state.routeDistanceKm;
    final mins = state.routeDurationMins;
    final parts = <String>[];
    if (km != null && km > 0) {
      parts.add(
        context.trArgs('order_tracking.km_away', {'km': km.toStringAsFixed(1)}),
      );
    }
    if (mins != null && mins > 0) {
      parts.add(
        context.trArgs('order_tracking.est_delivery_mins', {'mins': '$mins'}),
      );
    }
    return parts.isEmpty ? null : parts.join(' · ');
  }

  Widget _buildSheetActionStrip(BuildContext context) {
    final state = ActiveOrderState.instance;
    return Row(
      children: [
        Expanded(
          child: ChatUnreadBadge(
            orderId: _currentOrderId,
            child: GestureDetector(
              onTap: () {
                _openChat(
                  name: state.restaurantName ?? widget.store.name,
                  subtitle: context.tr('common.restaurant'),
                  avatarUrl: state.logoPath,
                );
              },
              child: Container(
                height: 40,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                decoration: BoxDecoration(
                  color: const Color(0xFFF8FAFC),
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: const Color(0xFFE2E8F0)),
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    const Icon(
                      PhosphorIcons.chatCircleTextFill,
                      color: Color(0xFF1E293B),
                      size: 17,
                    ),
                    const SizedBox(width: 7),
                    Flexible(
                      child: Text(
                        context.tr('order_confirm.chat'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppFonts.poppins(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: const Color(0xFF334155),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        const SizedBox(width: 8),
        GestureDetector(
          onTap: () => _makeCall(state.shopPhone),
          child: Container(
            height: 40,
            width: 40,
            decoration: BoxDecoration(
              color: const Color(0xFFF8FAFC),
              shape: BoxShape.circle,
              border: Border.all(color: const Color(0xFFE2E8F0)),
            ),
            child: const Icon(
              PhosphorIcons.phoneFill,
              color: Color(0xFF1E293B),
              size: 18,
            ),
          ),
        ),
        if (_showAdScreen) ...[
          const SizedBox(width: 8),
          GestureDetector(
            onTap: () {
              HapticFeedback.lightImpact();
              FoodScrambleGameSheet.show(context);
            },
            child: Container(
              height: 40,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              decoration: BoxDecoration(
                gradient: AppColors.primaryGradient,
                borderRadius: BorderRadius.circular(20),
                boxShadow: [
                  BoxShadow(
                    color: AppColors.primary.withValues(alpha: 0.25),
                    blurRadius: 8,
                    offset: const Offset(0, 2),
                  ),
                ],
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(
                    PhosphorIcons.gameControllerFill,
                    color: Colors.white,
                    size: 16,
                  ),
                  const SizedBox(width: 6),
                  Text(
                    context.tr('food_game.play_btn'),
                    style: AppFonts.poppins(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: Colors.white,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildPostAdBackground() {
    final bgUrl = _restaurantLogoUrl;
    final centerUrl = _menuItemImages.isNotEmpty 
        ? _menuItemImages[_currentMenuItemImageIndex % _menuItemImages.length]
        : _restaurantLogoUrl;

    return Container(
      color: Colors.black,
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (bgUrl != null && bgUrl.isNotEmpty)
            CachedNetworkImage(
              imageUrl: bgUrl,
              fit: BoxFit.cover,
            )
          else
            Container(color: const Color(0xFF1E293B)),
          
          BackdropFilter(
            filter: ui.ImageFilter.blur(sigmaX: 25, sigmaY: 25),
            child: Container(color: Colors.black.withValues(alpha: 0.5)),
          ),
          
          if (centerUrl != null && centerUrl.isNotEmpty)
            Align(
              alignment: const Alignment(0, -0.65), // moved up to avoid bottom sheet
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Stack(
                    alignment: Alignment.center,
                    children: [
                      // Radar wave animation
                      AnimatedBuilder(
                        animation: _radarAnimController,
                        builder: (context, child) {
                          return Stack(
                            alignment: Alignment.center,
                            children: List.generate(3, (index) {
                              final delay = index * 0.33;
                              double progress = (_radarAnimController.value + delay) % 1.0;
                              return Opacity(
                                opacity: (1.0 - progress).clamp(0.0, 1.0),
                                child: Transform.scale(
                                  scale: 1.0 + (progress * 1.5),
                                  child: Container(
                                    width: 180,
                                    height: 180,
                                    decoration: BoxDecoration(
                                      shape: BoxShape.circle,
                                      border: Border.all(
                                        color: AppColors.primary.withValues(alpha: (1.0 - progress) * 0.5),
                                        width: 2 + (1.0 - progress) * 2,
                                      ),
                                      color: AppColors.primary.withValues(alpha: (1.0 - progress) * 0.15),
                                      boxShadow: [
                                        BoxShadow(
                                          color: AppColors.primary.withValues(alpha: (1.0 - progress) * 0.4),
                                          blurRadius: 40 * progress,
                                          spreadRadius: 10 * progress,
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              );
                            }),
                          );
                        },
                      ),
                      
                      Container(
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(32),
                          boxShadow: [
                            BoxShadow(
                              color: Colors.black.withValues(alpha: 0.3),
                              blurRadius: 15,
                              offset: const Offset(0, 10),
                            ),
                          ],
                        ),
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(32),
                          child: AnimatedSwitcher(
                            duration: const Duration(milliseconds: 600),
                            child: CachedNetworkImage(memCacheWidth: 540, 
                              key: ValueKey(centerUrl),
                              imageUrl: centerUrl,
                              width: 180,
                              height: 180,
                              fit: BoxFit.cover,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 24),
                    child: VerifiedRestaurantNameRow(
                      name: _restaurantName,
                      isVerified: widget.restaurant?.isVerified ??
                          ActiveOrderState.instance.isVerified,
                      centered: true,
                      style: AppFonts.poppins(
                        color: Colors.white,
                        fontSize: 20,
                        fontWeight: FontWeight.bold,
                        shadows: [
                          Shadow(
                            color: Colors.black.withValues(alpha: 0.5),
                            offset: const Offset(0, 2),
                            blurRadius: 4,
                          ),
                        ],
                      ),
                      badgeSize: MyTogetherVerifiedBadge.detailSize,
                      maxLines: 2,
                    ),
                  ),
                  const SizedBox(height: 10),
                  AnimatedSwitcher(
                    duration: const Duration(milliseconds: 350),
                    child: Container(
                      key: ValueKey('hero_pill_$_waitStage'),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 7,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.42),
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(
                          color: Colors.white.withValues(alpha: 0.22),
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            width: 8,
                            height: 8,
                            decoration: const BoxDecoration(
                              shape: BoxShape.circle,
                              color: Color(0xFF34D399),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            context.tr(_livePillKey),
                            style: AppFonts.poppins(
                              color: Colors.white,
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  if (_buildRouteEtaText(context) != null) ...[
                    const SizedBox(height: 8),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          ActiveOrderState.instance.isPickupFulfillment
                              ? PhosphorIcons.storefront
                              : PhosphorIcons.mapPinFill,
                          color: Colors.white.withValues(alpha: 0.85),
                          size: 14,
                        ),
                        const SizedBox(width: 5),
                        Text(
                          _buildRouteEtaText(context)!,
                          style: AppFonts.poppins(
                            color: Colors.white.withValues(alpha: 0.9),
                            fontSize: 12.5,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildShopImageBackground() {
    if (_adSlides.isEmpty) {
      return Container(
        color: const Color(0xFF1E293B),
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (_restaurantLogoUrl != null) ...[
                CircleAvatar(
                  radius: 28,
                  backgroundImage: CachedNetworkImageProvider(
                    _restaurantLogoUrl!,
                  ),
                  backgroundColor: Colors.white,
                ),
                const SizedBox(height: 12),
              ],
              Image.asset(
                'assets/images/pickup_bag.png',
                height: 120,
                fit: BoxFit.contain,
              ),
              const SizedBox(height: 12),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 32),
                child: VerifiedRestaurantNameRow(
                  name: _restaurantName,
                  isVerified: widget.restaurant?.isVerified ??
                      ActiveOrderState.instance.isVerified,
                  centered: true,
                  style: AppFonts.poppins(
                    color: Colors.white,
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                  ),
                  badgeSize: MyTogetherVerifiedBadge.cardSize,
                ),
              ),
            ],
          ),
        ),
      );
    }

    final topSafe = MediaQuery.of(context).padding.top;
    final slideCount = _adSlides.length;
    final activeIndex = _currentImageIndex % slideCount;
    final activeSlide = _adSlides[activeIndex];
    final adVideo = _adVideo;
    final videoSize = adVideo?.value.size;

    return Container(
      color: Colors.black,
      child: Stack(
        fit: StackFit.expand,
        children: [
          // Full-bleed ad slideshow (Grab-style, no radar / no inset card)
          ..._adSlides.asMap().entries.map((entry) {
            final isActive = entry.key == activeIndex;
            final imageUrl = entry.value.imageUrl;
            return AnimatedOpacity(
              opacity: isActive ? 1.0 : 0.0,
              duration: const Duration(milliseconds: 600),
              curve: Curves.easeInOut,
              child: imageUrl.isEmpty
                  ? const ColoredBox(color: Colors.black)
                  : CachedNetworkImage(memCacheWidth: 1080, 
                      imageUrl: imageUrl,
                      fit: BoxFit.cover,
                      width: double.infinity,
                      height: double.infinity,
                    ),
            );
          }),
          if (_adVideoReady &&
              adVideo != null &&
              videoSize != null &&
              activeSlide.hasVideo &&
              adVideo.value.isInitialized &&
              videoSize.width > 0 &&
              videoSize.height > 0)
            Positioned.fill(
              child: IgnorePointer(
                child: ClipRect(
                  child: FittedBox(
                    fit: BoxFit.cover,
                    child: SizedBox(
                      width: videoSize.width,
                      height: videoSize.height,
                      child: VideoPlayer(adVideo),
                    ),
                  ),
                ),
              ),
            ),

          // Soft top scrim for controls readability
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            height: topSafe + 56,
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Colors.black.withValues(alpha: 0.45),
                    Colors.transparent,
                  ],
                ),
              ),
            ),
          ),

          // Soft bottom fade into the sheet (only for static image slides)
          if (!activeSlide.hasVideo)
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              height: 72,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      Colors.transparent,
                      Colors.black.withValues(alpha: 0.25),
                    ],
                  ),
                ),
              ),
            ),

          // Slideshow progress segments (Grab-style story bars)
          if (slideCount > 1)
            Positioned(
              top: topSafe + 8,
              left: 16,
              right: 64,
              child: Row(
                children: List.generate(slideCount, (i) {
                  final filled = i < activeIndex;
                  final current = i == activeIndex;
                  return Expanded(
                    child: Container(
                      margin: EdgeInsets.only(
                        right: i == slideCount - 1 ? 0 : 4,
                      ),
                      height: 3,
                      decoration: BoxDecoration(
                        color: filled || current
                            ? Colors.white
                            : Colors.white.withValues(alpha: 0.35),
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  );
                }),
              ),
            ),

          // Restaurant chip over the ad (bottom-left of media) (only for static image slides)
          if (!activeSlide.hasVideo)
            Positioned(
              left: 16,
              bottom: 36,
              right: 16,
              child: Row(
                children: [
                  if (_restaurantLogoUrl != null) ...[
                    CircleAvatar(
                      radius: 14,
                      backgroundImage: CachedNetworkImageProvider(
                        _restaurantLogoUrl!,
                      ),
                      backgroundColor: Colors.white,
                    ),
                    const SizedBox(width: 8),
                  ],
                  Flexible(
                    child: VerifiedRestaurantNameRow(
                      name: _restaurantName,
                      isVerified: widget.restaurant?.isVerified ??
                          ActiveOrderState.instance.isVerified,
                      style: AppFonts.poppins(
                        color: Colors.white,
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        shadows: [
                          Shadow(
                            color: Colors.black.withValues(alpha: 0.55),
                            blurRadius: 6,
                          ),
                        ],
                      ),
                      badgeSize: MyTogetherVerifiedBadge.cardSize,
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  void _showCancelConfirm() {
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (_) => StatefulBuilder(
        builder: (context, setModalState) => Container(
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
              const SizedBox(height: 20),
              Text(
                context.tr('order_tracking.cancel_title'),
                style: AppFonts.poppins(
                  fontSize: 18,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                context.trArgs(
                  'order_tracking.cancel_confirm_queue',
                  {'shop': _restaurantName},
                ),
                style: AppFonts.poppins(
                  fontSize: 13.5,
                  height: 1.5,
                  color: const Color(0xFF475569),
                ),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 16),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 12,
                ),
                decoration: BoxDecoration(
                  color: const Color(0xFFF8FAFC),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: const Color(0xFFE2E8F0)),
                ),
                child: Column(
                  children: [
                    Text(
                      context.tr('order_tracking.check_with_shop_hint'),
                      style: AppFonts.poppins(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: const Color(0xFF334155),
                      ),
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: () {
                              Navigator.pop(context);
                              final state = ActiveOrderState.instance;
                              _openChat(
                                name: state.restaurantName ?? widget.store.name,
                                subtitle: this.context.tr('common.restaurant'),
                                avatarUrl: state.logoPath,
                              );
                            },
                            icon: const Icon(
                              PhosphorIcons.chatCircleTextFill,
                              size: 16,
                              color: Color(0xFF1E293B),
                            ),
                            label: Text(
                              context.tr('order_confirm.chat'),
                              style: AppFonts.poppins(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                                color: const Color(0xFF1E293B),
                              ),
                            ),
                            style: OutlinedButton.styleFrom(
                              backgroundColor: Colors.white,
                              side: const BorderSide(color: Color(0xFFE2E8F0)),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(10),
                              ),
                              padding: const EdgeInsets.symmetric(vertical: 10),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: () {
                              Navigator.pop(context);
                              _makeCall(ActiveOrderState.instance.shopPhone);
                            },
                            icon: const Icon(
                              PhosphorIcons.phoneFill,
                              size: 16,
                              color: Color(0xFF1E293B),
                            ),
                            label: Text(
                              context.tr('order_tracking.call_shop'),
                              style: AppFonts.poppins(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                                color: const Color(0xFF1E293B),
                              ),
                            ),
                            style: OutlinedButton.styleFrom(
                              backgroundColor: Colors.white,
                              side: const BorderSide(color: Color(0xFFE2E8F0)),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(10),
                              ),
                              padding: const EdgeInsets.symmetric(vertical: 10),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 20),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: _isCancelling
                          ? null
                          : () async {
                              setState(() => _isCancelling = true);
                              setModalState(() {});

                              Future.delayed(
                                const Duration(milliseconds: 500),
                                () {
                                  if (mounted && _isCancelling) {
                                    setState(() => _showCancelLoading = true);
                                    setModalState(() {});
                                  }
                                },
                              );

                              try {
                                final success = await ActiveOrderState.instance
                                    .cancelActiveOrder();

                                if (!success) {
                                  if (mounted) {
                                    AppDialog.showToast(
                                      this.context,
                                      this.context.tr('payment.cancel_failed'),
                                      isError: true,
                                    );
                                  }
                                  return;
                                }

                                CartManager.instance.removeStore(
                                  widget.store.nameKey,
                                );

                                if (context.mounted) Navigator.pop(context);
                                if (context.mounted) {
                                  Navigator.popUntil(
                                    context,
                                    (route) => route.isFirst,
                                  );
                                }
                              } finally {
                                if (mounted) {
                                  setState(() {
                                    _isCancelling = false;
                                    _showCancelLoading = false;
                                  });
                                  setModalState(() {});
                                }
                              }
                            },
                      style: OutlinedButton.styleFrom(
                        side: const BorderSide(color: Color(0xFFE2E8F0)),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                        padding: const EdgeInsets.symmetric(vertical: 14),
                      ),
                      child: _showCancelLoading
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Color(0xFF64748B),
                              ),
                            )
                          : Text(
                              context.tr('order_tracking.cancel_order'),
                              style: AppFonts.poppins(
                                fontWeight: FontWeight.w600,
                                color: const Color(0xFF64748B),
                              ),
                            ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: PrimaryGradientButton(
                      onPressed: _isCancelling
                          ? null
                          : () => Navigator.pop(context),
                      child: Text(
                        context.tr('order_tracking.keep_order'),
                        style: AppFonts.poppins(
                          fontWeight: FontWeight.w700,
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
}
