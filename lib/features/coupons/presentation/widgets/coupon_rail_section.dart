import 'dart:async';
import 'dart:math' as math;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:mytogetherapp/core/localization/app_translations.dart';
import 'package:mytogetherapp/core/theme/app_fonts.dart';

import '../../../../core/auth/auth_service.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../cart/data/coupon_service.dart';
import '../../../home/presentation/widgets/image_skeleton_loader.dart';
import 'coupon_details_sheet.dart';
import 'coupon_display.dart';

/// A full-width Home-banner-style carousel of browseable coupons fetched from
/// `GET /user/coupons`. Used on the Food tab. Renders nothing when empty so it
/// never leaves a blank header behind.
class CouponRailSection extends StatefulWidget {
  /// Section header label.
  final String title;

  /// API target filter: `all`, `earlybird`, or null for the default rules.
  final String? target;

  /// Leading gap above the section. Kept *inside* the widget so it collapses
  /// together with the section when there's nothing to show.
  final double topGap;

  /// Trailing gap below the section. Also collapses when empty.
  final double bottomGap;

  const CouponRailSection({
    super.key,
    required this.title,
    this.target,
    this.topGap = 24,
    this.bottomGap = 0,
  });

  @override
  State<CouponRailSection> createState() => _CouponRailSectionState();
}

class _CouponRailSectionState extends State<CouponRailSection> {
  static const int _maxAttempts = 3;

  late Future<List<CouponModel>> _future;
  late final PageController _pageController;
  final ValueNotifier<int> _currentIndex = ValueNotifier<int>(0);
  Timer? _autoPlayTimer;
  int _attempts = 0;
  int _couponCount = 0;

  @override
  void initState() {
    super.initState();
    _pageController = PageController(viewportFraction: 0.90);
    _load();
  }

  @override
  void dispose() {
    _autoPlayTimer?.cancel();
    _pageController.dispose();
    _currentIndex.dispose();
    super.dispose();
  }

  void _load() {
    _attempts++;
    _future = AuthService().isLoggedIn
        ? CouponService.instance.fetchAllCoupons(target: widget.target)
        : Future.value(const <CouponModel>[]);
  }

  void _syncAutoPlay(int count) {
    if (_couponCount == count && (_autoPlayTimer != null || count <= 1)) return;
    _couponCount = count;
    _autoPlayTimer?.cancel();
    _autoPlayTimer = null;
    if (count <= 1) return;
    _autoPlayTimer = Timer.periodic(const Duration(seconds: 4), (_) {
      if (!mounted || !_pageController.hasClients || _couponCount <= 1) return;
      final current = _pageController.page?.round() ?? _currentIndex.value;
      final next = (current + 1) % _couponCount;
      _pageController.animateToPage(
        next,
        duration: const Duration(milliseconds: 450),
        curve: Curves.easeInOut,
      );
    });
  }

  Widget _buildBannerDots(int count, int currentIndex) {
    const maxDots = 5;
    final windowSize = math.min(count, maxDots);
    final start = count <= maxDots
        ? 0
        : (currentIndex - maxDots ~/ 2).clamp(0, count - maxDots);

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

  @override
  Widget build(BuildContext context) {
    if (!AuthService().isLoggedIn) return const SizedBox.shrink();
    final bannerHeight = MediaQuery.of(context).size.width > 600 ? 220.0 : 154.0;

    return FutureBuilder<List<CouponModel>>(
      future: _future,
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return _buildSkeleton(bannerHeight);
        }
        if (snapshot.hasError) {
          if (_attempts < _maxAttempts) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted) setState(_load);
            });
            return _buildSkeleton(bannerHeight);
          }
          return const SizedBox.shrink();
        }
        final coupons = snapshot.data ?? const [];
        if (coupons.isEmpty) return const SizedBox.shrink();

        _syncAutoPlay(coupons.length);

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (widget.topGap > 0) SizedBox(height: widget.topGap),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Row(
                children: [
                  const Icon(
                    Icons.local_activity_rounded,
                    size: 20,
                    color: AppColors.primary,
                  ),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      widget.title,
                      style: AppFonts.poppins(
                        fontSize: 18,
                        fontWeight: FontWeight.w700,
                        color: Colors.black87,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: AppColors.primary.withValues(alpha: 0.08),
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Text(
                      '${coupons.length}',
                      style: AppFonts.poppins(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: AppColors.primary,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            if (coupons.length == 1)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: SizedBox(
                  height: bannerHeight,
                  width: double.infinity,
                  child: _BannerCardFrame(
                    child: _CouponBannerCard(
                      coupon: coupons.first,
                      onTap: () =>
                          CouponDetailsSheet.show(context, coupons.first),
                    ),
                  ),
                ),
              )
            else
              Column(
                children: [
                  SizedBox(
                    height: bannerHeight + 10,
                    child: PageView.builder(
                      controller: _pageController,
                      padEnds: false,
                      clipBehavior: Clip.none,
                      itemCount: coupons.length,
                      onPageChanged: (index) => _currentIndex.value = index,
                      itemBuilder: (context, index) => Padding(
                        padding: EdgeInsets.only(
                          left: index == 0 ? 16 : 6,
                          right: index == coupons.length - 1 ? 16 : 6,
                          bottom: 10,
                        ),
                        child: _BannerCardFrame(
                          child: _CouponBannerCard(
                            coupon: coupons[index],
                            onTap: () => CouponDetailsSheet.show(
                              context,
                              coupons[index],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                  ValueListenableBuilder<int>(
                    valueListenable: _currentIndex,
                    builder: (context, idx, _) => _buildBannerDots(
                      coupons.length,
                      idx.clamp(0, coupons.length - 1),
                    ),
                  ),
                ],
              ),
            if (widget.bottomGap > 0) SizedBox(height: widget.bottomGap),
          ],
        );
      },
    );
  }

  Widget _buildSkeleton(double bannerHeight) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (widget.topGap > 0) SizedBox(height: widget.topGap),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: const ImageSkeletonLoader(width: 150, height: 18),
          ),
        ),
        const SizedBox(height: 12),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(18),
            child: SizedBox(
              height: bannerHeight,
              width: double.infinity,
              child: const ImageSkeletonLoader(showLogo: true),
            ),
          ),
        ),
        if (widget.bottomGap > 0) SizedBox(height: widget.bottomGap),
      ],
    );
  }
}

