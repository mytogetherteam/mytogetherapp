import 'package:flutter/foundation.dart';
import 'dart:ui';
import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:mytogetherapp/core/localization/app_translations.dart';
import 'package:mytogetherapp/core/localization/locale_controller.dart';
import 'package:flutter/services.dart';
import '../../../cart/data/cart_manager.dart';
import '../../../cart/data/models/cart_dto.dart';
import '../../../../core/utils/price_formatter.dart';
import '../../../../core/utils/delivery_fee_estimate.dart';
import '../../../cart/presentation/screens/order_summary_page.dart';
import 'package:mytogetherapp/core/theme/app_fonts.dart';
import 'package:phosphoricons_flutter/phosphoricons_flutter.dart';
import 'package:share_plus/share_plus.dart';
import 'package:cached_network_image/cached_network_image.dart';
import '../widgets/image_skeleton_loader.dart';
import '../../data/repositories/restaurant_repository.dart';
import '../../share_links.dart';
import '../../../wishlist/data/repositories/wishlist_repository.dart';
import '../../../wishlist/presentation/screens/wishlist_page.dart';
import '../../data/ordered_before_store.dart';
import '../../../food/data/order_again.dart';
import '../../data/restaurant_data.dart';
import '../widgets/last_order_strip.dart';
import 'menu_detail_page.dart';
import '../../data/models/menu_item_dto.dart';
import '../../data/models/menu_category_dto.dart';
import '../../../auth/data/repositories/user_location_repository.dart';
import '../../../../core/network/media_url.dart';
import '../../../../core/network/websocket_service.dart';
import '../../../../core/auth/guest_auth_guard.dart';
import 'restaurant_overview_page.dart';
import 'restaurant_reviews_page.dart';
import '../../../coupons/presentation/widgets/shop_promotions_sheet.dart';
import '../../../../core/auth/auth_service.dart';
import '../../../cart/data/coupon_service.dart';
import '../../../../app.dart';
import '../../../../core/presentation/widgets/app_dialog.dart';
import '../../../../core/theme/app_colors.dart';
import '../widgets/food_menu_item_card.dart';
import '../widgets/order_unavailability_ui.dart';
import '../widgets/restaurant_open_status.dart';
import '../widgets/my_together_verified_badge.dart';
import '../../data/restaurant_order_availability.dart';
import '../../data/shop_order_state_cache.dart';
import '../../data/flash_items_cache.dart';
import '../widgets/flash_highlight_widgets.dart';
import '../../data/models/shop_feed_item_dto.dart';
import '../../../../core/presentation/utils/pagination_scroll.dart';
import '../../../../core/presentation/widgets/pagination_list_footer.dart';
import '../../../cart/data/active_order_state.dart';
import '../../../cart/presentation/widgets/active_order_bar.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../../../core/presentation/widgets/full_screen_image_viewer.dart';
import '../widgets/shop_myday_list_section.dart';

class RestaurantDetailPage extends StatefulWidget {
  final String id;
  final String? name;
  final String? category;
  final double? rating;
  final int? reviewCount;
  final String? distance;
  final String? imagePath;
  final String? logoPath;
  final String? deliveryTime;
  final String? status;
  final double? latitude;
  final double? longitude;
  final List<MenuItemDto> popularDishes;
  final List<MenuItemDto> recommendations;
  final List<MenuItemDto> hotDeals;
  final String? targetMenuItemId;
  final bool? isFavorite;

  const RestaurantDetailPage({
    super.key,
    required this.id,
    this.name,
    this.category,
    this.rating,
    this.reviewCount,
    this.distance,
    this.imagePath,
    this.logoPath,
    this.deliveryTime,
    this.status,
    this.latitude,
    this.longitude,
    this.popularDishes = const [],
    this.recommendations = const [],
    this.hotDeals = const [],
    this.targetMenuItemId,
    this.isFavorite,
  });

  @override
  State<RestaurantDetailPage> createState() => _RestaurantDetailPageState();
}

