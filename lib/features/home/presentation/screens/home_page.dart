import 'package:flutter/foundation.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mytogetherapp/core/theme/app_fonts.dart';
import '../../../../core/theme/app_colors.dart';
import 'package:flutter_native_splash/flutter_native_splash.dart';
import '../widgets/category_card.dart';
import 'package:mytogetherapp/features/home/presentation/widgets/todays_overview_section.dart';
import '../widgets/restaurants_nearby_section.dart';
import '../widgets/flash_events_section.dart';
import '../widgets/top_places_nearby_section.dart';
import '../../../../core/utils/navigation_controller.dart';
import '../../data/models/banner_image_dto.dart';
import 'package:cached_network_image/cached_network_image.dart';
import '../widgets/image_skeleton_loader.dart';
import '../../data/repositories/restaurant_repository.dart';
import 'package:mytogetherapp/core/network/api_client.dart';
import 'package:mytogetherapp/features/notifications/data/repositories/notification_repository.dart';
import 'package:mytogetherapp/features/announcements/data/repositories/announcement_repository.dart';
import 'package:mytogetherapp/features/food/presentation/screens/food_search_page.dart';
import 'package:mytogetherapp/features/visa/presentation/screens/other_services_page.dart';
import 'package:mytogetherapp/core/auth/guest_auth_guard.dart';
import 'package:mytogetherapp/features/auth/presentation/screens/auth_entry_page.dart';
import 'package:mytogetherapp/features/currency_exchange/presentation/screens/currency_exchange_page.dart';
import 'package:mytogetherapp/features/visa/presentation/screens/visa_page.dart';
import 'places_list_page.dart';
import 'package:mytogetherapp/features/marketplace/presentation/marketplace_page.dart';
import 'package:mytogetherapp/features/cart/presentation/widgets/active_order_bar.dart';
import 'package:mytogetherapp/core/auth/auth_service.dart';
import 'package:mytogetherapp/core/localization/app_translations.dart';
import 'package:mytogetherapp/core/localization/locale_controller.dart';
import 'package:mytogetherapp/features/cart/data/coupon_service.dart';
import 'package:mytogetherapp/features/coupons/presentation/widgets/coupon_details_sheet.dart';
import 'package:mytogetherapp/features/coupons/presentation/widgets/home_coupon_banner_card.dart';
import '../../../../core/presentation/widgets/notification_bell.dart';
import '../widgets/trending_news_section.dart';
import '../../../../core/presentation/widgets/search_box_trigger.dart';
import '../../data/new_user_free_delivery.dart';
import '../../data/home_badge_prefs.dart';
class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> with WidgetsBindingObserver {
  late PageController _bannerController;
  Timer? _bannerTimer;
  // Notifiers keep high-frequency UI changes (scroll, carousels, title swap)
  // from rebuilding this entire ~1000 line page.
  final ValueNotifier<int> _currentBannerIndex = ValueNotifier<int>(0);
  late PageController _promoController;
  Timer? _promoTimer;
  final ValueNotifier<int> _currentPromoIndex = ValueNotifier<int>(0);
  late ScrollController _scrollController;
  final ValueNotifier<double> _headerOpacity = ValueNotifier<double>(0.0);

  List<BannerImageDto> _topBanners = [];
  List<BannerImageDto> _bottomBanners = [];
  List<CouponModel> _bannerCoupons = [];
  bool _isLoadingBanners = true;
  bool? _hasLiveFlashDeals;

  bool get _showCouponBanner => _bannerCoupons.isNotEmpty;
  int get _activeBannerCount =>
      _showCouponBanner ? _bannerCoupons.length : _topBanners.length;
  String? _bgImageUrl;
  String? _bgThemeName;
  int _refreshKey = 0;
  int _flashVisit = 0;
  bool _homeTabHidden = false;
  DateTime? _lastResumeRefreshAt;
  Timer? _titleTimer;
  final ValueNotifier<bool> _showThemeNameInAppBar = ValueNotifier<bool>(false);
  bool _newUserFreeApplied = NewUserFreeDeliveryOffer.instance.applies;
  bool _showOtherServicesBadge = false;
  bool _showCurrencyBadge = false;
  bool _showVisaBadge = false;
  bool _showMarketplaceBadge = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _scrollController = ScrollController()..addListener(_onScroll);
    _bannerController = PageController(initialPage: 10000);
    _promoController = PageController(initialPage: 10000);

    // Dismiss any leftover keyboard from auth/onboarding
    WidgetsBinding.instance.addPostFrameCallback((_) {
      FocusManager.instance.primaryFocus?.unfocus();
    });

    // Forcefully remove splash screen after 3 seconds to prevent getting stuck
    Future.delayed(const Duration(seconds: 3), () {
      FlutterNativeSplash.remove();
    });

    if (NavigationController.instance.currentIndex.value == 0) {
      _startTimers();
    }
    NavigationController.instance.currentIndex.addListener(_onTabVisibilityChanged);