class _BannerCardFrame extends StatelessWidget {
  const _BannerCardFrame({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(20),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.08),
            blurRadius: 12,
            offset: const Offset(0, 5),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(18),
        child: child,
      ),
    );
  }
}

class _CouponBannerCard extends StatelessWidget {
  const _CouponBannerCard({required this.coupon, required this.onTap});

  final CouponModel coupon;
  final VoidCallback onTap;

  String _shopName(BuildContext context) {
    final shop = coupon.shop;
    if (shop == null) return '';
    return context.localized(
      en: shop.nameEn,
      mm: shop.nameMm,
      th: shop.nameTh,
    );
  }

  @override
  Widget build(BuildContext context) {
    final shopName = _shopName(context);
    final displayShop =
        shopName.isNotEmpty ? shopName : context.tr('coupon.all_shops');
    final discountHeadline = couponDiscountLabel(context, coupon);
    final offerSub = (coupon.description?.trim().isNotEmpty ?? false)
        ? coupon.description!.trim()
        : couponOfferLabel(context, coupon);
    final validity = couponValidityLabel(context, coupon);
    final shopId = coupon.resolvedShopId;

    return GestureDetector(
      onTap: onTap,
      child: FutureBuilder<CouponShopMedia?>(
        future: shopId != null
            ? CouponService.instance.fetchShopMedia(shopId)
            : null,
        builder: (context, mediaSnap) {
          final bannerUrl = mediaSnap.data?.bannerUrl;
          final hasBanner = bannerUrl != null && bannerUrl.isNotEmpty;

          return Stack(
            fit: StackFit.expand,
            children: [
              // Base background: shop cover photo or rich brand gradient banner
              if (hasBanner)
                CachedNetworkImage(
                  imageUrl: bannerUrl,
                  fit: BoxFit.cover,
                  memCacheWidth: 900,
                  fadeInDuration: const Duration(milliseconds: 180),
                  placeholder: (_, _) => const _GradientBannerBackdrop(),
                  errorWidget: (_, _, _) => const _GradientBannerBackdrop(),
                )
              else
                const _GradientBannerBackdrop(),

              // Readability scrim over photo / subtle depth over gradient
              DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.centerLeft,
                    end: Alignment.centerRight,
                    stops: const [0.0, 0.58, 1.0],
                    colors: hasBanner
                        ? [
                            const Color(0xFF111827).withValues(alpha: 0.84),
                            const Color(0xFF111827).withValues(alpha: 0.56),
                            const Color(0xFF111827).withValues(alpha: 0.24),
                          ]
                        : [
                            Colors.black.withValues(alpha: 0.14),
                            Colors.transparent,
                            Colors.black.withValues(alpha: 0.08),
                          ],
                  ),
                ),
              ),

              // Foreground banner content
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.all(1.5),
                          decoration: const BoxDecoration(
                            color: Colors.white,
                            shape: BoxShape.circle,
                          ),
                          child: CouponShopLogo(
                            key: ValueKey('banner_coupon_logo_$shopId'),
                            shopId: shopId,
                            shopName: shopName,
                            size: 30,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            displayShop,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AppFonts.poppins(
                              fontSize: 13,
                              fontWeight: FontWeight.w700,
                              color: Colors.white,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const Spacer(),
                    Text(
                      discountHeadline,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppFonts.poppins(
                        fontSize: 23,
                        fontWeight: FontWeight.w800,
                        color: Colors.white,
                        height: 1.1,
                      ).copyWith(
                        shadows: [
                          Shadow(
                            offset: const Offset(0, 2),
                            blurRadius: 8,
                            color: Colors.black.withValues(alpha: 0.35),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      offerSub,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppFonts.poppins(
                        fontSize: 12,
                        fontWeight: FontWeight.w500,
                        color: Colors.white.withValues(alpha: 0.92),
                        height: 1.25,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        if (validity != null)
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.black.withValues(alpha: 0.3),
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              context.trArgs('coupon.until_short', {
                                'date': validity,
                              }),
                              style: AppFonts.poppins(
                                fontSize: 10.5,
                                fontWeight: FontWeight.w600,
                                color: Colors.white.withValues(alpha: 0.94),
                              ),
                            ),
                          ),
                        const Spacer(),
                        Container(
                          width: 28,
                          height: 28,
                          decoration: const BoxDecoration(
                            color: Colors.white,
                            shape: BoxShape.circle,
                          ),
                          child: const Icon(
                            Icons.arrow_forward_rounded,
                            size: 16,
                            color: AppColors.primary,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _GradientBannerBackdrop extends StatelessWidget {
  const _GradientBannerBackdrop();

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: const BoxDecoration(gradient: AppColors.primaryGradient),
      child: Stack(
        children: [
          Positioned(
            right: -28,
            top: -32,
            child: Container(
              width: 140,
              height: 140,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: Colors.white.withValues(alpha: 0.12),
              ),
            ),
          ),
          Positioned(
            right: 48,
            bottom: -44,
            child: Container(
              width: 110,
              height: 110,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: Colors.white.withValues(alpha: 0.08),
              ),
            ),
          ),
        ],
      ),
    );
  }
}


