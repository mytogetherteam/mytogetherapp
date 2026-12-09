import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:mytogetherapp/core/theme/app_fonts.dart';
import 'package:phosphoricons_flutter/phosphoricons_flutter.dart';
import 'package:mytogetherapp/core/auth/auth_service.dart';
import 'package:mytogetherapp/features/auth/data/repositories/auth_repository.dart';
import 'package:mytogetherapp/core/presentation/widgets/app_dialog.dart';
import 'package:mytogetherapp/core/presentation/widgets/custom_loading_indicator.dart';
import 'package:mytogetherapp/core/network/media_url.dart';
import 'package:mytogetherapp/features/auth/data/auth_remote_data_source.dart';
import 'package:mytogetherapp/features/main_navigation/presentation/screens/main_navigation_screen.dart';
import 'package:mytogetherapp/features/auth/presentation/screens/account_settings_page.dart';
import 'package:mytogetherapp/features/auth/presentation/screens/help_support_page.dart';
import 'package:mytogetherapp/features/auth/presentation/screens/language_page.dart';
import 'package:mytogetherapp/features/settings/presentation/screens/app_permissions_page.dart';
import 'package:mytogetherapp/features/wishlist/presentation/screens/wishlist_page.dart';
import 'package:mytogetherapp/features/coupons/presentation/screens/saved_coupons_page.dart';
import '../../../referral/data/referral_model.dart';
import '../../../referral/data/referral_service.dart';
import '../../../referral/presentation/screens/referral_page.dart';
import 'package:mytogetherapp/core/utils/navigation_controller.dart';
import 'package:mytogetherapp/features/home/presentation/screens/location_search_page.dart';
import 'package:mytogetherapp/features/auth/presentation/screens/edit_profile_page.dart';
import 'package:mytogetherapp/core/localization/app_translations.dart';
import 'package:mytogetherapp/core/localization/locale_controller.dart';
import 'package:mytogetherapp/core/presentation/widgets/gradient_icon.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:mytogetherapp/core/theme/app_colors.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:package_info_plus/package_info_plus.dart';
import '../../../../core/presentation/widgets/notification_bell.dart';
import 'package:mytogetherapp/features/home/data/repositories/restaurant_repository.dart';
import '../../../../core/auth/guest_auth_guard.dart';
import '../../../cart/data/active_order_state.dart';
import '../../../order/presentation/screens/order_history_page.dart';
import 'package:mytogetherapp/features/social/presentation/screens/my_posts_page.dart';
import 'auth_entry_page.dart';

class ProfilePage extends StatefulWidget {
  const ProfilePage({super.key});

  @override
  State<ProfilePage> createState() => _ProfilePageState();
}

class _ProfilePageState extends State<ProfilePage> {
  String _appVersion = '';
  String? _bgImageUrl;

  late ScrollController _scrollController;
  double _headerOpacity = 0.0;
  UserReferralStatus? _referralStatus;

  @override
  void initState() {
    super.initState();
    _scrollController = ScrollController()..addListener(_onScroll);
    NavigationController.instance.currentIndex.addListener(_onTabChanged);
    _initAppVersion();
    _fetchBackgroundTheme();
    _loadReferralProgress();
    _fetchUserProfile();
  }

  void _onTabChanged() {
    if (NavigationController.instance.currentIndex.value == 4) {
      _loadReferralProgress();
      _fetchUserProfile();
      if (mounted) setState(() {});
    }
  }

  DateTime? _lastProfileFetchTime;

  Future<void> _fetchUserProfile({bool force = false}) async {
    if (GuestAuthGuard.isGuest) return;
    final now = DateTime.now();
    if (!force &&
        _lastProfileFetchTime != null &&
        now.difference(_lastProfileFetchTime!) < const Duration(seconds: 30)) {
      return;
    }
    _lastProfileFetchTime = now;
    try {
      final profile = await AuthRemoteDataSource().getUserProfile();
      await AuthService().updateCurrentUser(profile);
      if (mounted) setState(() {});
    } catch (e) {
      if (kDebugMode) debugPrint('profile_page.dart: profile fetch error: $e');
    }
  }