    _loadBadgeVisibility();

    NotificationRepository().getUnreadCount();
    AnnouncementRepository().getUnreadCount();
    _fetchBanners();

    // Double-tap same bottom tab → scroll to top + refresh
    NavigationController.instance.tabScrollToTopRequest.addListener(
      _onScrollToTopRequested,
    );
    NewUserFreeDeliveryOffer.instance.addListener(_onNewUserOfferChanged);
  }

  /// Starts the carousel / title timers (no-op if already running).
  void _startTimers() {
    _bannerTimer ??= Timer.periodic(const Duration(seconds: 4), (Timer timer) {
      if (_bannerController.hasClients && _activeBannerCount > 1) {
        _bannerController.nextPage(
          duration: const Duration(milliseconds: 350),
          curve: Curves.easeIn,
        );
      }
    });

    _promoTimer ??= Timer.periodic(const Duration(seconds: 5), (Timer timer) {
      if (_promoController.hasClients && _bottomBanners.length > 1) {
        _promoController.nextPage(
          duration: const Duration(milliseconds: 500),
          curve: Curves.easeInOut,
        );
      }
    });

    _titleTimer ??= Timer.periodic(const Duration(seconds: 4), (Timer timer) {
      if (mounted && _bgThemeName != null && _bgThemeName!.trim().isNotEmpty) {
        _showThemeNameInAppBar.value = !_showThemeNameInAppBar.value;
      }
    });
  }

  void _stopTimers() {
    _bannerTimer?.cancel();
    _promoTimer?.cancel();
    _titleTimer?.cancel();
    _bannerTimer = null;
    _promoTimer = null;
    _titleTimer = null;
  }

  /// Home stays alive inside the tab IndexedStack, so only animate while the
  /// Home tab is actually the selected one.
  void _onTabVisibilityChanged() {
    if (!mounted) return;
    if (NavigationController.instance.currentIndex.value == 0) {
      _startTimers();
      if (_homeTabHidden) {
        setState(() {
          _homeTabHidden = false;
        });
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) setState(() => _flashVisit++);
        });
      }
    } else {
      if (!_homeTabHidden) {
        setState(() => _homeTabHidden = true);
      }
      _stopTimers();
    }
  }

  void _onNewUserOfferChanged() {
    final next = NewUserFreeDeliveryOffer.instance.applies;
    if (!mounted || next == _newUserFreeApplied) return;
    _newUserFreeApplied = next;
    RestaurantRepository.instance.clearCache();
    setState(() => _refreshKey++);
  }

  Future<void> _loadBadgeVisibility() async {
    try {
      final visitedMarketplace = await HomeBadgePrefs.hasVisitedMarketplace();
      final shouldShow = await HomeBadgePrefs.shouldShowHomeBadges();
      if (!shouldShow) {
        if (mounted) {
          setState(() {
            _showOtherServicesBadge = false;
            _showCurrencyBadge = false;
            _showVisaBadge = false;
            _showMarketplaceBadge = !visitedMarketplace;
          });
        }
        return;
      }

      final visitedOther = await HomeBadgePrefs.hasVisitedOtherServices();
      final visitedCurrency = await HomeBadgePrefs.hasVisitedCurrency();
      final visitedVisa = await HomeBadgePrefs.hasVisitedVisa();

      if (mounted) {
        setState(() {
          _showOtherServicesBadge = !visitedOther;
          _showCurrencyBadge = !visitedCurrency;
          _showVisaBadge = !visitedVisa;
          _showMarketplaceBadge = !visitedMarketplace;
        });
      }

      // Mark badges as seen so returning users will not see them on subsequent sessions
      await HomeBadgePrefs.markHomeBadgesSeen();
    } catch (e) {
      if (kDebugMode) debugPrint('home_page.dart: badge load error: $e');
    }
  }

  void _onOtherServicesTapped() {
    if (_showOtherServicesBadge) {
      setState(() => _showOtherServicesBadge = false);
      HomeBadgePrefs.markVisitedOtherServices();
    }
  }

  void _onCurrencyTapped() {
    if (_showCurrencyBadge) {
      setState(() => _showCurrencyBadge = false);
      HomeBadgePrefs.markVisitedCurrency();
    }
  }

  void _onVisaTapped() {
    if (_showVisaBadge) {
      setState(() => _showVisaBadge = false);
      HomeBadgePrefs.markVisitedVisa();
    }
  }

  void _onMarketplaceTapped() {
    if (_showMarketplaceBadge) {
      setState(() => _showMarketplaceBadge = false);
      HomeBadgePrefs.markVisitedMarketplace();
    }
  }

  void _onScrollToTopRequested() {
    if (NavigationController.instance.tabScrollToTopRequest.value != 0) return;
    if (!mounted) return;
    // Scroll to top with smooth animation
    if (_scrollController.hasClients) {
      _scrollController.animateTo(
        0,
        duration: const Duration(milliseconds: 400),
        curve: Curves.easeOutCubic,
      );
    }
    // Refresh data
    RestaurantRepository.instance.clearCache();
    setState(() {
      _isLoadingBanners = true;
      _refreshKey++;
    });
    _fetchBanners();
  }

  Future<List<CouponModel>> _fetchActiveBannerCoupons() async {
    if (!AuthService().isLoggedIn) return const [];
    for (int attempt = 0; attempt < 2; attempt++) {
      try {
        final coupons = await CouponService.instance.fetchAllCoupons(size: 20);
        final now = DateTime.now();
        final active = coupons.where((c) {
          if (!c.isUsable || c.isExpired) return false;
          final until = c.validUntil?.toLocal();
          if (until != null && !until.isAfter(now)) return false;
          return true;
        }).toList();

        // Prioritize soon-expiring deals first (urgency), then VIP (early bird
        // / referral), preserving backend order within each tier.
        int tierOf(CouponModel c) {
          final until = c.validUntil?.toLocal();
          if (until != null && until.difference(now).inHours <= 72) return 0;
          if (c.isEarlyBird || c.isReferral) return 1;
          return 2;
        }

        final indexed = active.asMap().entries.toList()
          ..sort((a, b) {
            final diff = tierOf(a.value).compareTo(tierOf(b.value));
            return diff != 0 ? diff : a.key.compareTo(b.key);
          });
        return indexed.map((e) => e.value).toList();
      } catch (_) {
        if (attempt == 1) return const [];
      }
    }
    return const [];
  }

  Future<void> _fetchBanners() async {
    try {
      final (
        topBanners,
        bottomBanners,
        bgThemeData,
        isFridayFreeDeliveryActive,
        activeCoupons,
      ) = await (
        RestaurantRepository.instance
            .getBanners(position: 'Promotions')
            .catchError((_) => <BannerImageDto>[]),
        RestaurantRepository.instance
            .getBanners(position: 'Ads')
            .catchError((_) => <BannerImageDto>[]),
        RestaurantRepository.instance
            .getBackgroundTheme()
            .catchError((_) => null),
        _fetchFridayFreeDeliveryActive(),
        _fetchActiveBannerCoupons(),
      ).wait;

      final List<BannerImageDto> activeTopBanners = List.from(topBanners);
      if (isFridayFreeDeliveryActive) {
        // Show attached Friday Free Delivery banner (best quality WebP)
        activeTopBanners.insert(
          0,
          BannerImageDto(
            id: -777,
            nameEn: 'Friday Free Delivery',
            nameMm: 'သောကြာနေ့ ပို့ဆောင်ခ အခမဲ့',
            nameTh: 'ส่งฟรีวันศุกร์',
            descriptionEn:
                'Enjoy free delivery on your favorite food and orders today! Platform-wide free delivery campaign.',
            descriptionMm:
                'ယနေ့အတွက် သင်နှစ်သက်ရာ အစားအသောက်များကို ပို့ဆောင်ခ အခမဲ့ဖြင့် မှာယူလိုက်ပါ။',
            descriptionTh:
                'เพลิดเพลินกับบริการจัดส่งฟรีสำหรับอาหารและคำสั่งซื้อที่คุณชื่นชอบวันนี้!',
            imageUrl: 'assets/images/friday_free_delivery.webp',
            position: 'Promotions',
            status: 'ACTIVE',
            displayOrder: -999,
          ),
        );
      }

      if (mounted) {
        final activeCount = activeCoupons.isNotEmpty
            ? activeCoupons.length
            : activeTopBanners.length;
        if (activeCount > 0) {
          final currentPage = _bannerController.hasClients
              ? (_bannerController.page?.round() ?? 10000)
              : 10000;
          _currentBannerIndex.value = currentPage % activeCount;
        } else {
          _currentBannerIndex.value = 0;
        }

        if (bottomBanners.isNotEmpty) {
          final currentPromoPage = _promoController.hasClients
              ? (_promoController.page?.round() ?? 10000)
              : 10000;
          _currentPromoIndex.value = currentPromoPage % bottomBanners.length;
        } else {
          _currentPromoIndex.value = 0;
        }

        setState(() {
          _topBanners = activeTopBanners;
          _bottomBanners = bottomBanners;
          _bannerCoupons = activeCoupons;
          if (bgThemeData != null) {
            _bgImageUrl = bgThemeData['url'];
            _bgThemeName = bgThemeData['name'];
          }
          _isLoadingBanners = false;
        });

        // After setting state, precache the first image of each to ensure they are ready
        // then remove splash
        _removeSplashAfterImagesLoaded();
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _isLoadingBanners = false;
        });
        FlutterNativeSplash.remove(); // Remove even on error
      }
    }
  }

  Future<bool> _fetchFridayFreeDeliveryActive() async {
    try {
      final response = await ApiClient().dio.get(
        '${ApiClient.apiPrefix}/free-delivery/status',
      );
      final body = response.data;
      final data = body is Map && body['data'] is Map ? body['data'] : body;
      return data?['isActive'] == true || data?['isEnabled'] == true;
    } catch (_) {
      return false;
    }
  }

  Future<void> _removeSplashAfterImagesLoaded() async {
    try {
      final List<Future> precacheTasks = [];

      if (_showCouponBanner) {
        final firstShopId = _bannerCoupons.first.resolvedShopId;
        if (firstShopId != null) {
          precacheTasks.add(() async {
            final media = await CouponService.instance.fetchShopMedia(firstShopId);
            if (!mounted) return;
            final bannerUrl = media?.bannerUrl;
            if (bannerUrl != null && bannerUrl.isNotEmpty) {
              await precacheImage(
                CachedNetworkImageProvider(bannerUrl),
                context,
              );
            }
          }());
        }
      } else if (_topBanners.isNotEmpty) {
        final firstTop = _topBanners.first.image;
        if (!firstTop.startsWith('assets/')) {
          precacheTasks.add(
            precacheImage(
              CachedNetworkImageProvider(_getImageUrl(firstTop)),
              context,
            ),
          );
        }
      }

      // Wait for at most 2 seconds for images to load, then remove splash anyway
      await Future.wait(
        precacheTasks,
      ).timeout(const Duration(seconds: 2), onTimeout: () => []);
    } catch (_) {
      // Ignore errors in precaching
    } finally {
      FlutterNativeSplash.remove();
    }
  }

  String _getImageUrl(String path) {
    if (path.startsWith('http')) return path;
    return '${ApiClient.baseUrl}/$path';
  }

  void _onScroll() {
    final double offset = _scrollController.offset;
    final double newOpacity = (offset / 80).clamp(0.0, 1.0);
    // ValueNotifier ignores equal values, so no extra rebuilds.
    _headerOpacity.value = newOpacity;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    // Refresh discount/nearby sections when the app resumes so admin changes
    // show up — but debounce: on web, tab visibility can fire resumed/inactive
    // in quick succession and was reloading every section repeatedly.
    if (state == AppLifecycleState.resumed && mounted) {
      final now = DateTime.now();
      if (_lastResumeRefreshAt != null &&
          now.difference(_lastResumeRefreshAt!) < const Duration(seconds: 30)) {
        return;
      }
      _lastResumeRefreshAt = now;
      RestaurantRepository.instance.clearCache();
      setState(() => _refreshKey++);
      _fetchBanners();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _stopTimers();
    NavigationController.instance.currentIndex.removeListener(_onTabVisibilityChanged);
    _bannerController.dispose();
    _promoController.dispose();
    _scrollController.dispose();
    _currentBannerIndex.dispose();
    _currentPromoIndex.dispose();
    _headerOpacity.dispose();
    _showThemeNameInAppBar.dispose();
    NavigationController.instance.tabScrollToTopRequest.removeListener(
      _onScrollToTopRequested,
    );
    NewUserFreeDeliveryOffer.instance.removeListener(_onNewUserOfferChanged);
    super.dispose();
  }

  void _showBannerModal(BannerImageDto banner) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (context) {
        return Container(
          height: MediaQuery.of(context).size.height * 0.92,
          decoration: const BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Drag handle
              Center(
                child: Container(
                  margin: const EdgeInsets.only(top: 12, bottom: 16),
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: Colors.grey.shade300,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              // Image taking original aspect ratio with bottom fade overlay
              Stack(
                children: [
                  ClipRRect(
                    borderRadius: const BorderRadius.vertical(top: Radius.circular(12)),
                    child: banner.image.startsWith('assets/')
                        ? Image.asset(
                            banner.image,
                            width: double.infinity,
                            fit: BoxFit.contain,
                          )
                        : CachedNetworkImage(memCacheWidth: 1080, 
                            imageUrl: _getImageUrl(banner.image),
                            width: double.infinity,
                            fit: BoxFit.contain,
                            placeholder: (context, url) =>
                                const ImageSkeletonLoader(showLogo: true),
                            errorWidget: (context, url, error) => Container(
                              height: 200,
                              color: AppColors.primary,
                              alignment: Alignment.center,
                              child: const Icon(Icons.broken_image, color: Colors.white),
                            ),
                          ),
                  ),
                  Positioned(
                    bottom: 0,
                    left: 0,
                    right: 0,
                    height: 80,
                    child: Container(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [
                            Colors.white.withValues(alpha: 0.0),
                            Colors.white,
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              // Expanded area for the rest of the content (Title/Link)
              Expanded(
                child: SingleChildScrollView(
                  child: Padding(
                    padding: const EdgeInsets.all(20.0),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          banner.nameMm ?? banner.nameEn ?? context.tr('home.promotions'),
                          style: AppFonts.poppins(
                            fontSize: 18,
                            fontWeight: FontWeight.bold,
                            color: Colors.black87,
                          ),
                        ),
                        if ((banner.descriptionMm ?? banner.descriptionEn) != null) ...[
                          const SizedBox(height: 10),
                          Text(
                            banner.descriptionMm ?? banner.descriptionEn ?? '',
                            style: AppFonts.poppins(
                              fontSize: 14,
                              color: Colors.black54,
                              height: 1.6,
                            ),
                          ),
                        ],
                        // Link text removed per user request
                        const SizedBox(height: 16),
                      ],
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

  Widget _buildBannerDots(int count, int currentIndex) {
    const int maxVisibleDots = 8;
    if (count <= maxVisibleDots) {
      return Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: List.generate(
          count,
          (index) => AnimatedContainer(
            duration: const Duration(milliseconds: 300),
            margin: const EdgeInsets.symmetric(horizontal: 4),
            width: currentIndex == index ? 20 : 8,
            height: 8,
            decoration: BoxDecoration(
              gradient: currentIndex == index
                  ? AppColors.primaryGradient
                  : null,
              color: currentIndex != index
                  ? AppColors.primary.withValues(alpha: 0.2)
                  : null,
              borderRadius: BorderRadius.circular(4),
            ),
          ),
        ),
      );
    }

    const int windowSize = 5;
    final int start = (currentIndex - windowSize ~/ 2).clamp(
      0,
      count - windowSize,
    );
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        ...List.generate(windowSize, (offset) {
          final index = start + offset;
          final isActive = index == currentIndex;
          return AnimatedContainer(
            duration: const Duration(milliseconds: 300),
            margin: const EdgeInsets.symmetric(horizontal: 3),
            width: isActive ? 18 : 7,
            height: 7,
            decoration: BoxDecoration(
              gradient: isActive ? AppColors.primaryGradient : null,
              color: isActive ? null : AppColors.primary.withValues(alpha: 0.2),
              borderRadius: BorderRadius.circular(4),
            ),
          );
        }),
        const SizedBox(width: 8),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1.5),
          decoration: BoxDecoration(
            color: Colors.black.withValues(alpha: 0.35),
            borderRadius: BorderRadius.circular(10),
          ),
          child: Text(
            '${currentIndex + 1}/$count',
            style: AppFonts.poppins(
              fontSize: 10,
              fontWeight: FontWeight.w600,
              color: Colors.white,
              height: 1.2,
            ),
          ),
        ),
      ],
    );
  }

  /// Second promo banner (`Ads` position) shown below Categories ONLY when no
  /// Flash card / live flash drop is currently active on HomePage.
  Widget _buildSecondPromoBannerSection(BuildContext context) {
    final bannerHeight = MediaQuery.of(context).size.width > 600 ? 280.0 : 150.0;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      child: Column(
        children: [
          Container(
            height: bannerHeight,
            width: double.infinity,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(20),
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(18),
              child: PageView.builder(
                controller: _promoController,
                onPageChanged: (index) {
                  if (_bottomBanners.isEmpty) return;
                  _currentPromoIndex.value = index % _bottomBanners.length;
                },
                itemBuilder: (context, index) {
                  if (_isLoadingBanners) {
                    return const ImageSkeletonLoader(showLogo: true);
                  }
                  if (_bottomBanners.isEmpty) {
                    return const SizedBox.shrink();
                  }
                  final realIndex = index % _bottomBanners.length;
                  final banner = _bottomBanners[realIndex];
                  return GestureDetector(
                    onTap: () => _showBannerModal(banner),
                    child: CachedNetworkImage(
                      fadeInDuration: Duration.zero,
                      fadeOutDuration: Duration.zero,
                      imageUrl: _getImageUrl(banner.image),
                      memCacheWidth: 1000,
                      fit: BoxFit.cover,
                      width: double.infinity,
                      placeholder: (context, url) =>
                          const ImageSkeletonLoader(showLogo: true),
                      errorWidget: (context, url, error) => Container(
                        color: AppColors.primary,
                        alignment: Alignment.center,
                        child: const Icon(
                          Icons.broken_image,
                          color: Colors.white,
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
          const SizedBox(height: 12),
          if (!_isLoadingBanners && _bottomBanners.length > 1)
            ValueListenableBuilder<int>(
              valueListenable: _currentPromoIndex,
              builder: (context, currentIndex, _) =>
                  _buildBannerDots(_bottomBanners.length, currentIndex),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.dark.copyWith(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: Brightness.dark, // Android
        statusBarBrightness: Brightness.light, // iOS
      ),
      child: Scaffold(
        backgroundColor: Colors.white, // White background
        body: Stack(
          children: [
            // Fixed Header (Title & Background)
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              bottom: 0, // Set to 100% height (full screen)
              child: Container(
                decoration: BoxDecoration(
                  image: (_bgImageUrl != null && _bgImageUrl!.isNotEmpty)
                      ? DecorationImage(
                          image: CachedNetworkImageProvider(_bgImageUrl!),
                          fit: BoxFit.cover,
                          alignment: Alignment.topCenter,
                        )
                      : const DecorationImage(
                          image: AssetImage('assets/images/top-bannner.jpg'),
                          fit: BoxFit.cover,
                          alignment: Alignment.topCenter,
                        ),
                ),
              ),
            ),

            // Scrollable Content
            Positioned.fill(
              child: RefreshIndicator(
                onRefresh: () async {
                  RestaurantRepository.instance.clearCache();
                  setState(() {
                    _isLoadingBanners = true;
                    _refreshKey++;
                  });
                  await _fetchBanners();
                },
                  color: AppColors.primary,
                  displacement: MediaQuery.of(context).padding.top + 60,
                  child: SingleChildScrollView(
                    controller: _scrollController,
                    physics: const BouncingScrollPhysics(
                      parent: AlwaysScrollableScrollPhysics(),
                    ),
                    child: Column(
                    children: [
                      SizedBox(
                        height: MediaQuery.of(context).padding.top + 90,
                      ), // Push content below fixed header

                      // Search Bar
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 20.0),
                        child: SearchBoxTrigger(
                          hintText: context.tr('home.search_hint'),
                          isGlassStyle: true,
                          onTap: () => Navigator.push(
                            context,
                            MaterialPageRoute(
                              builder: (_) => const FoodSearchPage(),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 20),

                      // Banner Carousel (shows dark-luxury coupon hero cards when
                      // active coupons exist; falls back to default top banner)
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 20.0),
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 240),
                          curve: Curves.easeOutCubic,
                          height: _showCouponBanner
                              ? (MediaQuery.of(context).size.width > 600
                                    ? 214
                                    : 176)
                              : (MediaQuery.of(context).size.width > 600
                                    ? 220
                                    : 120),
                          width: double.infinity,
                          child: PageView.builder(
                            controller: _bannerController,
                            physics: _activeBannerCount <= 1
                                ? const NeverScrollableScrollPhysics()
                                : const PageScrollPhysics(),
                            onPageChanged: (index) {
                              if (_activeBannerCount == 0) return;
                              _currentBannerIndex.value =
                                  index % _activeBannerCount;
                            },
                            itemBuilder: (context, index) {
                              if (_isLoadingBanners) {
                                return ClipRRect(
                                  borderRadius: BorderRadius.circular(16),
                                  child: const ImageSkeletonLoader(
                                    showLogo: true,
                                  ),
                                );
                              }
                              if (_showCouponBanner) {
                                final realIndex =
                                    index % _bannerCoupons.length;
                                final coupon = _bannerCoupons[realIndex];
                                return HomeCouponBannerCard(
                                  key: ValueKey(
                                    'home_hero_coupon_${coupon.id}',
                                  ),
                                  coupon: coupon,
                                  animate: !_homeTabHidden,
                                  onTap: () =>
                                      CouponDetailsSheet.show(context, coupon),
                                );
                              }
                              if (_topBanners.isEmpty) {
                                return ClipRRect(
                                  borderRadius: BorderRadius.circular(16),
                                  child: Image.asset(
                                    'assets/images/food_game_banner_bg.png',
                                    fit: BoxFit.cover,
                                    width: double.infinity,
                                    errorBuilder: (_, _, _) => Container(
                                      color: Colors.grey.shade100,
                                      alignment: Alignment.center,
                                      child: const Icon(
                                        Icons.image_not_supported,
                                        color: Colors.grey,
                                      ),
                                    ),
                                  ),
                                );
                              }
                              final realIndex = index % _topBanners.length;
                              final banner = _topBanners[realIndex];
                              final image = banner.image;
                              return ClipRRect(
                                borderRadius: BorderRadius.circular(16),
                                child: image.startsWith('assets/')
                                    ? GestureDetector(
                                        onTap: () => _showBannerModal(banner),
                                        child: Image.asset(
                                          image,
                                          fit: BoxFit.cover,
                                          width: double.infinity,
                                        ),
                                      )
                                    : GestureDetector(
                                        onTap: () => _showBannerModal(banner),
                                        child: CachedNetworkImage(
                                          fadeInDuration: Duration.zero,
                                          fadeOutDuration: Duration.zero,
                                          imageUrl: _getImageUrl(image),
                                          memCacheWidth: 1000,
                                          fit: BoxFit.cover,
                                          placeholder: (context, url) =>
                                              const ImageSkeletonLoader(
                                                showLogo: true,
                                              ),
                                          errorWidget: (context, url, error) =>
                                              Container(
                                                color: AppColors.primary,
                                                alignment: Alignment.center,
                                                child: const Icon(
                                                  Icons.broken_image,
                                                  color: Colors.white,
                                                ),
                                              ),
                                        ),
                                      ),
                              );
                            },
                          ),
                        ),
                      ),
                      const SizedBox(height: 12),
                      // Dots Indicator
                      if (!_isLoadingBanners && _activeBannerCount > 0)
                        ValueListenableBuilder<int>(
                          valueListenable: _currentBannerIndex,
                          builder: (context, currentIndex, _) =>
                              _buildBannerDots(
                                _activeBannerCount,
                                currentIndex % _activeBannerCount,
                              ),
                        ),

                      const SizedBox(
                        height: 10,
                      ), // Added back small spacer for better rhythm
                      // Main White Section (Category Grid & Below)
                      Container(
                        width: double.infinity,
                        decoration: const BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.vertical(
                            top: Radius.circular(32),
                          ),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Padding(
                              padding: const EdgeInsets.fromLTRB(15, 0, 15, 12),
                              child: GridView.count(
                                padding: const EdgeInsets.only(top: 16),
                                shrinkWrap: true,
                                physics: const NeverScrollableScrollPhysics(),
                                crossAxisCount:
                                    MediaQuery.of(context).size.width > 600
                                    ? 6
                                    : 3,
                                mainAxisSpacing: 8,
                                crossAxisSpacing: 8,
                                childAspectRatio: 0.95,
                                children: [
                                  CategoryCard(
                                    title: context.tr('home.category_food'),
                                    assetPath:
                                        'assets/images/services/food_3d.png',
                                    onTap: () => NavigationController.instance
                                        .goToFoodTab(),
                                  ),
                                  CategoryCard(
                                    title: context.tr('home.category_other_services'),
                                    assetPath:
                                        'assets/images/services/thai_law_3d.png',
                                    badgeText: _showOtherServicesBadge ? 'NEW' : null,
                                    isAnimatedBadge: _showOtherServicesBadge,
                                    onTap: () {
                                      _onOtherServicesTapped();
                                      Navigator.push(
                                        context,
                                        MaterialPageRoute(
                                          builder: (context) =>
                                              const OtherServicesPage(),
                                        ),
                                      );
                                    },
                                  ),
                                  CategoryCard(
                                    title: context.tr('home.category_currency'),
                                    assetPath:
                                        'assets/images/services/exchange_3d.png',
                                    badgeText: _showCurrencyBadge ? 'UPDATED' : null,
                                    isAnimatedBadge: _showCurrencyBadge,
                                    onTap: () {
                                      _onCurrencyTapped();
                                      if (GuestAuthGuard.isGuest) {
                                        Navigator.push(
                                          context,
                                          MaterialPageRoute(
                                            builder: (context) =>
                                                const AuthEntryPage(),
                                          ),
                                        );
                                        return;
                                      }
                                      Navigator.push(
                                        context,
                                        MaterialPageRoute(
                                          builder: (context) =>
                                              const CurrencyExchangePage(),
                                        ),
                                      );
                                    },
                                  ),
                                  CategoryCard(
                                    title: context.tr('home.category_visa'),
                                    assetPath:
                                        'assets/images/services/visa_3d.png',
                                    badgeText: _showVisaBadge ? 'UPDATED' : null,
                                    isAnimatedBadge: _showVisaBadge,
                                    onTap: () {
                                      _onVisaTapped();
                                      Navigator.push(
                                        context,
                                        MaterialPageRoute(
                                          builder: (context) => const VisaPage(),
                                        ),
                                      );
                                    },
                                  ),
                                  CategoryCard(
                                    title: context.tr('home.category_places'),
                                    assetPath:
                                        'assets/images/services/places_3d.png',
                                    onTap: () => Navigator.push(
                                      context,
                                      MaterialPageRoute(
                                        builder: (context) =>
                                            const PlacesListPage(),
                                      ),
                                    ),
                                  ),
                                  CategoryCard(
                                    title: context.tr('home.category_marketplace'),
                                    assetPath:
                                        'assets/images/services/box.png',
                                    badgeText:
                                        _showMarketplaceBadge ? 'NEW' : null,
                                    isAnimatedBadge: _showMarketplaceBadge,
                                    onTap: () {
                                      if (GuestAuthGuard.isGuest) {
                                        Navigator.push(
                                          context,
                                          MaterialPageRoute(
                                            builder: (context) =>
                                                const AuthEntryPage(),
                                          ),
                                        );
                                        return;
                                      }
                                      _onMarketplaceTapped();
                                      Navigator.push(
                                        context,
                                        MaterialPageRoute(
                                          builder: (context) =>
                                              const MarketplacePage(),
                                        ),
                                      );
                                    },
                                  ),
                                ],
                              ),
                            ),

                            FlashEventsSection(
                              key: ValueKey('flash_${_refreshKey}_$_flashVisit'),
                              radiusKm: 20,
                              // Restaurants Nearby already leaves 48 above its title.
                              gapBelow: 8,
                              onHasLiveDealsChanged: (hasLive) {
                                if (!mounted || _hasLiveFlashDeals == hasLive) {
                                  return;
                                }
                                setState(() => _hasLiveFlashDeals = hasLive);
                              },
                            ),
                            if (_hasLiveFlashDeals == false &&
                                (_isLoadingBanners || _bottomBanners.isNotEmpty))
                              _buildSecondPromoBannerSection(context),
                            RestaurantsNearbySection(
                              key: ValueKey('nearby_$_refreshKey'),
                            ),
                            TopPlacesNearbySection(
                              key: ValueKey('places_$_refreshKey'),
                            ),
                            const SizedBox(height: 40), // Increased spacing
                            // PopularBrandsSection(
                            //   key: ValueKey('brands_$_refreshKey'),
                            // ),
                            TodaysOverviewSection(
                              key: ValueKey('overview_$_refreshKey'),
                            ),
                            // News is not offered for Thai users (the News tab is
                            // hidden too), so skip the section and its API call.
                            if (LocaleController.instance.language.code != 'th') ...[
                              const SizedBox(height: 24),
                              TrendingNewsSection(
                                key: ValueKey('news_$_refreshKey'),
                              ),
                            ],
                            const SizedBox(height: 40),
                            Center(
                              child: Text(
                                context.tr('food.end_of_list'),
                                style: AppFonts.poppins(
                                  color: Colors.grey.withValues(alpha: 0.5),
                                  fontSize: 12,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ),
                            const SizedBox(height: 40),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),

            // Fixed Header
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: ValueListenableBuilder<double>(
               valueListenable: _headerOpacity,
               builder: (context, headerOpacity, _) => AnimatedContainer(
                duration: const Duration(milliseconds: 100),
                decoration: BoxDecoration(
                  boxShadow: headerOpacity > 0.8
                      ? [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.1),
                            blurRadius: 10,
                            offset: const Offset(0, 2),
                          ),
                        ]
                      : [],
                ),
                child: ClipRect(
                  child: Stack(
                    children: [
                      Positioned(
                        top: 0,
                        left: 0,
                        right: 0,
                        child: Opacity(
                          opacity: headerOpacity,
                          child: SizedBox(
                            width: MediaQuery.of(context).size.width,
                            height: MediaQuery.of(context).size.height,
                            child: Container(
                              decoration: BoxDecoration(
                                image: (_bgImageUrl != null && _bgImageUrl!.isNotEmpty)
                                    ? DecorationImage(
                                        image: CachedNetworkImageProvider(_bgImageUrl!),
                                        fit: BoxFit.cover,
                                        alignment: Alignment.topCenter,
                                      )
                                    : const DecorationImage(
                                        image: AssetImage('assets/images/top-bannner.jpg'),
                                        fit: BoxFit.cover,
                                        alignment: Alignment.topCenter,
                                      ),
                              ),
                            ),
                          ),
                        ),
                      ),
                      Container(
                        padding: EdgeInsets.only(
                          top: MediaQuery.of(context).padding.top + 2,
                          bottom: 6,
                        ),
                        // Top Row: Gift Icon, Logo, Notification Bell
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 20.0),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              // App Icon (Top Left)
                              Image.asset(
                                'assets/images/app_icon_small.png',
                                width: 34,
                                height: 34,
                              ),
                              // Logo (Center)
                              Row(
                                children: [
                                  Padding(
                                    padding: const EdgeInsets.only(top: 4),
                                    child: ShaderMask(
                                      shaderCallback: (bounds) =>
                                          AppColors.primaryGradient.createShader(bounds),
                                      child: ValueListenableBuilder<bool>(
                                       valueListenable: _showThemeNameInAppBar,
                                       builder: (context, showThemeName, _) {
                                        final hasTheme = _bgThemeName != null &&
                                            _bgThemeName!.trim().isNotEmpty;
                                        return AnimatedSwitcher(
                                        duration: const Duration(milliseconds: 800),
                                        transitionBuilder: (Widget child, Animation<double> animation) {
                                          return FadeTransition(
                                            opacity: animation,
                                            child: SlideTransition(
                                              position: Tween<Offset>(
                                                begin: const Offset(0.0, 0.2),
                                                end: Offset.zero,
                                              ).animate(animation),
                                              child: child,
                                            ),
                                          );
                                        },
                                        child: Text(
                                          showThemeName && hasTheme
                                              ? _bgThemeName!
                                              : context.tr('home.brand_name'),
                                          key: ValueKey<bool>(showThemeName),
                                          style: AppFonts.poppins(
                                            fontWeight: FontWeight.w700,
                                            fontSize: (showThemeName && hasTheme) ? 14 : 22,
                                            color: Colors.white,
                                          ),
                                        ),
                                      );
                                       },
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              // Notification Bell (Top Right)
                              const NotificationBell(hasShadow: true),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              )),
            ),
            // Active Order Bar (Floating at bottom, home page only)
            Positioned(
              left: 0,
              right: 0,
              bottom: 12,
              child: const ActiveOrderBar(),
            ),
          ],
        ),
      ),
    );
  }
}