class _RestaurantDetailPageState extends State<RestaurantDetailPage>
    with TickerProviderStateMixin, RouteAware {
  final ScrollController _scrollController = ScrollController();
  late AnimationController _basketAnimationController;
  late Animation<Offset> _basketSlideAnimation;
  late AnimationController _promoAnimationController;
  bool _showBasket = false;
  bool _isScrolled = false;
  bool _isFavorite = false;
  StreamSubscription? _menuUpdateSubscription;
  StreamSubscription? _shopProfileUpdateSubscription;
  late final VoidCallback _wsReconnectListener;
  bool _wsReady = false;
  Timer? _refreshDebounce;
  Timer? _hoursRefreshTimer;
  bool _hasShownUnavailableSheet = false;
  late final VoidCallback _orderStateListener;

  Restaurant? _currentRestaurant;

  // ── Pagination State ───────────────────────────────────────────────────
  final List<ShopFeedItemDto> _menuItems = [];
  // Shop menu categories (GET /api/user/menu-categories) used to group the menu
  // into ordered sections. Empty until loaded / for guests.
  List<MenuCategoryDto> _categories = [];
  /// Next 0-based page index per category when using per-category fetches.
  final Map<int, int> _categoryPage = {};
  final Map<int, bool> _categoryHasMore = {};
  int _shopWidePage = 0;
  bool _shopWideHasMore = true;
  bool _usingShopWideFallback = false;
  bool _hasMoreMenu = true;
  bool _isMenuLoading = false;
  bool _isSilentMenuRefreshing = false;
  bool _menuLoadFailed = false;
  int _menuFetchToken = 0;
  static const int _pageSize = 20;
  static const int _categoryBatchSize = 4;
  final Map<int, bool> _localFavorites = {};
  List<LastOrderDish> _lastOrder = const [];
  Set<int>? _orderableLastOrderIds;
  bool _addingAllLastOrder = false;
  int? _addingLastOrderIndex;
  final GlobalKey _targetMenuKey = GlobalKey();
  int _promotionCount = 0;
  bool _hasScrolledToTarget = false;
  String? _targetMenuItemId;

  @override
  void initState() {
    super.initState();
    SystemChrome.setSystemUIOverlayStyle(
      const SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: Brightness.light,
        statusBarBrightness: Brightness.dark,
      ),
    );
    _targetMenuItemId = widget.targetMenuItemId;
    _scrollController.addListener(_onScroll);
    _loadPastChoices();

    // Sync cart with backend to show correct basket bar
    CartManager.instance.syncWithApi();

    // Initialize basket animation
    _basketAnimationController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 600),
    );

    _basketSlideAnimation =
        Tween<Offset>(
          begin: const Offset(0, 1), // Start from below the screen
          end: Offset.zero, // End at original position
        ).animate(
          CurvedAnimation(
            parent: _basketAnimationController,
            curve: Curves.easeOutBack, // Floating and bounce effect
          ),
        );

    _promoAnimationController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2500),
    )..repeat();

    // Seed UI immediately from constructor data
    _isFavorite = widget.isFavorite ?? false;
    _currentRestaurant = Restaurant(
      id: widget.id,
      name: widget.name ?? LocaleController.instance.tr('restaurant.loading'),
      category: widget.category ?? '',
      rating: widget.rating ?? 0.0,
      reviewCount: widget.reviewCount ?? 0,
      distance: widget.distance ?? '',
      imagePath: widget.imagePath ?? '',
      logoPath: widget.logoPath ?? '',
      deliveryTime: widget.deliveryTime ?? '',
      status: widget.status ?? '',
      latitude: widget.latitude,
      longitude: widget.longitude,
      isFavorite: _isFavorite,
    );

    final shopId = int.tryParse(widget.id) ?? 0;
    OrderedBeforeStore.instance.ensureLoaded();
    FlashItemsCache.instance.addListener(_onFlashCacheChanged);
    FlashItemsCache.instance.ensureLoaded();

    // Keep the favorite heart in sync with the global wishlist source of truth
    // so it always matches the cards/wishlist tab, regardless of where the
    // user last toggled it.
    WishlistRepository.instance.addListener(_onWishlistChanged);
    _primeFavoriteFromWishlist(shopId);

    if (shopId > 0) {
      ActiveOrderState.instance.setCurrentShopId(shopId);
      WebSocketService().connect();
      _fetchPromotionCount(shopId);
      _loadInitialMenu(fromInitState: true);
    }

    // Also refresh the shop detail header (name, logo, rating etc.)
    Future(() async {
      try {
        final coords =
            await UserLocationRepository.instance.resolveActiveCoordinates();
        final restaurant = await RestaurantRepository.instance.getShopById(
          shopId,
          lat: coords.lat,
          lon: coords.lon,
        );
        if (mounted) {
          setState(() {
            // Preserve the distance/delivery-time we were seeded with (from the
            // card the user tapped) when the freshly-fetched shop comes back
            // without a usable value, so the header doesn't regress to "0.0 km".
            final seededDistance = _currentRestaurant?.distance ?? '';
            final seededDeliveryTime = _currentRestaurant?.deliveryTime ?? '';
            _currentRestaurant = restaurant.copyWith(
              distance:
                  (restaurant.distance == '0.0 km' ||
                      restaurant.distance.isEmpty)
                  ? seededDistance
                  : restaurant.distance,
              deliveryTime:
                  (restaurant.deliveryTime == '20-30 mins' ||
                      restaurant.deliveryTime.isEmpty)
                  ? seededDeliveryTime
                  : restaurant.deliveryTime,
            );
            // The wishlist is the source of truth for the favorite heart. The
            // public shop-detail endpoint has no auth context and returns
            // isFavorite: false, so only trust it when the wishlist isn't primed.
            final repo = WishlistRepository.instance;
            _isFavorite = repo.isPrimed
                ? repo.isShopSaved(shopId)
                : restaurant.isFavorite;
          });
          _maybeShowUnavailableSheet();
        }
      } catch (e) {
        if (kDebugMode) debugPrint('restaurant_detail_page.dart: ignored error: $e');
      }
    });

    // Catch up after a dropped connection (e.g. mobile background).
    _wsReconnectListener = () {
      if (!mounted || !WebSocketService().connectionStatus.value) return;
      if (!_wsReady) {
        _wsReady = true;
        return;
      }
      _scheduleRefresh(silent: true);
    };
    WebSocketService().connectionStatus.addListener(_wsReconnectListener);

    // Listen for real-time menu updates
    _menuUpdateSubscription = WebSocketService().menuUpdates.listen((event) {
      final updatedShopId = event['shopId']?.toString();
      if (updatedShopId == widget.id && mounted) {
        _scheduleRefresh(silent: true);
      }
    });

    // Listen for real-time shop-profile updates (open/closed, delivery state).
    _shopProfileUpdateSubscription = WebSocketService().shopProfileUpdates.listen((
      event,
    ) {
      final updatedShopId = event['shopId']?.toString();
      if (updatedShopId == widget.id && mounted) {
        setState(() {
          if (_currentRestaurant != null) {
            var updated = _currentRestaurant!;
            if (event.containsKey('deliveryEnabled')) {
              updated = updated.copyWith(
                deliveryEnabled: event['deliveryEnabled'] == true,
              );
            }
            if (event.containsKey('isOpen')) {
              updated = updated.copyWith(
                status: event['isOpen'] == true ? 'Open' : 'Closed',
              );
            }
            _currentRestaurant = updated;
            ShopOrderStateCache.instance.remember(updated);
          }
        });
        _scheduleRefresh(silent: true);
      }
    });

    ShopOrderStateCache.instance.ensureListening();
    _orderStateListener = () {
      if (!mounted || _currentRestaurant == null) return;
      final shopId = int.tryParse(widget.id);
      if (shopId == null) return;
      final availability =
          ShopOrderStateCache.instance.availabilityForShopIdOrDefault(
        shopId,
        deliveryEnabled: _currentRestaurant!.deliveryEnabled,
        operatingHours: _currentRestaurant!.operatingHours,
        status: _currentRestaurant!.status,
      );
      setState(() {
        _currentRestaurant = _currentRestaurant!.copyWith(
          deliveryEnabled: availability.deliveryEnabled,
          status: availability.statusFallback,
        );
      });
    };
    ShopOrderStateCache.instance.addListener(_orderStateListener);
    _hoursRefreshTimer = Timer.periodic(const Duration(minutes: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  Future<void> _fetchPromotionCount(int shopId) async {
    if (!AuthService().isLoggedIn) return;
    try {
      final coupons = await CouponService.instance.fetchByShop(shopId);
      if (mounted) {
        setState(() => _promotionCount = coupons.length);
      }
    } catch (e) {
      if (kDebugMode) debugPrint('restaurant_detail_page.dart: ignored error: $e');
    }
  }

  void _maybeShowUnavailableSheet() {
    final restaurant = _currentRestaurant;
    if (restaurant == null || !mounted) return;
    final availability = RestaurantOrderAvailability.of(restaurant);
    OrderUnavailableBottomSheet.showIfNeeded(
      context,
      availability: availability,
      shopId: int.tryParse(widget.id),
      alreadyShown: () => _hasShownUnavailableSheet,
      markShown: () => _hasShownUnavailableSheet = true,
    );
  }

  RestaurantOrderAvailability? get _orderAvailability {
    final restaurant = _currentRestaurant;
    if (restaurant == null) return null;
    return RestaurantOrderAvailability.of(restaurant);
  }

  /// Coalesce bursty WS/reconnect events into a single refresh.
  void _scheduleRefresh({bool silent = false}) {
    _refreshDebounce?.cancel();
    _refreshDebounce = Timer(const Duration(seconds: 2), () {
      if (mounted) _handleRefresh(silent: silent);
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (route is PageRoute) {
      App.routeObserver.subscribe(this, route);
    }
  }

  Future<void> _handleRefresh({bool silent = false}) async {
    final shopId = int.tryParse(widget.id);
    if (shopId != null && shopId > 0) {
      if (!silent) {
        if (mounted) {
          setState(() {
            _targetMenuItemId = null; // Clear deep-linked highlight
          });
        }
        await _loadInitialMenu(silent: false);
      } else {
        try {
          await _loadInitialMenu(silent: true);
        } catch (e) {
          if (kDebugMode) debugPrint('restaurant_detail_page.dart: ignored error: $e');
        }
      }

      // Also re-fetch the shop detail itself
      try {
        final coords =
            await UserLocationRepository.instance.resolveActiveCoordinates();
        final updatedRestaurant = await RestaurantRepository.instance.getShopById(
          shopId,
          lat: coords.lat,
          lon: coords.lon,
        );
        if (mounted) {
          setState(() {
            final oldDistance = _currentRestaurant?.distance ?? '';
            final oldDeliveryTime = _currentRestaurant?.deliveryTime ?? '';

            _currentRestaurant = updatedRestaurant.copyWith(
              distance:
                  (updatedRestaurant.distance == '0.0 km' ||
                      updatedRestaurant.distance.isEmpty)
                  ? oldDistance
                  : updatedRestaurant.distance,
              deliveryTime:
                  (updatedRestaurant.deliveryTime == '20-30 mins' ||
                      updatedRestaurant.deliveryTime.isEmpty)
                  ? oldDeliveryTime
                  : updatedRestaurant.deliveryTime,
            );
          });
        }
      } catch (e) {
        if (kDebugMode) debugPrint('restaurant_detail_page.dart: ignored error: $e');
      }
    }
  }

  Future<void> _fetchCategories(int shopId) async {
    try {
      final cats = await RestaurantRepository.instance.getMenuCategories(
        shopId: shopId,
      );
      if (mounted) {
        setState(() => _categories = cats);
      }
    } catch (e) {
      if (kDebugMode) debugPrint('restaurant_detail_page.dart: ignored error: $e');
    }
  }

  void _resetMenuPagination() {
    _categoryPage.clear();
    _categoryHasMore.clear();
    _shopWidePage = 0;
    _shopWideHasMore = true;
    _usingShopWideFallback = false;
    _hasMoreMenu = true;
  }

  void _mergeMenuItemsInto(
    List<ShopFeedItemDto> target,
    List<ShopFeedItemDto> incoming,
  ) {
    final indexById = <int, int>{
      for (var i = 0; i < target.length; i++) target[i].id: i,
    };
    for (final item in incoming) {
      final existingIndex = indexById[item.id];
      if (existingIndex == null) {
        indexById[item.id] = target.length;
        target.add(item);
      } else {
        target[existingIndex] = item;
      }
    }
  }

  void _mergeMenuPage(
    SliceShopFeedItemDto result, {
    int? categoryId,
    required int fetchedPage,
  }) {
    _mergeMenuItemsInto(_menuItems, result.content);

    final hasMore = !result.last && result.content.isNotEmpty;
    if (categoryId != null) {
      _categoryHasMore[categoryId] = hasMore;
      _categoryPage[categoryId] = hasMore ? fetchedPage + 1 : fetchedPage;
    } else {
      _shopWideHasMore = hasMore;
      _shopWidePage = hasMore ? fetchedPage + 1 : fetchedPage;
    }
  }

  void _syncHasMoreMenu() {
    if (_categories.isNotEmpty && !_usingShopWideFallback) {
      _hasMoreMenu = _categoryHasMore.values.any((hasMore) => hasMore);
    } else {
      _hasMoreMenu = _shopWideHasMore;
    }
  }

  Future<void> _fetchCategoryMenuPages({
    required bool isInitial,
    required bool silent,
    required int token,
  }) async {
    final shopId = int.tryParse(widget.id) ?? 0;
    if (shopId == 0) return;

    final targets = <({int categoryId, int page})>[];
    for (final cat in _categories) {
      final hasMore = _categoryHasMore[cat.id] ?? true;
      if (!isInitial && !hasMore) continue;
      final page = isInitial ? 0 : (_categoryPage[cat.id] ?? 0);
      targets.add((categoryId: cat.id, page: page));
    }

    if (targets.isEmpty) {
      _syncHasMoreMenu();
      return;
    }

    // Fetch categories in small batches and isolate per-category failures so
    // a single transient error / 429 never wipes out the whole restaurant menu.
    final succeeded =
        <({int categoryId, int page, SliceShopFeedItemDto result})>[];
    Object? lastError;

    for (var start = 0; start < targets.length; start += _categoryBatchSize) {
      if (!mounted || token != _menuFetchToken) return;
      final end = math.min(start + _categoryBatchSize, targets.length);
      final batch = targets.sublist(start, end);

      final batchOutcomes = await Future.wait<
          ({
            int categoryId,
            int page,
            SliceShopFeedItemDto? result,
            Object? error,
          })>(
        batch.map((t) async {
          try {
            final res = await RestaurantRepository.instance.getShopMenu(
              shopId: shopId,
              categoryId: t.categoryId,
              page: t.page,
              size: _pageSize,
            );
            return (
              categoryId: t.categoryId,
              page: t.page,
              result: res,
              error: null,
            );
          } catch (e) {
            if (kDebugMode) {
              debugPrint(
                'restaurant_detail_page.dart: category ${t.categoryId} page ${t.page} failed: $e',
              );
            }
            return (
              categoryId: t.categoryId,
              page: t.page,
              result: null,
              error: e,
            );
          }
        }),
      );

      for (final outcome in batchOutcomes) {
        if (outcome.result != null) {
          succeeded.add((
            categoryId: outcome.categoryId,
            page: outcome.page,
            result: outcome.result!,
          ));
        } else if (outcome.error != null) {
          lastError = outcome.error;
        }
      }
    }

    if (!mounted || token != _menuFetchToken) return;

    if (isInitial) {
      final refreshedItems = <ShopFeedItemDto>[];
      for (final entry in succeeded) {
        _mergeMenuItemsInto(refreshedItems, entry.result.content);
      }

      // If every category call failed OR category filtering returned 0 items
      // (e.g., uncategorized menu items), fall back to a shop-wide menu fetch.
      if (succeeded.isEmpty || refreshedItems.isEmpty) {
        try {
          await _fetchShopWideMenuPage(
            isInitial: true,
            silent: silent,
            token: token,
            markFallback: true,
          );
          return;
        } catch (fallbackError) {
          if (succeeded.isEmpty) {
            throw lastError ?? fallbackError;
          }
          // Category calls succeeded with genuinely 0 items and fallback failed;
          // don't overwrite already-loaded menu during a silent refresh.
          if (silent && _menuItems.isNotEmpty) return;
        }
      }

      if (!mounted || token != _menuFetchToken) return;
      setState(() {
        _usingShopWideFallback = false;
        _menuLoadFailed = false;
        _menuItems
          ..clear()
          ..addAll(refreshedItems);
        _categoryPage.clear();
        _categoryHasMore.clear();
        final succeededIds = <int>{};
        for (final entry in succeeded) {
          succeededIds.add(entry.categoryId);
          final hasMore =
              !entry.result.last && entry.result.content.isNotEmpty;
          _categoryHasMore[entry.categoryId] = hasMore;
          _categoryPage[entry.categoryId] =
              hasMore ? entry.page + 1 : entry.page;
        }
        // Keep failed categories retryable on scroll instead of dropping them.
        for (final target in targets) {
          if (!succeededIds.contains(target.categoryId)) {
            _categoryHasMore[target.categoryId] = true;
            _categoryPage[target.categoryId] = target.page;
          }
        }
        _syncHasMoreMenu();
      });
      return;
    }

    if (succeeded.isEmpty && lastError != null) {
      throw lastError;
    }

    setState(() {
      _menuLoadFailed = false;
      for (final entry in succeeded) {
        _mergeMenuPage(
          entry.result,
          categoryId: entry.categoryId,
          fetchedPage: entry.page,
        );
      }
      _syncHasMoreMenu();
    });
  }

  Future<void> _fetchShopWideMenuPage({
    required bool isInitial,
    required bool silent,
    required int token,
    bool markFallback = false,
  }) async {
    final shopId = int.tryParse(widget.id) ?? 0;
    if (shopId == 0) return;

    final page = isInitial ? 0 : _shopWidePage;
    final result = await RestaurantRepository.instance.getShopMenu(
      shopId: shopId,
      page: page,
      size: _pageSize,
    );

    if (!mounted || token != _menuFetchToken) return;
    setState(() {
      _menuLoadFailed = false;
      if (isInitial) {
        _usingShopWideFallback = markFallback;
        _menuItems.clear();
        _categoryPage.clear();
        _categoryHasMore.clear();
      }
      _mergeMenuPage(result, fetchedPage: page);
      _syncHasMoreMenu();
    });
  }

  /// Loads the first menu page, then keeps paging until [targetMenuItemId] is
  /// present (when set) so scroll + highlight can reach off-screen items.
  Future<void> _loadInitialMenu({
    bool silent = false,
    bool fromInitState = false,
  }) async {
    final shopId = int.tryParse(widget.id) ?? 0;
    if (shopId <= 0) return;
    if (silent && (_isMenuLoading || _isSilentMenuRefreshing)) return;

    final token = ++_menuFetchToken;
    if (silent) {
      _isSilentMenuRefreshing = true;
    } else if (fromInitState) {
      _isMenuLoading = true;
      _menuLoadFailed = false;
      _menuItems.clear();
      _resetMenuPagination();
    } else if (mounted) {
      setState(() {
        _isMenuLoading = true;
        _menuLoadFailed = false;
        _menuItems.clear();
        _resetMenuPagination();
      });
    } else {
      return;
    }

    try {
      await _fetchCategories(shopId);
      if (!mounted || token != _menuFetchToken) return;

      await _fetchMenu(isInitial: true, silent: silent, token: token);
      if (!mounted || token != _menuFetchToken) return;

      if (!silent) {
        final targetId = widget.targetMenuItemId;
        if (targetId == null || targetId.isEmpty) return;

        int retries = 0;
        while (mounted &&
            token == _menuFetchToken &&
            _hasMoreMenu &&
            !_menuItems.any((it) => it.id.toString() == targetId) &&
            retries < 5) {
          final prevCount = _menuItems.length;
          await _fetchMenu();
          if (_menuItems.length == prevCount) {
            retries++;
          } else {
            retries = 0;
          }
        }

        if (mounted && token == _menuFetchToken) _scheduleScrollToTarget();
      }
    } finally {
      if (token == _menuFetchToken) {
        if (silent) {
          _isSilentMenuRefreshing = false;
        } else if (mounted && _isMenuLoading) {
          setState(() => _isMenuLoading = false);
        }
      }
    }
  }

  void _scheduleScrollToTarget() {
    if (_hasScrolledToTarget || widget.targetMenuItemId == null) return;
    if (!_menuItems.any((it) => it.id.toString() == widget.targetMenuItemId)) {
      return;
    }

    _hasScrolledToTarget = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _animateToTargetMenuItem();
    });
  }

  /// Positions the menu so the highlighted target item is on screen.
  ///
  /// The menu is rendered with lazily-built slivers, so an off-screen item's
  /// [GlobalKey] context doesn't exist yet — `Scrollable.ensureVisible` alone
  /// silently does nothing for items below the fold. To handle that we step the
  /// scroll position down (forcing those slivers to build) until the target's
  /// context becomes available, then settle it into place.
  ///
  /// Like Grab, this jumps instantly rather than animating: stepping is done
  /// with [ScrollController.jumpTo] and the final `ensureVisible` uses a zero
  /// duration, so the page appears already positioned at the item instead of
  /// visibly scrolling through everything above it.
  Future<void> _animateToTargetMenuItem() async {
    if (!_scrollController.hasClients) return;

    // Let the first batch of slivers lay out before measuring.
    await Future.delayed(const Duration(milliseconds: 250));

    const int maxSteps = 300;
    for (int step = 0; step < maxSteps; step++) {
      if (!mounted || !_scrollController.hasClients) return;

      final targetContext = _targetMenuKey.currentContext;
      if (targetContext != null && targetContext.mounted) {
        await Scrollable.ensureVisible(
          targetContext,
          duration: Duration.zero,
          alignment: 0.3,
        );
        return;
      }

      final position = _scrollController.position;
      final nextOffset = (position.pixels + 200.0)
          .clamp(0.0, position.maxScrollExtent);

      // Reached the end without the target building — nothing more we can do.
      if (nextOffset <= position.pixels) return;

      _scrollController.jumpTo(nextOffset);
      // Give the newly revealed slivers a frame to build.
      final completer = Completer<void>();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!completer.isCompleted) completer.complete();
      });
      await completer.future;
    }
  }

  Future<void> _loadPastChoices() async {
    final shopId = int.tryParse(widget.id) ?? 0;
    final dishes = await loadLastOrderDishes(shopId);
    final orderable = await loadOrderableMenuItemIds(
      shopId,
      dishes.map((dish) => dish.menuItemId).toList(),
    );
    if (!mounted) return;
    setState(() {
      _lastOrder = dishes;
      _orderableLastOrderIds = orderable;
    });
  }

  bool _lastOrderDishRemoved(LastOrderDish dish) {
    final live = _liveMenuItem(dish.menuItemId);
    if (live != null && !live.isAvailable) return true;
    final orderable = _orderableLastOrderIds;
    if (orderable == null) return false;
    return !orderable.contains(dish.menuItemId);
  }

  ShopFeedItemDto? _liveMenuItem(int menuItemId) {
    for (final item in _menuItems) {
      if (item.id == menuItemId) return item;
    }
    return null;
  }

  Future<void> _addLastOrderLine(LastOrderDish dish, {int? quantity}) async {
    final shopId = int.tryParse(widget.id) ?? 0;
    final live = _liveMenuItem(dish.menuItemId);
    final restaurant = _currentRestaurant;
    await CartManager.instance.addMenuItem(
      request: AddToCartRequest(
        menuItemId: dish.menuItemId,
        quantity: quantity ?? dish.quantity,
        shopId: shopId,
        variantId: dish.choice.variantId,
        additionalVariantIds: dish.choice.additionalVariantIds.isEmpty
            ? null
            : dish.choice.additionalVariantIds,
        optionIds:
            dish.choice.optionIds.isEmpty ? null : dish.choice.optionIds,
        specialInstructions: dish.choice.instructions,
      ),
      unitPrice: live?.price ?? dish.price,
      itemNameEn: live?.nameEn ?? dish.nameEn ?? dish.name,
      itemNameMm: live?.nameMm ?? dish.nameMm,
      itemNameTh: live?.nameTh ?? dish.nameTh,
      shopNameEn: restaurant?.nameEn ?? restaurant?.name ?? '',
      shopNameMm: restaurant?.nameMm,
      shopNameTh: restaurant?.nameTh,
      imageUrl: live?.imageUrl ?? dish.imageUrl,
      currency: live?.currency,
    );
  }

  Future<void> _addOneLastOrder(int index) async {
    if (_addingAllLastOrder || _addingLastOrderIndex != null) return;
    if (index < 0 || index >= _lastOrder.length) return;
    if (_lastOrderDishRemoved(_lastOrder[index])) return;
    setState(() => _addingLastOrderIndex = index);
    try {
      await _addLastOrderLine(_lastOrder[index], quantity: 1);
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.tr('food.add_to_basket_failed'))),
      );
    } finally {
      if (mounted) setState(() => _addingLastOrderIndex = null);
    }
  }

  Future<void> _addAllLastOrder() async {
    if (_addingAllLastOrder || _addingLastOrderIndex != null) return;
    setState(() => _addingAllLastOrder = true);
    var failed = false;
    var skipped = 0;
    var added = 0;
    for (final dish in _lastOrder) {
      if (_lastOrderDishRemoved(dish)) {
        skipped++;
        continue;
      }
      try {
        await _addLastOrderLine(dish);
        added++;
      } catch (_) {
        failed = true;
      }
    }
    if (!mounted) return;
    setState(() => _addingAllLastOrder = false);
    final message = skipped > 0 && added > 0
        ? context.tr('orders.reorder_some_unavailable')
        : failed
            ? context.tr('food.add_to_basket_failed')
            : null;
    if (message != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(message)),
      );
    }
  }

  void _openLastOrderDish(int index) {
    if (index < 0 || index >= _lastOrder.length) return;
    if (_lastOrderDishRemoved(_lastOrder[index])) return;
    final dish = _lastOrder[index];
    final live = _liveMenuItem(dish.menuItemId);
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => MenuDetailPage(
          id: dish.menuItemId.toString(),
          restaurantId: widget.id,
          title: dish.name,
          price: live?.price ?? dish.price,
          imagePath: live?.imageUrl ?? dish.imageUrl,
          restaurantName: _currentRestaurant?.name ?? '',
          currency: live?.currency ?? '฿',
          displayPrice: live?.displayPrice,
          initialVariantId: dish.choice.variantId,
          initialAdditionalVariantIds: dish.choice.additionalVariantIds,
          initialOptionIds: dish.choice.optionIds,
          initialInstructions: dish.choice.instructions,
        ),
      ),
    );
  }

  Future<void> _fetchMenu({
    bool isInitial = false,
    bool silent = false,
    int? token,
  }) async {
    final isOwnedByInitialLoader = token != null;
    if (!isOwnedByInitialLoader) {
      if (_isMenuLoading || _isSilentMenuRefreshing || (!_hasMoreMenu && !isInitial)) {
        return;
      }
    }

    final shopId = int.tryParse(widget.id) ?? 0;
    if (shopId == 0) return;

    final activeToken = token ?? _menuFetchToken;
    final wasNearEnd =
        !isInitial &&
        PaginationScroll.wasNearEnd(
          _scrollController,
          threshold: PaginationScroll.menuEndThreshold,
        );

    if (!isOwnedByInitialLoader) {
      setState(() {
        if (!silent) _isMenuLoading = true;
        if (isInitial) {
          _menuLoadFailed = false;
          if (!silent) _menuItems.clear();
          _resetMenuPagination();
        }
      });
    } else if (isInitial && !silent) {
      // Initial loader already set `_isMenuLoading = true` and cleared items.
      _resetMenuPagination();
    }

    if (!isInitial) {
      PaginationScroll.maintainAfterPageAppend(
        _scrollController,
        wasNearEnd: wasNearEnd,
      );
    }

    try {
      if (_categories.isNotEmpty && !_usingShopWideFallback) {
        await _fetchCategoryMenuPages(
          isInitial: isInitial,
          silent: silent,
          token: activeToken,
        );
      } else {
        await _fetchShopWideMenuPage(
          isInitial: isInitial,
          silent: silent,
          token: activeToken,
        );
      }
      if (mounted && activeToken == _menuFetchToken) {
        if (!silent) {
          setState(() => _isMenuLoading = false);
        }
        if (!isInitial) {
          PaginationScroll.maintainAfterPageAppend(
            _scrollController,
            wasNearEnd: wasNearEnd,
          );
        }
      }
    } catch (e) {
      if (kDebugMode) {
        debugPrint('restaurant_detail_page.dart: _fetchMenu failed: $e');
      }
      if (mounted && activeToken == _menuFetchToken) {
        setState(() {
          if (!silent) _isMenuLoading = false;
          if (_menuItems.isEmpty) {
            _menuLoadFailed = true;
          } else if (!isInitial) {
            _hasMoreMenu = false;
          }
        });
        if (!isInitial) {
          PaginationScroll.maintainAfterPageAppend(
            _scrollController,
            wasNearEnd: wasNearEnd,
          );
        }
      }
    }
  }

  @override
  void dispose() {
    App.routeObserver.unsubscribe(this);
    WishlistRepository.instance.removeListener(_onWishlistChanged);
    FlashItemsCache.instance.removeListener(_onFlashCacheChanged);
    _menuUpdateSubscription?.cancel();
    _shopProfileUpdateSubscription?.cancel();
    _refreshDebounce?.cancel();
    _hoursRefreshTimer?.cancel();
    ShopOrderStateCache.instance.removeListener(_orderStateListener);
    WebSocketService().connectionStatus.removeListener(_wsReconnectListener);
    _scrollController.dispose();
    _basketAnimationController.dispose();
    _promoAnimationController.dispose();
    // Clear shop context
    ActiveOrderState.instance.setCurrentShopId(null);
    SystemChrome.setSystemUIOverlayStyle(
      const SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: Brightness.dark,
        statusBarBrightness: Brightness.light,
      ),
    );
    super.dispose();
  }

  @override
  void didPopNext() {
    SystemChrome.setSystemUIOverlayStyle(
      const SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: Brightness.light,
        statusBarBrightness: Brightness.dark,
      ),
    );
    // This is called when the top route has been popped off, and this route shows up.
    // Re-trigger basket animation if it's currently showing
    if (_showBasket) {
      _basketAnimationController.reset();
      _basketAnimationController.forward();
    }
  }

  void _onScroll() {
    if (_scrollController.hasClients) {
      final double offset = _scrollController.offset;
      // Threshold for status bar icons to switch to dark
      if (offset > 70) {
        if (!_isScrolled) {
          setState(() {
            _isScrolled = true;
          });
          SystemChrome.setSystemUIOverlayStyle(
            const SystemUiOverlayStyle(
              statusBarColor: Colors.transparent,
              statusBarIconBrightness: Brightness.dark,
              statusBarBrightness: Brightness.light,
            ),
          );
        }
      } else {
        if (_isScrolled) {
          setState(() {
            _isScrolled = false;
          });
          SystemChrome.setSystemUIOverlayStyle(
            const SystemUiOverlayStyle(
              statusBarColor: Colors.transparent,
              statusBarIconBrightness: Brightness.light,
              statusBarBrightness: Brightness.dark,
            ),
          );
        }
      }
    }
  }

  bool _onScrollNotification(ScrollNotification notification) {
    // Ignore nested horizontal scrollables (e.g. LastOrderStrip, ShopMyDayListSection)
    // so swiping them never hijacks or prematurely triggers menu pagination.
    if (notification.depth != 0 ||
        notification.metrics.axis != Axis.vertical) {
      return false;
    }
    if (notification is ScrollUpdateNotification ||
        notification is ScrollEndNotification) {
      final metrics = notification.metrics;
      if (metrics.pixels >=
          metrics.maxScrollExtent - PaginationScroll.menuEndThreshold) {
        _fetchMenu();
      }
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final systemOverlayStyle = _isScrolled
        ? const SystemUiOverlayStyle(
            statusBarColor: Colors.transparent,
            statusBarIconBrightness: Brightness.dark,
            statusBarBrightness: Brightness.light,
          )
        : const SystemUiOverlayStyle(
            statusBarColor: Colors.transparent,
            statusBarIconBrightness: Brightness.light,
            statusBarBrightness: Brightness.dark,
          );

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: systemOverlayStyle,
      child: Scaffold(
        backgroundColor: Colors.white,
        body: Stack(
          children: [
            RefreshIndicator(
              onRefresh: _handleRefresh,
              color: AppColors.primary,
              displacement: 80,
              child: NotificationListener<ScrollNotification>(
                onNotification: _onScrollNotification,
                child: CustomScrollView(
                  controller: _scrollController,
                  physics: const AlwaysScrollableScrollPhysics(),
                  slivers: [
                    SliverAppBar(
                      systemOverlayStyle: systemOverlayStyle,
                      expandedHeight: 205,
                      pinned: false,
                      stretch: true,
                      backgroundColor: Colors.white,
                      elevation: 0,
                      automaticallyImplyLeading: false,
                      flexibleSpace: FlexibleSpaceBar(
                        background: AnimatedBuilder(
                          animation: _scrollController,
                          builder: (context, _) {
                            double offset = 0;
                            if (_scrollController.hasClients) {
                              offset = _scrollController.offset;
                            }
                            // Slowly and smoothly fades out linked directly to the scroll up position
                            final bannerProgress = (offset / 150.0).clamp(0.0, 1.0);
                            final smoothBannerT = Curves.easeInOut.transform(bannerProgress);
                            final bannerOpacity = 1.0 - smoothBannerT;
                            final parallaxY = (offset * 0.28).clamp(0.0, 45.0);
                            final bannerScale = 1.0 + (0.03 * smoothBannerT);

                            return ColoredBox(
                              color: Colors.white,
                              child: Opacity(
                                opacity: bannerOpacity,
                                child: Transform.translate(
                                  offset: Offset(0, parallaxY),
                                  child: Transform.scale(
                                    scale: bannerScale,
                                    child: Stack(
                                      fit: StackFit.expand,
                                      children: [
                                        resolveMediaUrl(_currentRestaurant?.imagePath)
                                                .isEmpty
                                            ? Container(
                                                color: Colors.grey[200],
                                                child: const Center(
                                                  child: Icon(
                                                    Icons.broken_image,
                                                    size: 50,
                                                    color: Colors.grey,
                                                  ),
                                                ),
                                              )
                                            : GestureDetector(
                                                onTap: () {
                                                  final img = resolveMediaUrl(_currentRestaurant!.imagePath);
                                                  if (img.isNotEmpty) {
                                                    Navigator.push(
                                                      context,
                                                      PageRouteBuilder(
                                                        opaque: false,
                                                        barrierDismissible: true,
                                                        pageBuilder: (context, _, _) => FullScreenImageViewer(
                                                          imageUrls: [img],
                                                          initialIndex: 0,
                                                          heroTagPrefix: 'restaurant_banner_${widget.id}_',
                                                        ),
                                                      ),
                                                    );
                                                  }
                                                },
                                                child: CachedNetworkImage(memCacheWidth: 1080, 
                                                  imageUrl: resolveMediaUrl(
                                                    _currentRestaurant!.imagePath,
                                                  ),
                                                  fit: BoxFit.cover,
                                                  placeholder: (context, url) =>
                                                      const ImageSkeletonLoader(),
                                                  errorWidget:
                                                      (context, url, error) =>
                                                          Container(
                                                            color: Colors.grey[200],
                                                            child: const Center(
                                                              child: Icon(
                                                                Icons.broken_image,
                                                                size: 50,
                                                                color: Colors.grey,
                                                              ),
                                                            ),
                                                          ),
                                                ),
                                              ),
                                        // Top subtle dark vignette for icons + Smooth bottom white fade effect
                                        IgnorePointer(
                                          child: Container(
                                            decoration: BoxDecoration(
                                              gradient: LinearGradient(
                                                begin: Alignment.topCenter,
                                                end: Alignment.bottomCenter,
                                                colors: [
                                                  Colors.black.withValues(alpha: 0.40),
                                                  Colors.transparent,
                                                  Colors.transparent,
                                                  Colors.white.withValues(alpha: 0.40),
                                                  Colors.white,
                                                ],
                                                stops: const [0.0, 0.25, 0.55, 0.82, 1.0],
                                              ),
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                    ),
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 0),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            SizedBox(
                              height: (_orderAvailability?.isBlocked ?? false) ? 46 : 28,
                            ), // Overlap space calibrated for compact card
                            // Action Buttons
                            Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 22,
                              ),
                              child: Row(
                                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                children: [
                                  _buildActionButton(
                                    imageAsset:
                                        'assets/images/detail_overview.png',
                                    label: context.tr('restaurant.overview'),
                                    onTap: () {
                                      if (_currentRestaurant != null) {
                                        Navigator.push(
                                          context,
                                          MaterialPageRoute(
                                            builder: (context) =>
                                                RestaurantOverviewPage(
                                                  restaurant:
                                                      _currentRestaurant!,
                                                ),
                                          ),
                                        );
                                      }
                                    },
                                  ),
                                  _buildActionButton(
                                    imageAsset:
                                        'assets/images/detail_direction.png',
                                    label: context.tr('home.direction'),
                                    isActive: true,
                                    onTap: () async {
                                      if (_currentRestaurant != null) {
                                        final lat =
                                            _currentRestaurant!.latitude;
                                        final lon =
                                            _currentRestaurant!.longitude;
                                        if (lat != null && lon != null) {
                                          final uri = Uri.parse(
                                            'https://www.google.com/maps/search/?api=1&query=$lat,$lon',
                                          );
                                          if (await canLaunchUrl(uri)) {
                                            await launchUrl(
                                              uri,
                                              mode: LaunchMode
                                                  .externalApplication,
                                            );
                                          } else {
                                            if (context.mounted) {
                                              AppDialog.showUnavailable(
                                                context,
                                              );
                                            }
                                          }
                                        } else {
                                          if (context.mounted) {
                                            AppDialog.showUnavailable(context);
                                          }
                                        }
                                      }
                                    },
                                  ),
                                  _buildActionButton(
                                    imageAsset:
                                        'assets/images/detail_reviews.png',
                                    label: context.tr('restaurant.reviews'),
                                    onTap: () {
                                      if (_currentRestaurant != null) {
                                        Navigator.push(
                                          context,
                                          MaterialPageRoute(
                                            builder: (context) =>
                                                RestaurantReviewsPage(
                                              shopId: int.parse(
                                                _currentRestaurant!.id,
                                              ),
                                              restaurantName:
                                                  _currentRestaurant!.name,
                                            ),
                                          ),
                                        );
                                      }
                                    },
                                  ),
                                  AnimatedBuilder(
                                    animation: _promoAnimationController,
                                    builder: (context, child) {
                                      return Opacity(
                                        opacity: (_orderAvailability?.isBlocked ?? false) ? 0.5 : 1.0,
                                        child: _buildActionButton(
                                          imageAsset: 'assets/images/detail_chat.png',
                                          label: context.tr('restaurant.chat'),
                                          badgeCount: _promotionCount,
                                          shineValue: _promoAnimationController.value,
                                          onTap: (_orderAvailability?.isBlocked ?? false)
                                              ? null
                                              : () {
                                                  final restaurant = _currentRestaurant;
                                                  final shopId = restaurant == null
                                                      ? null
                                                      : int.tryParse(restaurant.id);
                                                  if (restaurant == null || shopId == null) {
                                                    AppDialog.showUnavailable(context);
                                                    return;
                                                  }
                                                  ShopPromotionsSheet.show(
                                                    context,
                                                    shopId: shopId,
                                                    shopName: restaurant.name,
                                                  );
                                                },
                                        ),
                                      );
                                    }
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(height: 30),
                          ],
                        ),
                      ),
                    ),
                    if (_currentRestaurant != null && _currentRestaurant!.hasActiveMyDays)
                      SliverToBoxAdapter(
                        child: Padding(
                          padding: const EdgeInsets.only(bottom: 24.0),
                          child: ShopMyDayListSection(
                            shopName: _currentRestaurant!.name,
                            shopLogoUrl: _currentRestaurant!.logoPath,
                            stories: _currentRestaurant!.myDays,
                          ),
                        ),
                      ),
                    ..._buildMenuSlivers(context),
                    if (_isMenuLoading)
                      const SliverToBoxAdapter(
                        child: PaginationListFooter(
                          isLoading: true,
                        ),
                      ),
                    const SliverToBoxAdapter(
                      child: SizedBox(
                        height: 140,
                      ), // Bottom padding for cart summary
                    ),
                  ],
                ),
              ),
            ),

            // Custom App Bar with Smooth Scroll Transition Animation
            AnimatedBuilder(
              animation: _scrollController,
              builder: (context, _) {
                double scrollOffset = 0;
                if (_scrollController.hasClients) {
                  scrollOffset = _scrollController.offset;
                }

                // Progressive smooth transition linked to scroll position (from offset 30 to 135)
                final barRatio = ((scrollOffset - 30) / 105.0).clamp(0.0, 1.0);
                final smoothBarT = Curves.easeInOut.transform(barRatio);
                final appBarColor = Colors.white.withValues(alpha: smoothBarT);
                final borderColor = Colors.black.withValues(alpha: 0.08 * smoothBarT);

                // Smooth title opacity (fades in gracefully from offset 65 to 135)
                final titleRatio = ((scrollOffset - 65) / 70.0).clamp(0.0, 1.0);
                final titleOpacity = Curves.easeOut.transform(titleRatio);

                // Button colors smoothly transitioning
                final btnBgColor = Color.lerp(
                  Colors.black.withValues(alpha: 0.30),
                  Colors.black.withValues(alpha: 0.05),
                  smoothBarT,
                )!;
                final btnIconColor = Color.lerp(
                  Colors.white,
                  const Color(0xFF1E293B),
                  smoothBarT,
                )!;

                return Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  child: Container(
                    padding: EdgeInsets.only(
                      top: MediaQuery.of(context).padding.top,
                    ),
                    height: kToolbarHeight + MediaQuery.of(context).padding.top,
                    decoration: BoxDecoration(
                      color: appBarColor,
                      border: Border(
                        bottom: BorderSide(
                          color: borderColor,
                          width: 1,
                        ),
                      ),
                    ),
                    child: Row(
                      children: [
                        const SizedBox(width: 16),
                        _buildCircleIconButtonSmooth(
                          icon: PhosphorIcons.arrowLeft,
                          onPressed: () => Navigator.pop(context),
                          backgroundColor: btnBgColor,
                          iconColor: btnIconColor,
                        ),
                        const SizedBox(width: 16),
                        Expanded(
                          child: Opacity(
                            opacity: titleOpacity,
                            child: VerifiedRestaurantNameRow(
                              name: _currentRestaurant?.name ?? '',
                              isVerified: _currentRestaurant?.isVerified ?? false,
                              badgeSize: MyTogetherVerifiedBadge.detailSize,
                              style: AppFonts.poppins(
                                color: Colors.black,
                                fontSize: 18,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Builder(
                          builder: (buttonContext) =>
                              _buildCircleIconButtonSmooth(
                            icon: PhosphorIcons.shareNetwork,
                            onPressed: () => _shareShop(buttonContext),
                            backgroundColor: btnBgColor,
                            iconColor: btnIconColor,
                          ),
                        ),
                        const SizedBox(width: 12),
                        _buildCircleIconButtonSmooth(
                          icon: _isFavorite
                              ? PhosphorIcons.heartFill
                              : PhosphorIcons.heart,
                          onPressed: _toggleShopFavorite,
                          backgroundColor: btnBgColor,
                          iconColor: _isFavorite ? AppColors.primary : btnIconColor,
                        ),
                        const SizedBox(width: 16),
                      ],
                    ),
                  ),
                );
              },
            ),

            // Floating Info Card with Smooth Glide & Fade Transition Animation
            AnimatedBuilder(
              animation: Listenable.merge([
                _scrollController,
                OrderedBeforeStore.instance,
              ]),
              builder: (context, child) {
                double scrollOffset = 0;
                if (_scrollController.hasClients) {
                  scrollOffset = _scrollController.offset;
                }

                // Calculate dynamic position calibrated for 250px banner height
                double cardTop = 135 + MediaQuery.of(context).padding.top - scrollOffset;

                // Slowly and smoothly fades out tied directly to scroll position (from offset 15 to 150)
                double opacity = 1.0;
                double smoothCardT = 0.0;
                if (scrollOffset > 15) {
                  final cardProgress = ((scrollOffset - 15) / 135.0).clamp(0.0, 1.0);
                  smoothCardT = Curves.easeInOut.transform(cardProgress);
                  opacity = 1.0 - smoothCardT;
                }
                if (opacity <= 0.005) return const SizedBox.shrink();

                final cardScale = 1.0 - (0.04 * smoothCardT);
                final cardSlideY = -6.0 * smoothCardT;

                final showStrip = _orderAvailability?.isBlocked ?? false;
                // Calibrate position for 205px banner height (shifted down for better banner reveal)
                final baseTop = (showStrip ? 96.0 : 116.0) + MediaQuery.of(context).padding.top - scrollOffset;

                return Positioned(
                  top: baseTop + cardSlideY,
                  left: 0,
                  right: 0,
                  child: Opacity(
                    opacity: opacity,
                    child: Transform.scale(
                      scale: cardScale,
                      alignment: Alignment.topCenter,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        child: GestureDetector(
                          onTap: () {
                            if (_currentRestaurant != null) {
                              Navigator.push(
                                context,
                                MaterialPageRoute(
                                  builder: (context) =>
                                      RestaurantOverviewPage(
                                    restaurant: _currentRestaurant!,
                                  ),
                                ),
                              );
                            }
                          },
                          child: Container(
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(20),
                              boxShadow: [
                                BoxShadow(
                                  color: Colors.black.withValues(alpha: 0.08),
                                  blurRadius: 22,
                                  offset: const Offset(0, 6),
                                ),
                                BoxShadow(
                                  color: Colors.black.withValues(alpha: 0.03),
                                  blurRadius: 4,
                                  offset: const Offset(0, 1),
                                ),
                              ],
                            ),
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(20),
                              child: BackdropFilter(
                                filter: ImageFilter.blur(sigmaX: 18, sigmaY: 18),
                                child: Container(
                                  decoration: BoxDecoration(
                                    color: Colors.white.withValues(alpha: 0.88),
                                    borderRadius: BorderRadius.circular(20),
                                    border: Border.all(
                                      color: Colors.white.withValues(alpha: 0.75),
                                      width: 1.2,
                                    ),
                                  ),
                                  child: Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                // Docked Status Strip (when closed/unavailable)
                                if (showStrip && _orderAvailability != null) ...[
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 14,
                                      vertical: 8,
                                    ),
                                    decoration: BoxDecoration(
                                      color: const Color(0xFFFFF1F2).withValues(alpha: 0.85),
                                      borderRadius: const BorderRadius.vertical(
                                        top: Radius.circular(19),
                                      ),
                                      border: Border(
                                        bottom: BorderSide(
                                          color: const Color(0xFFFECDD3).withValues(alpha: 0.60),
                                          width: 1,
                                        ),
                                      ),
                                    ),
                                    child: Row(
                                      children: [
                                        const Icon(
                                          PhosphorIcons.clockCountdownBold,
                                          size: 14,
                                          color: Color(0xFFE11D48),
                                        ),
                                        const SizedBox(width: 8),
                                        Expanded(
                                          child: Text(
                                            _orderAvailability!.statusStripText(context),
                                            style: AppFonts.poppins(
                                              fontSize: 11.5,
                                              fontWeight: FontWeight.w600,
                                              color: const Color(0xFFE11D48),
                                            ),
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                                // Main Card Body (generous padding for comfortable height)
                                Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 16,
                                    vertical: 16,
                                  ),
                                  child: Row(
                                    children: [
                                      // Logo Container (MyDay story ring when active)
                                      Builder(
                                        builder: (context) {
                                          final hasStories =
                                              _currentRestaurant?.hasActiveMyDays ==
                                                  true;
                                          final logo = Padding(
                                            padding: EdgeInsets.all(hasStories ? 3 : 0),
                                            child: Container(
                                              width: hasStories ? 58 : 66,
                                              height: hasStories ? 58 : 66,
                                              decoration: BoxDecoration(
                                                color: Colors.white,
                                                borderRadius:
                                                    BorderRadius.circular(14),
                                                boxShadow: [
                                                  BoxShadow(
                                                    color: Colors.black.withValues(
                                                      alpha: 0.08,
                                                    ),
                                                    blurRadius: 8,
                                                    offset: const Offset(0, 3),
                                                  ),
                                                ],
                                              ),
                                              child: ClipRRect(
                                                borderRadius:
                                                    BorderRadius.circular(12),
                                          child: resolveMediaUrl(
                                                    _currentRestaurant
                                                        ?.logoPath,
                                                  ).isNotEmpty
                                              ? CachedNetworkImage(memCacheWidth: 1080, 
                                                  fadeInDuration:
                                                      Duration.zero,
                                                  fadeOutDuration:
                                                      Duration.zero,
                                                  imageUrl: resolveMediaUrl(
                                                    _currentRestaurant!
                                                        .logoPath,
                                                  ),
                                                  fit: BoxFit.cover,
                                                  placeholder:
                                                      (context, url) =>
                                                          const ImageSkeletonLoader(),
                                                  errorWidget: (
                                                    context,
                                                    url,
                                                    error,
                                                  ) =>
                                                      _buildLogoFallback(
                                                    _currentRestaurant
                                                            ?.name ??
                                                        '',
                                                  ),
                                                )
                                              : _buildLogoFallback(
                                                  _currentRestaurant?.name ??
                                                      '',
                                                ),
                                        ),
                                      ),
                                    );

                                    Widget child = logo;

                                      return GestureDetector(
                                        onTap: () {
                                          final restaurant = _currentRestaurant;
                                          if (restaurant == null) return;
                                          
                                          final img = resolveMediaUrl(
                                            restaurant.logoPath,
                                        );
                                        if (img.isNotEmpty) {
                                          Navigator.push(
                                            context,
                                            PageRouteBuilder(
                                              opaque: false,
                                              barrierDismissible: true,
                                              pageBuilder:
                                                  (context, _, _) =>
                                                      FullScreenImageViewer(
                                                imageUrls: [img],
                                                initialIndex: 0,
                                                heroTagPrefix:
                                                    'restaurant_logo_${widget.id}_',
                                              ),
                                            ),
                                          );
                                        }
                                      },
                                      child: child,
                                    );
                                  },
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      VerifiedRestaurantNameRow(
                                        name: _currentRestaurant?.name ?? '',
                                        isVerified:
                                            _currentRestaurant?.isVerified ??
                                                false,
                                        badgeSize:
                                            MyTogetherVerifiedBadge.detailSize,
                                        style: AppFonts.poppins(
                                          fontSize: 16.5,
                                          fontWeight: FontWeight.bold,
                                          color: Colors.black,
                                        ),
                                      ),
                                      const SizedBox(height: 3),
                                      Builder(
                                        builder: (context) {
                                          Widget dot() => Text(
                                                '  •  ',
                                                style: TextStyle(
                                                  color: Colors.grey[400],
                                                  fontSize: 10,
                                                  height: 1.0,
                                                ),
                                              );

                                          // --- Delivery Fee Widget ---
                                          Widget? deliveryFeeWidget;
                                          if (_currentRestaurant?.deliveryEnabled != false) {
                                            if (_currentRestaurant?.freeDeliveryActive == true) {
                                              deliveryFeeWidget = Container(
                                                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
                                                decoration: BoxDecoration(
                                                  color: const Color(0xFFECFDF5),
                                                  borderRadius: BorderRadius.circular(4),
                                                ),
                                                child: Text(
                                                  '${context.tr('common.free')} delivery',
                                                  style: AppFonts.poppins(
                                                    fontSize: 10.5,
                                                    fontWeight: FontWeight.w600,
                                                    color: const Color(0xFF059669),
                                                  ),
                                                ),
                                              );
                                            } else if ((_currentRestaurant?.deliveryFee ?? '').isNotEmpty) {
                                              deliveryFeeWidget = Text(
                                                DeliveryFeeEstimate.isFreeLabel(_currentRestaurant!.deliveryFee)
                                                    ? context.tr('common.free')
                                                    : _currentRestaurant!.deliveryFee!,
                                                style: AppFonts.poppins(
                                                  fontSize: 11.5,
                                                  fontWeight: FontWeight.w500,
                                                  color: const Color(0xFF059669),
                                                ),
                                              );
                                            }
                                          }

                                          // --- Distance Widget ---
                                          Widget? distanceWidget;
                                          if ((_currentRestaurant?.distance ?? '').isNotEmpty) {
                                            distanceWidget = Row(
                                              mainAxisSize: MainAxisSize.min,
                                              children: [
                                                const Icon(
                                                  PhosphorIcons.car,
                                                  size: 13,
                                                  color: Color(0xFF64748B),
                                                ),
                                                const SizedBox(width: 3),
                                                Text(
                                                  _currentRestaurant!.distance,
                                                  style: AppFonts.poppins(
                                                    fontSize: 11.5,
                                                    fontWeight: FontWeight.w500,
                                                    color: const Color(0xFF475569),
                                                  ),
                                                ),
                                              ],
                                            );
                                          }

                                          // --- Delivery Time Widget ---
                                          Widget? deliveryTimeWidget;
                                          if (_currentRestaurant?.deliveryEnabled != false &&
                                              (_currentRestaurant?.deliveryTime ?? '').isNotEmpty) {
                                            deliveryTimeWidget = Row(
                                              mainAxisSize: MainAxisSize.min,
                                              children: [
                                                const Icon(
                                                  PhosphorIcons.clock,
                                                  size: 13,
                                                  color: Color(0xFF64748B),
                                                ),
                                                const SizedBox(width: 3),
                                                Text(
                                                  _currentRestaurant!.deliveryTime!,
                                                  style: AppFonts.poppins(
                                                    fontSize: 11.5,
                                                    fontWeight: FontWeight.w500,
                                                    color: const Color(0xFF475569),
                                                  ),
                                                ),
                                              ],
                                            );
                                          }

                                          // --- Open Status Widget ---
                                          Widget? openStatusWidget;
                                          if (!(_orderAvailability?.isBlocked ?? false)) {
                                            final status = _currentRestaurant != null
                                                ? RestaurantOpenStatus.of(
                                                    context,
                                                    _currentRestaurant!,
                                                  )
                                                : null;
                                            final statusText = status?.text ??
                                                context.localizedStatus(
                                                  _currentRestaurant?.status ?? '',
                                                );
                                            final statusColor =
                                                status?.color ?? const Color(0xFF10B981);
                                            if (statusText.isNotEmpty) {
                                              openStatusWidget = Row(
                                                mainAxisSize: MainAxisSize.min,
                                                children: [
                                                  Container(
                                                    width: 6,
                                                    height: 6,
                                                    decoration: BoxDecoration(
                                                      color: statusColor,
                                                      shape: BoxShape.circle,
                                                    ),
                                                  ),
                                                  const SizedBox(width: 4),
                                                  Text(
                                                    statusText,
                                                    style: AppFonts.poppins(
                                                      fontSize: 11.5,
                                                      color: statusColor,
                                                      fontWeight: FontWeight.w600,
                                                    ),
                                                  ),
                                                ],
                                              );
                                            }
                                          } else {
                                            openStatusWidget = Row(
                                              mainAxisSize: MainAxisSize.min,
                                              children: [
                                                Container(
                                                  width: 6,
                                                  height: 6,
                                                  decoration: const BoxDecoration(
                                                    color: Color(0xFFE11D48),
                                                    shape: BoxShape.circle,
                                                  ),
                                                ),
                                                const SizedBox(width: 4),
                                                Text(
                                                  context.tr('common.closed'),
                                                  style: AppFonts.poppins(
                                                    fontSize: 11.5,
                                                    color: const Color(0xFFE11D48),
                                                    fontWeight: FontWeight.w600,
                                                  ),
                                                ),
                                              ],
                                            );
                                          }

                                          // Line 2: Category · Rating
                                          final line2Elements = <Widget>[];
                                          if ((_currentRestaurant?.category ?? '').isNotEmpty) {
                                            line2Elements.add(
                                              Text(
                                                _currentRestaurant!.category,
                                                style: AppFonts.poppins(
                                                  fontSize: 12,
                                                  fontWeight: FontWeight.w500,
                                                  color: const Color(0xFF64748B),
                                                ),
                                              ),
                                            );
                                          }
                                          if (_currentRestaurant != null &&
                                              _currentRestaurant!.rating > 0) {
                                            line2Elements.add(
                                              Row(
                                                mainAxisSize: MainAxisSize.min,
                                                children: [
                                                  Text(
                                                    _currentRestaurant!.rating.toStringAsFixed(1),
                                                    style: AppFonts.poppins(
                                                      fontSize: 12,
                                                      fontWeight: FontWeight.w600,
                                                      color: const Color(0xFF1E293B),
                                                    ),
                                                  ),
                                                  const SizedBox(width: 3),
                                                  const Icon(
                                                    Icons.star_rounded,
                                                    color: Color(0xFFFFB800),
                                                    size: 14,
                                                  ),
                                                ],
                                              ),
                                            );
                                          }

                                          // Line 3: Distance, Delivery Time, Delivery Fee, Open Status
                                          final line3Elements = <Widget>[
                                            if (distanceWidget != null) distanceWidget,
                                            if (deliveryTimeWidget != null) deliveryTimeWidget,
                                            if (deliveryFeeWidget != null) deliveryFeeWidget,
                                            if (openStatusWidget != null) openStatusWidget,
                                          ];

                                          List<Widget> join(List<Widget> items) {
                                            final res = <Widget>[];
                                            for (int i = 0; i < items.length; i++) {
                                              res.add(items[i]);
                                              if (i < items.length - 1) {
                                                res.add(dot());
                                              }
                                            }
                                            return res;
                                          }

                                          return Column(
                                            crossAxisAlignment: CrossAxisAlignment.start,
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              if (line2Elements.isNotEmpty)
                                                ClipRect(
                                                  child: SizedBox(
                                                    width: double.infinity,
                                                    child: FittedBox(
                                                      fit: BoxFit.scaleDown,
                                                      alignment: Alignment.centerLeft,
                                                      child: Row(
                                                        mainAxisSize: MainAxisSize.min,
                                                        children: join(line2Elements),
                                                      ),
                                                    ),
                                                  ),
                                                ),
                                              if (line3Elements.isNotEmpty) ...[
                                                const SizedBox(height: 5),
                                                ClipRect(
                                                  child: SizedBox(
                                                    width: double.infinity,
                                                    child: FittedBox(
                                                      fit: BoxFit.scaleDown,
                                                      alignment: Alignment.centerLeft,
                                                      child: Row(
                                                        mainAxisSize: MainAxisSize.min,
                                                        children: join(line3Elements),
                                                      ),
                                                    ),
                                                  ),
                                                ),
                                              ],
                                            ],
                                          );
                                        },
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
                      ),
                    ),
                  ),
                );
              },
            ),

            // Active Order Bar & Cart Summary
            Positioned(
              bottom: 0,
              left: 0,
              right: 0,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ActiveOrderBar(shopId: int.tryParse(widget.id)),
                  _buildCartSummary(),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCartSummary() {
    return ListenableBuilder(
      listenable: CartManager.instance,
      builder: (context, _) {
        final storeName = _currentRestaurant?.name ?? '';
        final itemCount = CartManager.instance.getStoreItemCount(storeName);
        final totalAmount = CartManager.instance.getStoreTotal(storeName);

        if (itemCount <= 0) {
          if (_showBasket) {
            _showBasket = false;
            _basketAnimationController.reverse();
          }
          return const SizedBox.shrink();
        }

        if (!_showBasket) {
          _showBasket = true;
          _basketAnimationController.forward();
        }

        return Container(
          decoration: BoxDecoration(
            color: Colors.white,
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.1),
                blurRadius: 10,
                offset: const Offset(0, -5),
              ),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Promo Text with Pink Background (Static)
              Container(
                padding: const EdgeInsets.symmetric(
                  vertical: 12,
                  horizontal: 24,
                ),
                decoration: const BoxDecoration(color: Color(0xFFFFEFEB)),
                child: ShaderMask(
                  shaderCallback: (bounds) =>
                      AppColors.primaryGradient.createShader(bounds),
                  child: Text(
                    context.tr('restaurant.add_more_no_fee'),
                    style: AppFonts.poppins(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: Colors.white,
                    ),
                  ),
                ),
              ),
              // Basket Button Section (Animated)
              SlideTransition(
                position: _basketSlideAnimation,
                child: SafeArea(
                  top: false,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(20, 10, 20, 10),
                    child: Container(
                      decoration: BoxDecoration(
                        gradient: AppColors.primaryGradient,
                        borderRadius: BorderRadius.circular(18),
                      ),
                      child: InkWell(
                        onTap: () {
                          final storeIdx = CartManager.instance.stores
                              .indexWhere((s) => s.name == storeName);
                          if (storeIdx != -1) {
                            Navigator.push(
                              context,
                              MaterialPageRoute(
                                builder: (context) => OrderSummaryPage(
                                  store: CartManager.instance.stores[storeIdx],
                                ),
                              ),
                            );
                          }
                        },
                        borderRadius: BorderRadius.circular(18),
                        child: Container(
                          height: 57,
                          padding: const EdgeInsets.symmetric(horizontal: 20),
                          child: Row(
                            children: [
                              const Icon(
                                Icons.shopping_cart_outlined,
                                color: Colors.white,
                                size: 22,
                              ),
                              const SizedBox(width: 12),
                              Text(
                                context.trArgs('restaurant.basket', {
                                  'count': '$itemCount',
                                  'items': itemCount == 1
                                      ? context.tr('restaurant.item')
                                      : context.tr('restaurant.items'),
                                }),
                                style: AppFonts.poppins(
                                  color: Colors.white,
                                  fontSize: 16,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              const Spacer(),
                              Text(
                                totalAmount.toFormattedPrice(),
                                style: AppFonts.poppins(
                                  color: Colors.white,
                                  fontSize: 16,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildLogoFallback(String name) {
    final firstLetter = name.isNotEmpty ? name[0].toUpperCase() : 'S';
    return Container(
      decoration: const BoxDecoration(gradient: AppColors.primaryGradient),
      child: Center(
        child: Text(
          firstLetter,
          style: AppFonts.poppins(
            fontSize: 28,
            fontWeight: FontWeight.bold,
            color: Colors.white,
          ),
        ),
      ),
    );
  }

  Future<void> _shareShop(BuildContext buttonContext) async {
    final shopId = int.tryParse(widget.id);
    if (shopId == null || shopId <= 0) return;
    HapticFeedback.lightImpact();
    final box = buttonContext.findRenderObject() as RenderBox?;
    final origin = box != null && box.hasSize
        ? box.localToGlobal(Offset.zero) & box.size
        : null;
    final shop = _currentRestaurant;
    final name = shop?.name ?? widget.name ?? '';
    final link = shopShareLink(
      shopId: shopId,
      shopName: shop?.nameEn ?? widget.name,
    );
    final text = name.trim().isEmpty
        ? '$link'
        : '${context.tr('restaurant.share_text').replaceAll('{shop}', name)}\n$link';
    try {
      await SharePlus.instance.share(
        ShareParams(
          text: text,
          subject: name,
          sharePositionOrigin: origin,
        ),
      );
    } catch (_) {
      if (mounted) {
        AppDialog.showToast(
          context,
          context.tr('social.share_failed'),
          isError: true,
        );
      }
    }
  }

  Widget _buildCircleIconButtonSmooth({
    required IconData icon,
    required VoidCallback onPressed,
    required Color backgroundColor,
    required Color iconColor,
  }) {
    return Container(
      width: 38,
      height: 38,
      decoration: BoxDecoration(color: backgroundColor, shape: BoxShape.circle),
      child: IconButton(
        padding: EdgeInsets.zero,
        constraints: const BoxConstraints(),
        icon: Icon(icon, color: iconColor, size: 20),
        onPressed: onPressed,
      ),
    );
  }

  Widget _buildCircleIconButton({
    required IconData icon,
    required VoidCallback onPressed,
    required bool isScrolled,
    Color? iconColorOverride,
  }) {
    final Color iconColor =
        iconColorOverride ?? (isScrolled ? Colors.black : Colors.white);
    final Color backgroundColor = isScrolled
        ? Colors.transparent
        : Colors.black.withValues(alpha: 0.3);

    return Container(
      width: 38,
      height: 38,
      decoration: BoxDecoration(color: backgroundColor, shape: BoxShape.circle),
      child: IconButton(
        padding: EdgeInsets.zero,
        constraints: const BoxConstraints(),
        icon: Icon(icon, color: iconColor, size: 20),
        onPressed: onPressed,
      ),
    );
  }

  Widget _buildActionButton({
    IconData? icon,
    String? imageAsset,
    required String label,
    bool isActive = false,
    VoidCallback? onTap,
    int badgeCount = 0,
    double shineValue = 0.0,
  }) {
    double badgeRotation = 0.0;
    // Bell ringing animation at the start of the loop (0 to 0.2)
    if (shineValue > 0.0 && shineValue < 0.2) {
      // 0.2 represents 500ms in a 2500ms duration.
      // A quick back-and-forth wiggling motion:
      badgeRotation = math.sin(shineValue * 5 * math.pi * 6) * 0.4;
    }

    return GestureDetector(
      onTap: onTap,
      child: Column(
        children: [
            // Gradient Border Circular Container
            Stack(
              clipBehavior: Clip.none,
              children: [
                Container(
                  width: 52,
                  height: 52,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    gradient: AppColors.primaryGradient,
                  ),
                  child: Container(
                    margin: const EdgeInsets.all(
                      1.5,
                    ), // This creates the border thickness
                    decoration: const BoxDecoration(
                      shape: BoxShape.circle,
                      color: Colors.white,
                    ),
                    padding: const EdgeInsets.all(7),
                    child: imageAsset != null
                        ? Image.asset(imageAsset, fit: BoxFit.contain)
                        : Icon(icon, color: AppColors.primary, size: 20),
                  ),
                ),
                if (shineValue > 0)
                  Positioned.fill(
                    child: ClipOval(
                      child: FractionalTranslation(
                        translation: Offset(-1.5 + (3 * shineValue), 0),
                        child: Transform.rotate(
                          angle: 0.3,
                          child: Container(
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                colors: [
                                  Colors.white.withValues(alpha: 0.0),
                                  Colors.white.withValues(alpha: 0.6),
                                  Colors.white.withValues(alpha: 0.0),
                                ],
                                stops: const [0.3, 0.5, 0.7],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
              if (badgeCount > 0)
                Positioned(
                  right: 0,
                  top: 0,
                  child: Transform.rotate(
                    angle: badgeRotation,
                    alignment: Alignment.topCenter,
                    child: Container(
                      padding: const EdgeInsets.all(2.5),
                      decoration: const BoxDecoration(
                        color: Colors.red,
                        shape: BoxShape.circle,
                      ),
                      constraints: const BoxConstraints(
                        minWidth: 16,
                        minHeight: 16,
                      ),
                      child: Center(
                        child: Text(
                          '$badgeCount',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 10,
                            fontWeight: FontWeight.bold,
                            height: 1.0,
                          ),
                          textAlign: TextAlign.center,
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            label,
            style: AppFonts.poppins(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: const Color(
                0xFF1F2937,
              ), // Darker gray for better readability
            ),
          ),
        ],
      ), // Column
    ); // GestureDetector
  }

  /// Ensures the global wishlist index is loaded, then reflects the saved
  /// state of this shop on the favorite heart.
  Future<void> _primeFavoriteFromWishlist(int shopId) async {
    if (shopId <= 0) return;
    final repo = WishlistRepository.instance;
    if (!repo.isPrimed) {
      await repo.loadAll();
    }
    if (!mounted) return;
    _onWishlistChanged();
  }

  /// Re-syncs `_isFavorite` from the wishlist whenever it changes anywhere in
  /// the app (cards, wishlist tab, other detail pages).
  void _onWishlistChanged() {
    final shopId = int.tryParse(widget.id) ?? 0;
    if (shopId <= 0 || !mounted) return;
    final repo = WishlistRepository.instance;
    if (!repo.isPrimed) return;
    final saved = repo.isShopSaved(shopId);
    if (saved != _isFavorite) {
      setState(() => _isFavorite = saved);
    }
  }

  /// Toggles the shop (restaurant) wishlist via `POST/DELETE /api/user/wishlist`.
  Future<void> _toggleShopFavorite() async {
    if (!await GuestAuthGuard.requireAccount(context)) return;
    if (!mounted) return;

    final shopId = int.tryParse(_currentRestaurant?.id ?? '');
    if (shopId == null) return;

    final newStatus = !_isFavorite;
    final messenger = ScaffoldMessenger.of(context);

    setState(() => _isFavorite = newStatus);

    try {
      await RestaurantRepository.instance.toggleShopFavorite(shopId, newStatus);
      if (mounted) {
        AppDialog.showToast(
          context,
          context.tr(newStatus ? 'wishlist.saved' : 'wishlist.removed'),
          actionLabel:
              newStatus ? context.tr('wishlist.view_action') : null,
          onAction: newStatus
              ? () => WishlistPage.open(
                    context,
                    initialTab: WishlistPage.tabRestaurants,
                  )
              : null,
        );
      }
    } catch (_) {
      if (mounted) {
        setState(() => _isFavorite = !newStatus);
        messenger.showSnackBar(
          SnackBar(
            content: Text(context.tr('common.favorite_failed')),
            backgroundColor: Colors.red,
          ),
        );
      }
    }
  }

  Future<void> _toggleFavorite(ShopFeedItemDto item) async {
    final newStatus = !(_localFavorites[item.id] ?? item.isFavorite);
    final messenger = ScaffoldMessenger.of(context);

    // Immediate local feedback
    setState(() {
      _localFavorites[item.id] = newStatus;
    });

    try {
      await RestaurantRepository.instance.toggleMenuFavorite(
        item.id,
        newStatus,
      );
    } catch (e) {
      // Rollback on error
      if (mounted) {
        setState(() {
          _localFavorites[item.id] = !newStatus;
        });
        messenger.showSnackBar(
          SnackBar(
            content: Text(context.tr('common.favorite_failed')),
            backgroundColor: Colors.red,
          ),
        );
      }
    }
  }

  /// Builds the menu region as a list of slivers, one labelled section per
  /// menu category (ordered by the categories endpoint), with the items of
  /// each category in a grid beneath its header.
  List<Widget> _buildMenuSlivers(BuildContext context) {
    final slivers = <Widget>[];
    if (_orderAvailability?.isBlocked ?? false) {
      slivers.add(
        SliverToBoxAdapter(
          child: Container(
            margin: const EdgeInsets.fromLTRB(16, 6, 16, 12),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: const Color(0xFFFFF1F2),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: const Color(0xFFFECDD3).withValues(alpha: 0.8),
                width: 1,
              ),
            ),
            child: Row(
              children: [
                Container(
                  width: 28,
                  height: 28,
                  decoration: const BoxDecoration(
                    color: Color(0xFFFEE2E2),
                    shape: BoxShape.circle,
                  ),
                  child: const Center(
                    child: Icon(
                      PhosphorIcons.infoBold,
                      size: 15,
                      color: Color(0xFFE11D48),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    _orderAvailability!.menuBrowseHint(context),
                    style: AppFonts.poppins(
                      fontSize: 12,
                      fontWeight: FontWeight.w500,
                      color: const Color(0xFF9F1239),
                      height: 1.35,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }
    if (_lastOrder.isNotEmpty) {
      slivers.add(
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.only(top: 6),
            child: LastOrderStrip(
            dishes: _lastOrder,
            liveItem: _liveMenuItem,
            orderableIds: _orderableLastOrderIds,
            canAdd: !(_orderAvailability?.isBlocked ?? false),
            addingAll: _addingAllLastOrder,
            addingIndex: _addingLastOrderIndex,
            onAddAll: _addAllLastOrder,
            onAdd: _addOneLastOrder,
            onOpen: _openLastOrderDish,
            ),
          ),
        ),
      );
    }

    if (_menuItems.isEmpty) {
      if (_isMenuLoading) return slivers;
      slivers.add(
        SliverPadding(
          padding: const EdgeInsets.only(left: 16, right: 16, top: 12),
          sliver: SliverToBoxAdapter(
            child: _menuLoadFailed
                ? _buildMenuErrorCard()
                : _buildAllEmptyCard(),
          ),
        ),
      );
      return slivers;
    }

    final groups = _buildCategoryGroups();

    // If this shop has >= 1 live flash dish, show ONE compact Obsidian Flash Strip
    // with a single shared countdown at the top of the Menu section (zero per-card timers).
    int liveFlashCount = 0;
    DateTime? earliestFlashEnd;
    for (final item in _menuItems) {
      final flash = _resolveItemFlash(item);
      if (!flash.isFlash) continue;
      liveFlashCount++;
      final end = flash.endsAt;
      if (end != null &&
          (earliestFlashEnd == null || end.isBefore(earliestFlashEnd))) {
        earliestFlashEnd = end;
      }
    }
    if (liveFlashCount > 0) {
      slivers.add(
        SliverToBoxAdapter(
          child: FlashShopCompactStrip(
            flashCount: liveFlashCount,
            earliestEndsAt: earliestFlashEnd,
            onExpired: _onFlashExpired,
          ),
        ),
      );
    }

    for (int i = 0; i < groups.length; i++) {
      final group = groups[i];
      if (group.title != null && group.title!.isNotEmpty) {
        final isFirstAfterLastOrder = i == 0 && _lastOrder.isNotEmpty;
        slivers.add(
          SliverToBoxAdapter(
            child: _buildCategoryHeader(
              group.title!,
              topPadding: isFirstAfterLastOrder ? 16.0 : 20.0,
            ),
          ),
        );
      }
      slivers.add(
        SliverPadding(
          padding: const EdgeInsets.only(left: 16, right: 16, top: 12),
          sliver: _buildMenuGrid(group.items),
        ),
      );
    }
    return slivers;
  }

  /// Groups the loaded menu items into ordered category sections. Prefers the
  /// order from the categories endpoint; falls back to the category embedded on
  /// each item (e.g. for guests), and finally to a single unlabelled section.
  List<_MenuGroup> _buildCategoryGroups() {
    final byCategory = <int, List<ShopFeedItemDto>>{};
    final uncategorized = <ShopFeedItemDto>[];
    for (final item in _menuItems) {
      final cid = item.categoryId;
      if (cid != null) {
        byCategory.putIfAbsent(cid, () => []).add(item);
      } else {
        uncategorized.add(item);
      }
    }

    if (byCategory.isEmpty) {
      return [_MenuGroup(title: null, items: List.of(_menuItems))];
    }

    final groups = <_MenuGroup>[];

    if (_categories.isNotEmpty) {
      final sorted = [..._categories]
        ..sort((a, b) {
          final ao = a.displayOrder ?? 1 << 30;
          final bo = b.displayOrder ?? 1 << 30;
          if (ao != bo) return ao.compareTo(bo);
          return a.id.compareTo(b.id);
        });
      final used = <int>{};
      for (final cat in sorted) {
        final items = byCategory[cat.id];
        if (items == null || items.isEmpty) continue;
        used.add(cat.id);
        groups.add(_MenuGroup(title: cat.displayName, items: items));
      }
      // Items whose category isn't in the categories list (edge case).
      for (final entry in byCategory.entries) {
        if (used.contains(entry.key)) continue;
        groups.add(
          _MenuGroup(title: entry.value.first.categoryName, items: entry.value),
        );
      }
    } else {
      // Fallback: order by first appearance of each category.
      for (final entry in byCategory.entries) {
        groups.add(
          _MenuGroup(title: entry.value.first.categoryName, items: entry.value),
        );
      }
    }

    if (uncategorized.isNotEmpty) {
      groups.add(_MenuGroup(title: null, items: uncategorized));
    }
    return groups;
  }

  SliverGrid _buildMenuGrid(List<ShopFeedItemDto> items) {
    return SliverGrid(
      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: MediaQuery.of(context).size.width > 600 ? 4 : 2,
        crossAxisSpacing: 16,
        mainAxisSpacing: 24,
        childAspectRatio: 0.85,
      ),
      delegate: SliverChildBuilderDelegate((context, i) {
        final item = items[i];
        final isTarget = item.id.toString() == _targetMenuItemId;
        final flash = _resolveItemFlash(item);
        final card = FoodMenuItemCard(
          id: item.id.toString(),
          restaurantId: item.shopId.toString(),
          title: item.name,
          price: item.price,
          currency: item.currency,
          imagePath: item.imageUrl ?? '',
          restaurantName: item.shopName,
          isFavorite: _localFavorites[item.id] ?? item.isFavorite,
          originalPrice: item.originalPrice,
          displayPrice: item.displayPrice,
          showRestaurantName: false,
          rating: item.rating,
          reviewCount: item.reviewCount,
          distanceKm: item.distanceKm,
          estimatedTime: item.estimatedTime,
          deliveryFee: item.deliveryFee,
          originalDeliveryFee: item.originalDeliveryFee,
          onFavoriteToggle: () => _toggleFavorite(item),
          isAvailable: item.isAvailable,
          publishStatus: item.publishStatus,
          orderAvailability: _orderAvailability,
          isHighlighted: isTarget,
          isFlash: flash.isFlash,
          flashEndsAt: flash.endsAt,
        );
        return isTarget ? Container(key: _targetMenuKey, child: card) : card;
      }, childCount: items.length),
    );
  }

  void _onFlashCacheChanged() {
    if (mounted) setState(() {});
  }

  void _onFlashExpired() {
    FlashItemsCache.instance.ensureLoaded(force: true);
    _fetchMenu(isInitial: true, silent: true);
  }

  ({bool isFlash, DateTime? endsAt}) _resolveItemFlash(ShopFeedItemDto item) {
    final now = DateTime.now();
    final dtoFlashLive = item.isFlash &&
        (item.flashEndsAt == null || item.flashEndsAt!.isAfter(now));
    final cached = FlashItemsCache.instance.metaForMenuItem(item.id);
    if (dtoFlashLive) {
      return (isFlash: true, endsAt: item.flashEndsAt ?? cached?.endsAt);
    }
    if (cached != null) {
      return (isFlash: true, endsAt: cached.endsAt);
    }
    return (isFlash: false, endsAt: null);
  }

  Widget _buildCategoryHeader(String title, {double topPadding = 14.0}) {
    return Padding(
      padding: EdgeInsets.fromLTRB(16, topPadding, 16, 0),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Container(
            width: 4,
            height: 18,
            decoration: BoxDecoration(
              gradient: AppColors.primaryGradient,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              title,
              style: AppFonts.poppins(
                fontSize: 18,
                fontWeight: FontWeight.w700,
                color: Colors.black,
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMenuErrorCard() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 30),
      child: Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Icon(
              Icons.wifi_off_rounded,
              color: Colors.grey[300],
              size: 52,
            ),
            const SizedBox(height: 16),
            Text(
              context.tr('restaurant.menu_load_failed'),
              style: AppFonts.poppins(
                fontSize: 16,
                fontWeight: FontWeight.w600,
                color: Colors.black54,
              ),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 4),
            Text(
              context.tr('restaurant.menu_load_failed_sub'),
              textAlign: TextAlign.center,
              style: AppFonts.poppins(fontSize: 12, color: Colors.grey[500]),
            ),
            const SizedBox(height: 16),
            ElevatedButton(
              onPressed: () => _loadInitialMenu(),
              style: ElevatedButton.styleFrom(
                backgroundColor: AppColors.primary,
                foregroundColor: Colors.white,
                elevation: 0,
                padding: const EdgeInsets.symmetric(
                  horizontal: 24,
                  vertical: 10,
                ),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(20),
                ),
              ),
              child: Text(
                context.tr('common.retry'),
                style: AppFonts.poppins(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: Colors.white,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildAllEmptyCard() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 30),
      child: Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Icon(
              Icons.restaurant_menu_rounded,
              color: Colors.grey[200],
              size: 56,
            ),
            const SizedBox(height: 16),
            Text(
              context.tr('restaurant.no_menu'),
              style: AppFonts.poppins(
                fontSize: 16,
                fontWeight: FontWeight.w600,
                color: Colors.black54,
              ),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 4),
            Text(
              context.tr('restaurant.no_menu_sub'),
              textAlign: TextAlign.center,
              style: AppFonts.poppins(fontSize: 12, color: Colors.grey[400]),
            ),
          ],
        ),
      ),
    );
  }
}

/// A single menu category section: a [title] header (null = no header) and the
/// items that belong to it.
class _MenuGroup {
  final String? title;
  final List<ShopFeedItemDto> items;

  _MenuGroup({required this.title, required this.items});
}

