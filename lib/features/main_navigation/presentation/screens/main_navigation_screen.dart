import 'package:flutter/foundation.dart';
import 'dart:ui' show ImageFilter;
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:phosphoricons_flutter/phosphoricons_flutter.dart';
import 'package:mytogetherapp/core/theme/app_fonts.dart';
import 'package:mytogetherapp/core/theme/app_colors.dart';
import 'package:mytogetherapp/core/localization/app_translations.dart';
import '../../../../features/home/presentation/screens/home_page.dart';
import '../../../../features/food/presentation/screens/food_page.dart';
import '../../../../features/social/presentation/screens/social_page.dart';
import '../../../../features/cart/presentation/widgets/styled_cart_fab.dart';
import '../../../../features/cart/data/active_order_state.dart';
import '../../../../features/cart/presentation/screens/order_complete_page.dart';
import '../../../../core/localization/locale_controller.dart';
import '../../../../core/utils/navigation_controller.dart';
import '../../../../core/network/websocket_service.dart';
import '../../../../core/auth/auth_service.dart';
import '../../../../core/auth/guest_auth_guard.dart';
import '../../../../features/auth/data/repositories/user_location_repository.dart';
import '../../../../features/news/presentation/screens/news_page.dart';
import '../../../../features/auth/presentation/screens/profile_page.dart';
import 'package:permission_handler/permission_handler.dart';
import '../../../../core/notifications/notification_service.dart';
import '../../../../core/location/location_service.dart';
import '../../../../core/presentation/widgets/permission_rationale_modal.dart';
import '../widgets/guest_welcome_banner.dart';
import '../widgets/first_order_free_delivery_banner.dart';
import 'package:mytogetherapp/features/home/data/new_user_free_delivery.dart';
import '../../../../core/utils/haptic_splash_factory.dart';
import '../../../../features/call/data/call_session.dart';
import 'package:mytogetherapp/features/call/presentation/screens/call_screen.dart';
import 'package:mytogetherapp/app.dart';

class MainNavigationScreen extends StatefulWidget {
  const MainNavigationScreen({super.key});

  @override
  State<MainNavigationScreen> createState() => _MainNavigationScreenState();
}

class _MainNavigationScreenState extends State<MainNavigationScreen> {
  int _currentIndex = 0;
  int? _lastStatus;
  late List<Widget> _screens;
  String _screenLocaleKey = '';
  int _socialVisitCount = 0;

  /// Tabs that have been opened at least once. Tabs are built lazily so that
  /// Food/Social/News/Profile don't run initState + API calls at app start.
  final Set<int> _builtTabs = {0};


  @override
  void initState() {
    super.initState();
    _loadSocialVisitCount();
    _rebuildScreens();
    NavigationController.instance.tabChangeRequest.addListener(
      _onTabChangeRequested,
    );
    LocaleController.instance.addListener(_onLanguageChanged);
    NewUserFreeDeliveryOffer.instance.addListener(_onNewUserOffer);
    NewUserFreeDeliveryOffer.instance.refresh();

    // Global listener for order completion
    _lastStatus = ActiveOrderState.instance.orderStatus;
    ActiveOrderState.instance.addListener(_onOrderStateChanged);

    // Connect WebSocket for real-time updates (signed-in users only)
    if (AuthService().isLoggedIn) {
      WebSocketService().connect();
    }

    // Wire up shop-to-user incoming call handler.
    // When a shop calls this user AND user taps notification/accepts, navigate to CallScreen.
    CallSession().onCallAcceptedFromOS = (callId, shopName) {
      if (CallScreen.isVisibleNotifier.value) return;
      final nav = App.navigatorKey.currentState;
      if (nav == null) return;
      nav.push(
        MaterialPageRoute(
          builder: (_) => CallScreen(
            shopName: shopName,
            shopImageUrl: CallSession().currentShopImageUrl,
          ),
        ),
      );
    };

    // Restore any active/accepted CallKit call if the app was cold-started from CallKit
    WidgetsBinding.instance.addPostFrameCallback((_) {
      FocusManager.instance.primaryFocus?.unfocus();
      _checkAndRequestPermissions();
      CallSession().checkAndRestoreActiveCall();
    });
  }