  Future<void> _refreshProfile() async {
    await Future.wait([
      _fetchUserProfile(force: true),
      _loadReferralProgress(),
      _fetchBackgroundTheme(),
    ]);
  }

  Future<void> _loadReferralProgress() async {
    if (GuestAuthGuard.isGuest) return;
    try {
      final status = await ReferralService.instance.getStatus();
      if (!mounted) return;
      setState(() => _referralStatus = status);
    } catch (_) {
      // Keep the create-code line when the count cannot be loaded.
    }
  }

  void _onScroll() {
    final double offset = _scrollController.offset;
    final double newOpacity = (offset / 80).clamp(0.0, 1.0);
    if (newOpacity != _headerOpacity) {
      setState(() {
        _headerOpacity = newOpacity;
      });
    }
  }

  Future<void> _initAppVersion() async {
    final packageInfo = await PackageInfo.fromPlatform();
    if (mounted) {
      setState(() {
        _appVersion = packageInfo.version;
      });
    }
  }

  Future<void> _fetchBackgroundTheme() async {
    try {
      final bgThemeData = await RestaurantRepository.instance.getBackgroundTheme();
      if (mounted && bgThemeData != null) {
        setState(() {
          _bgImageUrl = bgThemeData['url'];
        });
      }
    } catch (e) {
      if (kDebugMode) debugPrint('profile_page.dart: ignored error: $e');
    }
  }

  String _getImageUrl(String? path) {
    return resolveMediaUrl(path);
  }