  Future<void> _loadSocialVisitCount() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (mounted) {
        setState(() {
          _socialVisitCount = prefs.getInt('social_tab_visit_count') ?? 0;
        });
      }
    } catch (e) {
      if (kDebugMode) debugPrint('main_navigation_screen.dart: ignored error: $e');
    }
  }

  void _onLanguageChanged() {
    if (mounted) {
      if (LocaleController.instance.language.code == 'th' && _currentIndex == 3) {
        _currentIndex = 0;
        NavigationController.instance.currentIndex.value = 0;
      }
      setState(() {});
    }
  }

  /// Tab bodies are keyed by locale so a language change rebuilds copy, but
  /// ordinary parent rebuilds (e.g. from unrelated notifiers) do not recreate
  /// every tab and re-trigger their initState/fetch logic.
  void _rebuildScreens() {
    final localeKey = LocaleController.instance.language.code;
    _screenLocaleKey = localeKey;
    _screens = <Widget>[
      HomePage(key: ValueKey('home_$localeKey')),
      FoodPage(key: ValueKey('food_$localeKey')),
      SocialPage(key: ValueKey('social_$localeKey')),
      _newsTab(localeKey),
      ProfilePage(key: ValueKey('profile_$localeKey')),
    ];
  }

  Widget _newsTab(String localeKey) {
    return NewsPage(key: ValueKey('news_$localeKey'));
  }

  Future<void> _checkAndRequestPermissions() async {
    final locationStatus = await Permission.location.status;
    final isGuest = GuestAuthGuard.isGuest;

    if (isGuest) {
      if (locationStatus.isDenied) {
        if (!mounted) return;
        await PermissionRationaleModal.show(context, locationOnly: true);
        await Permission.location.request();
      }
      if (await Permission.location.isGranted) {
        await UserLocationRepository.instance
            .ensureSessionCurrentLocationFromDevice();
      }
      return;
    }

    final notificationStatus = await Permission.notification.status;

    // If either permission is implicitly denied (not yet asked or just denied), show rationale
    if (locationStatus.isDenied || notificationStatus.isDenied) {
      if (!mounted) return;
      await PermissionRationaleModal.show(context);

      // Request them together
      await [
        Permission.location,
        Permission.notification,
      ].request();

      // Trigger service initialization if granted
      if (await Permission.notification.isGranted) {
        await NotificationService().requestPermission();
      }
      if (await Permission.location.isGranted) {
        LocationService().getCurrentPosition();
      }
    } else {
      // Already handled before. Just fetch if granted.
      if (locationStatus.isGranted) {
        LocationService().getCurrentPosition();
      }
    }
  }

  void _onOrderStateChanged() {
    if (!mounted) return;
    final state = ActiveOrderState.instance;
    final newStatus = state.orderStatus;

    // Show the completion screen only when the primary order just reached status 4.
    if (newStatus == 4 && _lastStatus != 4 && state.orderId != null) {
      final completedOrder = state.getOrder(state.orderId);
      if (completedOrder == null || completedOrder.orderStatus != 4) {
        _lastStatus = newStatus;
        return;
      }

      final currentShopId = state.currentShopId;

      // Filter: only show popup if no shop is selected OR it matches the current shop
      if (currentShopId == null ||
          completedOrder.shopId == currentShopId.toString()) {
        OrderCompletePage.navigateTo(context);
      }
    }

    // Shop-cancel navigation is handled globally by [OrderActionPresenter].

    _lastStatus = newStatus;
    NewUserFreeDeliveryOffer.instance.refresh();
  }

  void _onNewUserOffer() {
    if (mounted) setState(() {});
  }

  void _onTabChangeRequested() {
    final requested = NavigationController.instance.tabChangeRequest.value;
    if (requested != null && mounted) {
      // Tabs: 0=Home, 1=Food, 2=Social, 3=News, 4=Profile.
      final index = requested.clamp(0, 4);
      setState(() {
        _currentIndex = index;
        NavigationController.instance.currentIndex.value = index;
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (NavigationController.instance.tabChangeRequest.value == requested) {
          NavigationController.instance.tabChangeRequest.value = null;
        }
      });
    }
  }

  @override
  void dispose() {
    NavigationController.instance.tabChangeRequest.removeListener(
      _onTabChangeRequested,
    );
    ActiveOrderState.instance.removeListener(_onOrderStateChanged);
    LocaleController.instance.removeListener(_onLanguageChanged);
    NewUserFreeDeliveryOffer.instance.removeListener(_onNewUserOffer);
    super.dispose();
  }

  DateTime? _lastSocialTapTime;

  void _onTabTapped(int index) {
    // Fire iOS 3D-touch-style haptic on every bottom nav icon tap
    AppHaptics.buttonTap();

    if (index == 2 && _socialVisitCount < 3) {
      _socialVisitCount++;
      SharedPreferences.getInstance().then((prefs) {
        prefs.setInt('social_tab_visit_count', _socialVisitCount);
      });
    }

    if (index == _currentIndex) {
      if (index == 2) {
        final now = DateTime.now();
        final isDoubleTap = _lastSocialTapTime != null &&
            now.difference(_lastSocialTapTime!) < const Duration(milliseconds: 550);
        _lastSocialTapTime = now;

        if (isDoubleTap) {
          // Double-click on Social tab -> refresh feed
          NavigationController.instance.triggerSocialRefresh();
        } else {
          // Single tap on active Social tab -> scroll to top + refresh
          NavigationController.instance.triggerScrollToTop(index);
        }
      } else {
        // Same tab tapped again -> scroll to top + refresh that tab's content
        NavigationController.instance.triggerScrollToTop(index);
      }
    } else {
      if (index == 2) {
        _lastSocialTapTime = DateTime.now();
      }
      setState(() {
        _currentIndex = index;
        NavigationController.instance.currentIndex.value = index;
      });
    }
  }

  void _onTabDoubleTapped(int index) {
    if (index == 2) {
      AppHaptics.buttonTap();
      NavigationController.instance.triggerSocialRefresh();
    }
  }

  @override
  Widget build(BuildContext context) {
    // Rebuild tab list only when the active language changes.
    final localeKey = LocaleController.instance.language.code;
    if (localeKey != _screenLocaleKey) {
      _rebuildScreens();
    }

    _builtTabs.add(_currentIndex);
    final isSocial = _currentIndex == 2;
    return PopScope(
      canPop: _currentIndex == 0,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (_currentIndex != 0) {
          setState(() {
            _currentIndex = 0;
            NavigationController.instance.currentIndex.value = 0;
          });
        }
      },
      child: Scaffold(
      extendBody: isSocial,
      body: Stack(
        children: [
          IndexedStack(
            index: _currentIndex,
            children: [
              for (var i = 0; i < _screens.length; i++)
                _builtTabs.contains(i) ? _screens[i] : const SizedBox.shrink(),
            ],
          ),
        ],
      ),
      floatingActionButton: _buildCartFab(),
      bottomNavigationBar: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // Hide guest promo on Social â€” it fights the full-bleed dark feed.
          if (NewUserFreeDeliveryOffer.instance.showBanner && _currentIndex != 2)
            FirstOrderFreeDeliveryBanner(
              showFoodButton: _currentIndex != 1,
              onOpenFood: () => _onTabTapped(1),
            )
          else if (!AuthService().isLoggedIn && _currentIndex != 2)
            GuestWelcomeBanner(
              onAuthFlowComplete: () {
                NewUserFreeDeliveryOffer.instance.refresh();
                if (mounted) setState(() {});
              },
            ),
          _buildBottomNavigationBar(context),
        ],
      ),
    ),
    );
  }

  /// The cart FAB shown across tabs.
  ///
  /// Tabs: 0=Home, 1=Food, 2=Social, 3=News, 4=Profile.
  /// - Hidden on Social and News.
  Widget? _buildCartFab() {
    if (_currentIndex == 2 || _currentIndex == 3 || _currentIndex == 4) return null;
    return const StyledCartFab();
  }

  Widget _buildBottomNavigationBar(BuildContext context) {
    final isSocial = _currentIndex == 2;
    final barColor = isSocial ? Colors.black.withValues(alpha: 0.6) : Colors.white;
    final inactiveColor =
        isSocial ? Colors.white70 : Colors.grey.shade400;
    final bottomInset = Theme.of(context).platform == TargetPlatform.iOS
        ? MediaQuery.of(context).padding.bottom * 0.5
        : MediaQuery.of(context).padding.bottom;

    // Keep the bar at the original ~60px; raised Social button paints above
    // via clipBehavior: Clip.none (does not inflate footer height).
    const barBodyHeight = 60.0;

    Widget barContent = Material(
      color: Colors.transparent,
      child: Container(
        color: barColor,
        padding: EdgeInsets.only(bottom: bottomInset),
        child: SizedBox(
          height: barBodyHeight,
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              if (!isSocial)
                Positioned(
                  left: 0,
                  right: 0,
                  top: 0,
                  child: Container(
                    height: 1,
                    decoration: BoxDecoration(
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.04),
                          blurRadius: 10,
                          offset: const Offset(0, -2),
                        ),
                      ],
                    ),
                  ),
                ),
              Row(
                children: [
                  _buildNavItem(
                    0,
                    PhosphorIcons.house,
                    PhosphorIcons.houseFill,
                    context.tr('nav.home'),
                    inactiveColor: inactiveColor,
                    socialMode: isSocial,
                    height: barBodyHeight,
                  ),
                  _buildNavItem(
                    1,
                    PhosphorIcons.forkKnife,
                    PhosphorIcons.forkKnifeFill,
                    context.tr('nav.food'),
                    inactiveColor: inactiveColor,
                    socialMode: isSocial,
                    height: barBodyHeight,
                  ),
                  _buildNavItem(
                    2,
                    PhosphorIcons.planet,
                    PhosphorIcons.planetFill,
                    context.tr('nav.social'),
                    inactiveColor: inactiveColor,
                    socialMode: isSocial,
                    height: barBodyHeight,
                    badgeText: _socialVisitCount < 3 ? 'NEW' : null,
                  ),
                  if (LocaleController.instance.language.code != 'th')
                    _buildNavItem(
                      3,
                      PhosphorIcons.newspaper,
                      PhosphorIcons.newspaperFill,
                      context.tr('nav.news'),
                      inactiveColor: inactiveColor,
                      socialMode: isSocial,
                      height: barBodyHeight,
                    ),
                  _buildNavItem(
                    4,
                    PhosphorIcons.user,
                    PhosphorIcons.userFill,
                    context.tr('nav.profile'),
                    inactiveColor: inactiveColor,
                    socialMode: isSocial,
                    height: barBodyHeight,
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );

    if (isSocial) {
      barContent = ClipRect(
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 12, sigmaY: 12),
          child: barContent,
        ),
      );
    }

    return barContent;
  }


  Widget _buildNavItem(
    int index,
    IconData icon,
    IconData activeIcon,
    String label, {
    required Color inactiveColor,
    required bool socialMode,
    required double height,
    String? badgeText,
  }) {
    final isSelected = _currentIndex == index;
    return Expanded(
      child: GestureDetector(
        onTap: () => _onTabTapped(index),
        onDoubleTap: () => _onTabDoubleTapped(index),
        behavior: HitTestBehavior.opaque,
        child: SizedBox(
          height: height,
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (isSelected)
                socialMode
                    ? Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Stack(
                            clipBehavior: Clip.none,
                            alignment: Alignment.topRight,
                            children: [
                              Icon(activeIcon, color: Colors.white, size: 26),
                              if (badgeText != null)
                                Positioned(
                                  top: -6,
                                  right: -12,
                                  child: _NavPulsingBadge(text: badgeText),
                                ),
                            ],
                          ),
                          const SizedBox(height: 4),
                          Text(
                            label,
                            style: AppFonts.poppins(
                              color: Colors.white,
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              height: 1.1,
                            ),
                          ),
                        ],
                      )
                    : Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Stack(
                            clipBehavior: Clip.none,
                            alignment: Alignment.topRight,
                            children: [
                              ShaderMask(
                                shaderCallback: (bounds) => LinearGradient(
                                  begin: Alignment.centerLeft,
                                  end: Alignment.centerRight,
                                  colors: AppColors.primaryGradient.colors,
                                ).createShader(bounds),
                                child: Icon(
                                  activeIcon,
                                  color: Colors.white,
                                  size: 26,
                                ),
                              ),
                              if (badgeText != null)
                                Positioned(
                                  top: -6,
                                  right: -12,
                                  child: _NavPulsingBadge(text: badgeText),
                                ),
                            ],
                          ),
                          const SizedBox(height: 4),
                          ShaderMask(
                            shaderCallback: (bounds) => LinearGradient(
                              begin: Alignment.centerLeft,
                              end: Alignment.centerRight,
                              colors: AppColors.primaryGradient.colors,
                            ).createShader(bounds),
                            child: Text(
                              label,
                              style: AppFonts.poppins(
                                color: Colors.white,
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                height: 1.1,
                              ),
                            ),
                          ),
                        ],
                      )
              else
                Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Stack(
                      clipBehavior: Clip.none,
                      alignment: Alignment.topRight,
                      children: [
                        Icon(icon, color: inactiveColor, size: 26),
                        if (badgeText != null)
                          Positioned(
                            top: -6,
                            right: -12,
                            child: _NavPulsingBadge(text: badgeText),
                          ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      label,
                      style: AppFonts.poppins(
                        color: inactiveColor,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        height: 1.1,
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

class _NavPulsingBadge extends StatefulWidget {
  final String text;
  const _NavPulsingBadge({required this.text});

  @override
  State<_NavPulsingBadge> createState() => _NavPulsingBadgeState();
}

class _NavPulsingBadgeState extends State<_NavPulsingBadge>
    with SingleTickerProviderStateMixin {
  late AnimationController _controller;
  late Animation<double> _scaleAnimation;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1200),
    )..repeat(reverse: true);

    _scaleAnimation = Tween<double>(begin: 0.9, end: 1.1).animate(
      CurvedAnimation(parent: _controller, curve: Curves.easeInOut),
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ScaleTransition(
      scale: _scaleAnimation,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
        decoration: BoxDecoration(
          color: const Color(0xFFFF2D55), // Bright vibrant red/pink for Social
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: Colors.white, width: 1.2),
          boxShadow: [
            BoxShadow(
              color: const Color(0xFFFF2D55).withValues(alpha: 0.4),
              blurRadius: 4,
              spreadRadius: 1,
            ),
          ],
        ),
        child: Text(
          widget.text,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 8.5,
            fontWeight: FontWeight.w800,
            letterSpacing: 0.2,
          ),
        ),
      ),
    );
  }
}