  @override
  void dispose() {
    NavigationController.instance.currentIndex.removeListener(_onTabChanged);
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final user = AuthService().currentUser;
    final isGuest = GuestAuthGuard.isGuest;

    return Scaffold(
      backgroundColor: const Color(0xFFF8FAFC),
      body: Stack(
        children: [
          RefreshIndicator(
            onRefresh: _refreshProfile,
            child: SingleChildScrollView(
              controller: _scrollController,
              physics: const AlwaysScrollableScrollPhysics(),
              child: Column(
                children: [
                  if (isGuest) ...[
                    _buildGuestHeader(context),
                  ] else ...[
                    _buildProfileHeader(context, user),
                    _buildAccountSection(context),
                    _buildActivitySection(context),
                  ],
                  _buildPreferencesSection(context),
                  const SizedBox(height: 8),
                  if (!isGuest) _buildLogoutButton(context),
                  const SizedBox(height: 24),
                  if (_appVersion.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 40),
                      child: Text(
                        '${context.tr('profile.app_version')} $_appVersion',
                        style: AppFonts.poppins(
                          fontSize: 12,
                          color: const Color(0xFF94A3B8),
                        ),
                      ),
                    )
                  else
                    const SizedBox(height: 40),
                ],
              ),
            ),
          ),
      // Fixed Nav Header
      Positioned(
        top: 0,
        left: 0,
        right: 0,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 100),
          decoration: BoxDecoration(
            color: Colors.white.withValues(alpha: _headerOpacity),
            boxShadow: _headerOpacity > 0.8
                ? [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.1),
                      blurRadius: 10,
                      offset: const Offset(0, 2),
                    ),
                  ]
                : [],
          ),
          padding: EdgeInsets.only(
            top: MediaQuery.of(context).padding.top + 12,
            bottom: 12,
            left: 16,
            right: 16,
          ),
          child: Stack(
            alignment: Alignment.center,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Row(
                    children: [
                      if (context.findAncestorWidgetOfExactType<MainNavigationScreen>() ==
                              null &&
                          Navigator.of(context).canPop()) ...[
                        GestureDetector(
                          onTap: () => Navigator.of(context).maybePop(),
                          behavior: HitTestBehavior.opaque,
                          child: const SizedBox(
                            width: 36,
                            height: 36,
                            child: Align(
                              alignment: Alignment.centerLeft,
                              child: Icon(
                                PhosphorIcons.caretLeft,
                                size: 24,
                                color: Colors.black,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 4),
                      ] else ...[
                        Image.asset(
                          'assets/images/app_icon_small.png',
                          height: 28,
                        ),
                        const SizedBox(width: 12),
                      ],
                      Transform.translate(
                        offset: const Offset(0, 4),
                        child: Text(
                          isGuest
                              ? context.tr('nav.settings')
                              : context.tr('nav.profile'),
                          style: AppFonts.poppins(
                            color: Colors.black,
                            fontSize: LocaleController.instance.language.code == 'mm' ? 18 : 24,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (!isGuest) const NotificationBell(),
                ],
              ),
              if (!isGuest)
                IgnorePointer(
                  ignoring: _headerOpacity <= 0.8,
                  child: AnimatedOpacity(
                    duration: const Duration(milliseconds: 150),
                    opacity: _headerOpacity > 0.8 ? 1.0 : 0.0,
                    child: GestureDetector(
                      onTap: () => MyPostsPage.open(context),
                      child: CircleAvatar(
                        radius: 18,
                        backgroundColor: Colors.grey[200],
                        backgroundImage: user?.avatarUrl != null
                            ? CachedNetworkImageProvider(
                                _getImageUrl(user!.avatarUrl))
                            : null,
                        child: user?.avatarUrl == null
                            ? Icon(PhosphorIcons.userBold,
                                size: 18, color: Colors.grey[400])
                            : null,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    ],
  ),
);
  }

  Widget _buildGuestHeader(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(
        top: MediaQuery.of(context).padding.top + 60,
        left: 20,
        right: 20,
        bottom: 8,
      ),
      child: Column(
        children: [
          Container(
            width: 76,
            height: 76,
            decoration: BoxDecoration(
              color: const Color(0xFFFFF1F2),
              shape: BoxShape.circle,
              border: Border.all(color: const Color(0xFFFFE4E6), width: 2),
            ),
            child: const Icon(
              PhosphorIcons.userCircle,
              size: 42,
              color: AppColors.primary,
            ),
          ),
          const SizedBox(height: 16),
          Text(
            context.tr('nav.settings'),
            style: AppFonts.poppins(
              fontSize: 22,
              fontWeight: FontWeight.bold,
              color: const Color(0xFF0F172A),
            ),
          ),
          const SizedBox(height: 6),
          Text(
            context.tr('guest.settings_subtitle'),
            textAlign: TextAlign.center,
            style: AppFonts.poppins(
              fontSize: 13,
              color: const Color(0xFF64748B),
              height: 1.4,
            ),
          ),
          const SizedBox(height: 20),
          Container(
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(18),
              border: Border.all(
                color: const Color(0xFFE2E8F0).withValues(alpha: 0.7),
                width: 1,
              ),
              boxShadow: [
                BoxShadow(
                  color: const Color(0xFF0F172A).withValues(alpha: 0.03),
                  blurRadius: 12,
                  offset: const Offset(0, 3),
                ),
              ],
            ),
            clipBehavior: Clip.antiAlias,
            child: _buildModernTile(
              icon: PhosphorIcons.userPlus,
              title: context.tr('auth.register_account'),
              showDivider: false,
              onTap: () => Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const AuthEntryPage()),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildProfileHeader(BuildContext context, user) {
    return Column(
      children: [
        Stack(
          clipBehavior: Clip.none,
          alignment: Alignment.center,
          children: [
            ClipRect(
              child: SizedBox(
                height: 140,
                width: double.infinity,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    Container(
                      decoration: BoxDecoration(
                        color: AppColors.primary,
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
                    Positioned.fill(
                      child: Container(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            colors: [
                              Colors.transparent,
                              const Color(0xFFF8FAFC).withValues(alpha: 0.0),
                              const Color(0xFFF8FAFC).withValues(alpha: 0.25),
                              const Color(0xFFF8FAFC).withValues(alpha: 0.65),
                              const Color(0xFFF8FAFC).withValues(alpha: 0.92),
                              const Color(0xFFF8FAFC),
                            ],
                            stops: const [0.0, 0.3, 0.55, 0.75, 0.9, 1.0],
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            Positioned(
              bottom: -50,
              child: _ProfilePostsAvatar(
                imageUrl: user?.avatarUrl == null
                    ? null
                    : _getImageUrl(user!.avatarUrl),
                onEditProfile: () async {
                  await Navigator.push(
                    context,
                    MaterialPageRoute(builder: (_) => const EditProfilePage()),
                  );
                  if (mounted) _fetchUserProfile(force: true);
                },
              ),
            ),
          ],
        ),
        const SizedBox(height: 56),
        GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () async {
            await Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const EditProfilePage()),
            );
            if (mounted) _fetchUserProfile(force: true);
          },
          child: Column(
            children: [
              Text(
                user?.fullName ?? user?.username ?? context.tr('common.user_name'),
                style: AppFonts.poppins(
                  fontSize: 20,
                  fontWeight: FontWeight.bold,
                  color: const Color(0xFF0F172A),
                ),
              ),
              const SizedBox(height: 2),
              Text(
                user?.email ?? 'email@example.com',
                style: AppFonts.poppins(
                  fontSize: 13,
                  color: const Color(0xFF64748B),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 8),
      ],
    );
  }

  Widget _buildSection({
    required String title,
    required List<Widget> children,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(left: 6, bottom: 8, top: 4),
            child: Text(
              title,
              style: AppFonts.poppins(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: const Color(0xFF64748B),
                letterSpacing: 0.3,
              ),
            ),
          ),
          Container(
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(18),
              border: Border.all(
                color: const Color(0xFFE2E8F0).withValues(alpha: 0.7),
                width: 1,
              ),
              boxShadow: [
                BoxShadow(
                  color: const Color(0xFF0F172A).withValues(alpha: 0.03),
                  blurRadius: 12,
                  offset: const Offset(0, 3),
                ),
              ],
            ),
            clipBehavior: Clip.antiAlias,
            child: Column(
              children: children,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildModernTile({
    required IconData icon,
    Color? iconColor,
    Color? iconBgColor,
    required String title,
    String? subtitle,
    Widget? customSubtitle,
    Widget? trailingWidget,
    required VoidCallback onTap,
    bool showDivider = true,
  }) {
    // Primary theme color styling: soft rose/pink tint background with brand gradient icon
    final effectiveIconBg = iconBgColor ?? const Color(0xFFFFF0F5);

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
              child: Row(
                children: [
                  Container(
                    width: 38,
                    height: 38,
                    decoration: BoxDecoration(
                      color: effectiveIconBg,
                      borderRadius: BorderRadius.circular(11),
                    ),
                    alignment: Alignment.center,
                    child: iconColor != null
                        ? Icon(icon, color: iconColor, size: 20)
                        : GradientIcon(icon: icon, size: 20),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          title,
                          style: AppFonts.poppins(
                            fontSize: 14.5,
                            fontWeight: FontWeight.w500,
                            color: const Color(0xFF1E293B),
                          ),
                        ),
                        if (customSubtitle != null) ...[
                          const SizedBox(height: 3),
                          customSubtitle,
                        ] else if (subtitle != null && subtitle.isNotEmpty) ...[
                          const SizedBox(height: 2),
                          Text(
                            subtitle,
                            style: AppFonts.poppins(
                              fontSize: 11.5,
                              color: const Color(0xFF64748B),
                              height: 1.25,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  if (trailingWidget != null) ...[
                    trailingWidget,
                    const SizedBox(width: 4),
                  ],
                  const Icon(
                    PhosphorIcons.caretRight,
                    size: 16,
                    color: Color(0xFFCBD5E1),
                  ),
                ],
              ),
            ),
            if (showDivider)
              const Divider(
                height: 1,
                thickness: 0.6,
                indent: 68,
                endIndent: 16,
                color: Color(0xFFF1F5F9),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildAccountSection(BuildContext context) {
    return _buildSection(
      title: context.tr('profile.section_account'),
      children: [
        _buildModernTile(
          icon: PhosphorIcons.gearSix,
          title: context.tr('profile.account_settings'),
          onTap: () async {
            await Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const AccountSettingsPage()),
            );
            if (mounted) setState(() {});
          },
        ),
        _buildModernTile(
          icon: PhosphorIcons.mapPin,
          title: context.tr('profile.my_addresses'),
          showDivider: false,
          onTap: () => Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => const LocationSearchPage()),
          ),
        ),
      ],
    );
  }

  Widget _buildActivitySection(BuildContext context) {
    final code = _referralStatus?.myCode;
    final goal = _referralStatus?.referrerTargetCount;
    final hasProgress = code != null;
    final earned = hasProgress && goal != null && code.usedCount >= goal;

    return _buildSection(
      title: context.tr('profile.section_activity'),
      children: [
        _buildModernTile(
          icon: PhosphorIcons.receipt,
          title: context.tr('nav.orders'),
          onTap: () => Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => const OrderHistoryPage()),
          ),
        ),
        _buildModernTile(
          icon: PhosphorIcons.squaresFour,
          title: context.tr('profile.my_posts'),
          onTap: () => MyPostsPage.open(context),
        ),
        _buildModernTile(
          icon: PhosphorIcons.heart,
          title: context.tr('profile.saved_items'),
          onTap: () => Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => const WishlistPage()),
          ),
        ),
        _buildModernTile(
          icon: PhosphorIcons.ticket,
          title: context.tr('profile.saved_coupons'),
          onTap: () => SavedCouponsPage.open(context),
        ),
        _buildModernTile(
          icon: PhosphorIcons.gift,
          title: context.tr('profile.referral_promote'),
          customSubtitle: hasProgress ? _referralProgress(code.usedCount, goal, earned) : null,
          showDivider: false,
          onTap: () async {
            await ReferralPage.open(context);
            if (mounted) _loadReferralProgress();
          },
        ),
      ],
    );
  }

  Widget _referralProgress(int usedCount, int? goal, bool earned) {
    final label = goal == null
        ? context.trArgs(
            usedCount == 1
                ? 'profile.referral_friend_joined'
                : 'profile.referral_friends_joined',
            {'count': '$usedCount'},
          )
        : context.trArgs(
            earned
                ? 'profile.referral_of_goal_earned'
                : 'profile.referral_of_goal',
            {'count': '$usedCount', 'goal': '$goal'},
          );
    final fraction = goal == null || goal <= 0
        ? 0.0
        : (usedCount / goal).clamp(0.0, 1.0);
    final accent = earned ? const Color(0xFF067647) : AppColors.primary;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: AppFonts.poppins(
            fontSize: 12,
            fontWeight: FontWeight.w500,
            color: earned ? accent : Colors.black87,
          ),
        ),
        if (goal != null) ...[
          const SizedBox(height: 6),
          _ReferralGlowBar(fraction: fraction),
        ],
      ],
    );
  }

  Widget _buildPreferencesSection(BuildContext context) {
    return _buildSection(
      title: context.tr('profile.section_preferences'),
      children: [
        _buildModernTile(
          icon: PhosphorIcons.bellRinging,
          title: context.tr('profile.app_permissions'),
          onTap: () => Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => const AppPermissionsPage()),
          ),
        ),
        _buildModernTile(
          icon: PhosphorIcons.translate,
          title: context.tr('profile.language'),
          trailingWidget: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(
              color: const Color(0xFFFFF0F5),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Text(
              LocaleController.instance.language.nativeName,
              style: AppFonts.poppins(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: AppColors.primary,
              ),
            ),
          ),
          onTap: () async {
            await Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const LanguagePage()),
            );
            if (mounted) setState(() {});
          },
        ),
        _buildModernTile(
          icon: PhosphorIcons.question,
          title: context.tr('profile.help_center'),
          onTap: () => Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => const HelpSupportPage()),
          ),
        ),
        _buildModernTile(
          icon: PhosphorIcons.shieldCheck,
          title: context.tr('profile.privacy_policy'),
          showDivider: false,
          onTap: () => _launchUrl('https://www.mytogether.org/privacy-policy/user'),
        ),
      ],
    );
  }

  Widget _buildLogoutButton(BuildContext context) {
    return ListenableBuilder(
      listenable: ActiveOrderState.instance,
      builder: (context, _) {
        final blocked = ActiveOrderState.instance.hasActiveOrder;
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 6),
          child: Material(
            color: Colors.transparent,
            child: InkWell(
              onTap: () => blocked
                  ? _showLogoutBlockedDialog(context)
                  : _handleLogout(context),
              borderRadius: BorderRadius.circular(18),
              child: Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(vertical: 14),
                decoration: BoxDecoration(
                  color: blocked ? const Color(0xFFF1F5F9) : Colors.white,
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(
                    color: blocked
                        ? const Color(0xFFE2E8F0)
                        : const Color(0xFFFEE2E2),
                    width: 1,
                  ),
                  boxShadow: blocked
                      ? []
                      : [
                          BoxShadow(
                            color: const Color(0xFFEF4444).withValues(alpha: 0.05),
                            blurRadius: 10,
                            offset: const Offset(0, 3),
                          ),
                        ],
                ),
                child: Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(
                            PhosphorIcons.signOut,
                            size: 19,
                            color: blocked
                                ? const Color(0xFF94A3B8)
                                : const Color(0xFFEF4444),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            context.tr('profile.logout'),
                            style: AppFonts.poppins(
                              color: blocked
                                  ? const Color(0xFF94A3B8)
                                  : const Color(0xFFEF4444),
                              fontWeight: FontWeight.w600,
                              fontSize: 15,
                            ),
                          ),
                        ],
                      ),
                      if (blocked) ...[
                        const SizedBox(height: 4),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 16),
                          child: Text(
                            context.tr('profile.logout_active_order_hint'),
                            textAlign: TextAlign.center,
                            style: AppFonts.poppins(
                              color: const Color(0xFF94A3B8),
                              fontWeight: FontWeight.w400,
                              fontSize: 11.5,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildOptionTile({
    required IconData icon,
    required String title,
    String? subtitle,
    required VoidCallback onTap,
  }) {
    return _buildModernTile(
      icon: icon,
      iconColor: AppColors.primary,
      iconBgColor: const Color(0xFFFFF1F2),
      title: title,
      subtitle: subtitle,
      onTap: onTap,
      showDivider: false,
    );
  }

  void _showLogoutBlockedDialog(BuildContext context) {
    AppDialog.show(
      context: context,
      title: context.tr('profile.logout_active_order_title'),
      content: context.tr('profile.logout_active_order_message'),
      buttonText: context.tr('common.got_it'),
    );
  }

  void _handleLogout(BuildContext context) {
    // Guard: never log out while an order is active.
    if (ActiveOrderState.instance.hasActiveOrder) {
      _showLogoutBlockedDialog(context);
      return;
    }
    AppDialog.show(
      context: context,
      title: context.tr('profile.logout'),
      content: context.tr('profile.logout_confirm'),
      buttonText: context.tr('profile.logout'),
      secondaryButtonText: context.tr('common.cancel'),
      onButtonPressed: () async {
        Navigator.pop(context); // Close dialog
        
        showDialog(
          context: context,
          barrierDismissible: false,
          builder: (context) => const Center(child: CustomLoadingIndicator(size: 40)),
        );
        
        await AuthRepository.instance.logout();
        
        if (context.mounted) {
          Navigator.of(context).pop(); // loading dialog
          Navigator.pushAndRemoveUntil(
            context,
            MaterialPageRoute(builder: (context) => const MainNavigationScreen()),
            (route) => false,
          );
        }
      },
    );
  }

  Future<void> _launchUrl(String urlString) async {
    final uri = Uri.parse(urlString);
    try {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              context.tr('common.link_open_failed'),
              style: AppFonts.poppins(color: Colors.white),
            ),
            backgroundColor: Colors.red.shade500,
            behavior: SnackBarBehavior.floating,
            margin: const EdgeInsets.all(16),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          ),
        );
      }
    }
  }
}

/// Progress track in the same gradient as [PrimaryGradientButton].
/// The fill grows to the current count, and a light grows across it.
class _ReferralGlowBar extends StatefulWidget {
  const _ReferralGlowBar({required this.fraction});

  final double fraction;

  @override
  State<_ReferralGlowBar> createState() => _ReferralGlowBarState();
}

class _ReferralGlowBarState extends State<_ReferralGlowBar>
    with TickerProviderStateMixin {
  late final AnimationController _grow;
  late final AnimationController _light;

  @override
  void initState() {
    super.initState();
    _grow = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 900),
    )..forward();
    _light = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1400),
    );
    if (widget.fraction > 0) _light.repeat();
  }

  @override
  void didUpdateWidget(_ReferralGlowBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.fraction != widget.fraction) {
      _grow.forward(from: 0);
    }
    if (widget.fraction > 0 && !_light.isAnimating) {
      _light.repeat();
    } else if (widget.fraction <= 0 && _light.isAnimating) {
      _light.stop();
    }
  }

  @override
  void dispose() {
    _grow.dispose();
    _light.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        return AnimatedBuilder(
          animation: Listenable.merge([_grow, _light]),
          builder: (context, _) {
            final filled =
                constraints.maxWidth * widget.fraction * _grow.value;
            final lightT = Curves.easeOut.transform(_light.value);
            final lightWidth = filled * lightT;
            final lightOpacity = filled <= 0 ? 0.0 : (1 - _light.value) * 0.9;
            return SizedBox(
              height: 10,
              child: Stack(
                alignment: Alignment.centerLeft,
                clipBehavior: Clip.none,
                children: [
                  Container(
                    height: 6,
                    decoration: BoxDecoration(
                      color: const Color(0xFFF1F1F4),
                      borderRadius: BorderRadius.circular(99),
                    ),
                  ),
                  if (filled > 0)
                    Container(
                      width: filled,
                      height: 6,
                      decoration: BoxDecoration(
                        gradient: AppColors.primaryGradient,
                        borderRadius: BorderRadius.circular(99),
                        boxShadow: [
                          BoxShadow(
                            color: AppColors.secondary.withValues(
                              alpha: 0.25 + 0.3 * lightT,
                            ),
                            blurRadius: 4 + 10 * lightT,
                            spreadRadius: 0.6 * lightT,
                          ),
                        ],
                      ),
                    ),
                  if (lightWidth > 0)
                    Container(
                      width: lightWidth,
                      height: 6,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(99),
                        gradient: LinearGradient(
                          colors: [
                            Colors.white.withValues(alpha: 0),
                            Colors.white.withValues(alpha: lightOpacity),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
            );
          },
        );
      },
    );
  }
}

class _ProfilePostsAvatar extends StatelessWidget {
  final String? imageUrl;
  final VoidCallback onEditProfile;

  const _ProfilePostsAvatar({
    required this.imageUrl,
    required this.onEditProfile,
  });

  @override
  Widget build(BuildContext context) {
    final hasPhoto = imageUrl != null && imageUrl!.trim().isNotEmpty;
    return GestureDetector(
      onTap: onEditProfile,
      behavior: HitTestBehavior.opaque,
      child: SizedBox(
        width: 108,
        height: 108,
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            Container(
              padding: const EdgeInsets.all(4),
              decoration: const BoxDecoration(
                color: Colors.white,
                shape: BoxShape.circle,
              ),
              child: SizedBox(
                width: 100,
                height: 100,
                child: ClipOval(
                  child: hasPhoto
                      ? CachedNetworkImage(
                          imageUrl: imageUrl!,
                          fit: BoxFit.cover,
                          placeholder: (context, url) => Container(
                            color: Colors.grey[200],
                            child: const Center(
                              child: CustomLoadingIndicator(size: 20),
                            ),
                          ),
                          errorWidget: (context, url, error) => Container(
                            color: Colors.grey[200],
                            child: Icon(
                              PhosphorIcons.userBold,
                              size: 40,
                              color: Colors.grey[400],
                            ),
                          ),
                        )
                      : Container(
                          color: Colors.grey[200],
                          child: Icon(
                            PhosphorIcons.userBold,
                            size: 40,
                            color: Colors.grey[400],
                          ),
                        ),
                ),
              ),
            ),
            Positioned(
              right: 0,
              bottom: 0,
              child: Container(
                width: 32,
                height: 32,
                decoration: BoxDecoration(
                  color: Colors.white,
                  shape: BoxShape.circle,
                  border: Border.all(color: Colors.grey.shade200),
                ),
                child: Icon(
                  PhosphorIcons.pencilSimple,
                  size: 16,
                  color: Colors.grey[800],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
