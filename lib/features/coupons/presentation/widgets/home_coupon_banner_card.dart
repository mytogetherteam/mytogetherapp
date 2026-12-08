import 'dart:math' as math;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:mytogetherapp/core/localization/app_translations.dart';
import 'package:mytogetherapp/core/theme/app_colors.dart';
import 'package:mytogetherapp/core/theme/app_fonts.dart';
import 'package:mytogetherapp/features/cart/data/coupon_service.dart';

import 'coupon_display.dart';

/// Bright, appetizing, conversion-focused hero voucher card shown in the Home
/// page top banner whenever the user has active usable coupons.
///
/// Features:
/// - True transparent perforated side notches (shadow excluded from cutouts)
/// - Crisp pearl-white / warm-blush editorial voucher canvas (no dark overlay)
/// - Full-color real restaurant banner showcase blended smoothly on the right
/// - Real restaurant logo + verified badge
/// - Brand-gradient discount anchor with generous Myanmar/Thai/EN line-height
/// - Real-data urgency / exclusivity pill + shimmering primary gradient CTA
class HomeCouponBannerCard extends StatefulWidget {
  final CouponModel coupon;
  final VoidCallback onTap;

  /// Pauses ambient pulse/sheen animations when the Home tab is off-screen.
  final bool animate;

  const HomeCouponBannerCard({
    super.key,
    required this.coupon,
    required this.onTap,
    this.animate = true,
  });

  @override
  State<HomeCouponBannerCard> createState() => _HomeCouponBannerCardState();
}

class _HomeCouponBannerCardState extends State<HomeCouponBannerCard>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ambientController;
  Future<CouponShopMedia?>? _shopMediaFuture;

  @override
  void initState() {
    super.initState();
    _ambientController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 3600),
    );
    if (widget.animate) {
      _ambientController.repeat();
    }
    _bindShopMedia();
  }

  void _bindShopMedia() {
    final shopId = widget.coupon.resolvedShopId;
    _shopMediaFuture = shopId != null
        ? CouponService.instance.fetchShopMedia(shopId)
        : null;
  }

  @override
  void didUpdateWidget(covariant HomeCouponBannerCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.coupon.resolvedShopId != widget.coupon.resolvedShopId) {
      _bindShopMedia();
    }
    if (oldWidget.animate != widget.animate) {
      if (widget.animate) {
        if (!_ambientController.isAnimating) {
          _ambientController.repeat();
        }
      } else {
        _ambientController.stop();
      }
    }
  }

  @override
  void dispose() {
    _ambientController.dispose();
    super.dispose();
  }

  String _shopName(BuildContext context) {
    final shop = widget.coupon.shop;
    if (shop == null) return context.tr('coupon.all_shops');
    final localized = context.localized(
      en: shop.nameEn,
      mm: shop.nameMm,
      th: shop.nameTh,
    );
    return localized.isNotEmpty ? localized : context.tr('coupon.all_shops');
  }

  String _offerDetail(BuildContext context) {
    final c = widget.coupon;
    if (c.isFreeItem) {
      final bogo = couponBogoGiftSummary(context, c).trim();
      if (bogo.isNotEmpty) return bogo;
    }
    final desc = c.description?.trim();
    if (desc != null && desc.isNotEmpty) return desc;
    return couponOfferLabel(context, c);
  }

  _UrgencyBadgeData _resolveUrgency(BuildContext context) {
    final c = widget.coupon;
    final until = c.validUntil?.toLocal();
    if (until != null) {
      final remaining = until.difference(DateTime.now());
      if (!remaining.isNegative) {
        if (remaining.inHours < 24) {
          final hours = remaining.inHours;
          final label = hours <= 1
              ? context.tr('coupon.hero_ends_today')
              : context.trArgs('coupon.hero_ends_in_hours', {'hours': '$hours'});
          return _UrgencyBadgeData(
            label: label,
            bgColor: const Color(0xFFE11D48),
            textColor: Colors.white,
            isUrgentPulse: true,
          );
        }
        if (remaining.inDays <= 7) {
          return _UrgencyBadgeData(
            label: context.trArgs('coupon.hero_ends_in_days', {
              'days': '${remaining.inDays}',
            }),
            bgColor: const Color(0xFFF97316),
            textColor: Colors.white,
            isUrgentPulse: true,
          );
        }
      }
    }

    if (c.isEarlyBird) {
      return _UrgencyBadgeData(
        label: context.tr('coupon.hero_early_bird_vip'),
        bgColor: const Color(0xFFD97706),
        textColor: Colors.white,
        icon: Icons.bolt_rounded,
      );
    }

    if (c.isReferral) {
      return _UrgencyBadgeData(
        label: context.tr('coupon.hero_referral_vip'),
        bgColor: const Color(0xFF059669),
        textColor: Colors.white,
        icon: Icons.card_giftcard_rounded,
      );
    }

    if (c.limitType.toUpperCase() == 'ONE_TIME') {
      return _UrgencyBadgeData(
        label: context.tr('coupon.hero_one_time_badge'),
        bgColor: AppColors.primary,
        textColor: Colors.white,
        icon: Icons.local_fire_department_rounded,
      );
    }

    return _UrgencyBadgeData(
      label: context.tr('coupon.hero_unlocked'),
      bgColor: AppColors.primary,
      textColor: Colors.white,
      icon: Icons.auto_awesome_rounded,
    );
  }

  @override
  Widget build(BuildContext context) {
    final coupon = widget.coupon;
    final shopName = _shopName(context);
    final discountHeadline = couponDiscountLabel(context, coupon);
    final offerDetail = _offerDetail(context);
    final urgency = _resolveUrgency(context);
    final validity = couponValidityLabel(context, coupon);
    final isOneTime = coupon.limitType.toUpperCase() == 'ONE_TIME';

    final inlineLogo = CouponService.resolveImageUrl(coupon.shop?.logoUrl);
    final inlineBanner = CouponService.resolveImageUrl(coupon.shop?.coverUrl);

    const double borderRadius = 18;
    const double notchRadius = 8.5;

    return RepaintBoundary(
      child: GestureDetector(
        onTap: widget.onTap,
        child: FutureBuilder<CouponShopMedia?>(
          future: _shopMediaFuture,
          builder: (context, snapshot) {
            final media = snapshot.data;
            final bannerUrl = media?.bannerUrl ?? inlineBanner;
            final logoUrl = media?.logoUrl ?? inlineLogo;
            final isVerified = media?.isVerified ?? false;
            final hasBannerPhoto = bannerUrl != null && bannerUrl.isNotEmpty;

            return Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: CustomPaint(
                // Soft perimeter shadow clipped OUTSIDE the outer card rect so
                // the left & right half-circle cutouts stay 100% transparent.
                painter: const _OuterOnlyVoucherShadowPainter(
                  borderRadius: borderRadius,
                ),
                child: ClipPath(
                  clipper: const _VoucherTicketClipper(
                    borderRadius: borderRadius,
                    notchRadius: notchRadius,
                  ),
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      // 1. Bright pearl-white to soft warm rose-cream voucher base
                      const DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                            colors: [
                              Color(0xFFFFFFFF),
                              Color(0xFFFFF8FA),
                              Color(0xFFFFF4EE),
                            ],
                          ),
                        ),
                      ),

                      // 2. Full-color appetizing real restaurant banner showcase
                      // positioned cleanly on the right above the footer tear-line
                      // (no black overlay!)
                      Positioned(
                        top: 0,
                        right: 0,
                        bottom: 48,
                        width: 170,
                        child: hasBannerPhoto
                            ? Stack(
                                fit: StackFit.expand,
                                children: [
                                  CachedNetworkImage(
                                    imageUrl: bannerUrl,
                                    memCacheWidth: 720,
                                    fit: BoxFit.cover,
                                    alignment: Alignment.center,
                                    fadeInDuration: const Duration(
                                      milliseconds: 200,
                                    ),
                                    placeholder: (_, _) =>
                                        const _SoftBannerFallbackArt(),
                                    errorWidget: (_, _, _) =>
                                        const _SoftBannerFallbackArt(),
                                  ),
                                  // Smooth bright white feather melting photo
                                  // into the clean left content canvas
                                  const DecoratedBox(
                                    decoration: BoxDecoration(
                                      gradient: LinearGradient(
                                        begin: Alignment.centerLeft,
                                        end: Alignment.centerRight,
                                        stops: [0.0, 0.34, 0.65, 1.0],
                                        colors: [
                                          Color(0xFFFFFFFF),
                                          Color(0xCCFFF9FB),
                                          Color(0x22FFFFFF),
                                          Color(0x00FFFFFF),
                                        ],
                                      ),
                                    ),
                                  ),
                                  // Subtle bottom feather into tear-line
                                  const DecoratedBox(
                                    decoration: BoxDecoration(
                                      gradient: LinearGradient(
                                        begin: Alignment.bottomCenter,
                                        end: Alignment.topCenter,
                                        stops: [0.0, 0.30, 1.0],
                                        colors: [
                                          Color(0xE6FFF7F9),
                                          Color(0x00FFF7F9),
                                          Color(0x00FFFFFF),
                                        ],
                                      ),
                                    ),
                                  ),
                                ],
                              )
                            : const _SoftBannerFallbackArt(),
                      ),

                      // 3. Soft blush-tinted footer strip below the tear-line
                      Positioned(
                        left: 0,
                        right: 0,
                        bottom: 0,
                        height: 48,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.centerLeft,
                              end: Alignment.centerRight,
                              colors: [
                                const Color(0xFFFFF2F6),
                                const Color(0xFFFFF5EE),
                              ],
                            ),
                          ),
                        ),
                      ),

                      // 4. Crisp voucher border + rose-tinted dashed tear-line
                      Positioned.fill(
                        child: IgnorePointer(
                          child: CustomPaint(
                            painter: _VoucherTicketBorderPainter(
                              borderRadius: borderRadius,
                              notchRadius: notchRadius,
                              borderColor: AppColors.primary.withValues(
                                alpha: 0.16,
                              ),
                              dashColor: AppColors.primary.withValues(
                                alpha: 0.24,
                              ),
                            ),
                          ),
                        ),
                      ),

                      // 6. Foreground editorial content
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          // UPPER OFFER SECTION
                          Expanded(
                            child: Padding(
                              padding: const EdgeInsets.fromLTRB(
                                15,
                                11,
                                12,
                                6,
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  // Top Row: Real restaurant logo + name + urgency pill
                                  Row(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.center,
                                    children: [
                                      _HeroRestaurantLogo(
                                        logoUrl: logoUrl,
                                        shopName: shopName,
                                      ),
                                      const SizedBox(width: 8),
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            Row(
                                              children: [
                                                Flexible(
                                                  child: Text(
                                                    shopName,
                                                    style: AppFonts.poppins(
                                                      fontSize: 13,
                                                      fontWeight:
                                                          FontWeight.w700,
                                                      color: const Color(
                                                        0xFF18181B,
                                                      ),
                                                      height: 1.2,
                                                    ),
                                                    maxLines: 1,
                                                    overflow:
                                                        TextOverflow.ellipsis,
                                                  ),
                                                ),
                                                if (isVerified) ...[
                                                  const SizedBox(width: 4),
                                                  const Icon(
                                                    Icons.verified_rounded,
                                                    size: 13.5,
                                                    color: Color(0xFF0EA5E9),
                                                  ),
                                                ],
                                              ],
                                            ),
                                            Text(
                                              coupon.name,
                                              style: AppFonts.poppins(
                                                fontSize: 10.5,
                                                fontWeight: FontWeight.w600,
                                                color: AppColors.primary,
                                                height: 1.25,
                                              ),
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                            ),
                                          ],
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      _UrgencyPill(
                                        data: urgency,
                                        animation: _ambientController,
                                        animate: widget.animate,
                                      ),
                                    ],
                                  ),

                                  const Spacer(),

                                  // Discount anchor + description kept cleanly
                                  // in the bright left ~64% zone so it never
                                  // collides with the right food showcase
                                  FractionallySizedBox(
                                    widthFactor: hasBannerPhoto ? 0.68 : 1.0,
                                    alignment: Alignment.centerLeft,
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        FittedBox(
                                          fit: BoxFit.scaleDown,
                                          alignment: Alignment.centerLeft,
                                          child: ShaderMask(
                                            shaderCallback: (bounds) =>
                                                AppColors.primaryGradient
                                                    .createShader(bounds),
                                            child: Text(
                                              discountHeadline.toUpperCase(),
                                              style: AppFonts.poppins(
                                                fontSize: 23,
                                                fontWeight: FontWeight.w800,
                                                color: Colors.white,
                                                letterSpacing: -0.3,
                                                height: 1.32,
                                              ),
                                            ),
                                          ),
                                        ),
                                        Text(
                                          offerDetail,
                                          style: AppFonts.poppins(
                                            fontSize: 11,
                                            fontWeight: FontWeight.w500,
                                            color: const Color(0xFF52525B),
                                            height: 1.25,
                                          ),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),

                          // LOWER FOOTER STRIP (48px tall, aligned with notches)
                          SizedBox(
                            height: 48,
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 15,
                              ),
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.center,
                                children: [
                                  Expanded(
                                    child: Row(
                                      children: [
                                        Icon(
                                          validity != null
                                              ? Icons.schedule_rounded
                                              : Icons.local_activity_rounded,
                                          size: 13,
                                          color: urgency.isUrgentPulse
                                              ? const Color(0xFFE11D48)
                                              : const Color(0xFF71717A),
                                        ),
                                        const SizedBox(width: 5),
                                        Flexible(
                                          child: Text(
                                            validity != null
                                                ? context.trArgs(
                                                    'coupon.until_short',
                                                    {'date': validity},
                                                  )
                                                : (isOneTime
                                                      ? context.tr(
                                                          'coupon.one_time',
                                                        )
                                                      : context.tr(
                                                          'coupon.hero_dont_miss',
                                                        )),
                                            style: AppFonts.poppins(
                                              fontSize: 11,
                                              fontWeight: FontWeight.w600,
                                              color: urgency.isUrgentPulse
                                                  ? const Color(0xFFBE123C)
                                                  : const Color(0xFF52525B),
                                              height: 1.2,
                                            ),
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  _ClaimCtaButton(
                                    label: context.tr('coupon.hero_claim_now'),
                                    animation: _ambientController,
                                    animate: widget.animate,
                                  ),
                                ],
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
          },
        ),
      ),
    );
  }
}

class _SoftBannerFallbackArt extends StatelessWidget {
  const _SoftBannerFallbackArt();

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        const DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.centerLeft,
              end: Alignment.centerRight,
              colors: [
                Color(0x00FFFFFF),
                Color(0x33FDE2EA),
                Color(0x66FFE4D6),
              ],
            ),
          ),
        ),
        Positioned(
          right: -18,
          top: -16,
          child: Container(
            width: 108,
            height: 108,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: RadialGradient(
                colors: [
                  AppColors.secondary.withValues(alpha: 0.22),
                  AppColors.primary.withValues(alpha: 0.08),
                  Colors.transparent,
                ],
              ),
            ),
          ),
        ),
        Positioned(
          right: 16,
          bottom: 10,
          child: Transform.rotate(
            angle: -0.18,
            child: Icon(
              Icons.confirmation_number_rounded,
              size: 56,
              color: AppColors.primary.withValues(alpha: 0.12),
            ),
          ),
        ),
      ],
    );
  }
}

class _HeroRestaurantLogo extends StatelessWidget {
  final String? logoUrl;
  final String shopName;

  const _HeroRestaurantLogo({
    required this.logoUrl,
    required this.shopName,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 34,
      height: 34,
      padding: const EdgeInsets.all(1.5),
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: AppColors.primaryGradient,
        boxShadow: [
          BoxShadow(
            color: AppColors.primary.withValues(alpha: 0.22),
            blurRadius: 6,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: ClipOval(
        child: Container(
          color: Colors.white,
          child: (logoUrl != null && logoUrl!.isNotEmpty)
              ? CachedNetworkImage(
                  imageUrl: logoUrl!,
                  memCacheWidth: 120,
                  fit: BoxFit.cover,
                  placeholder: (_, _) => _fallback(),
                  errorWidget: (_, _, _) => _fallback(),
                )
              : _fallback(),
        ),
      ),
    );
  }

  Widget _fallback() {
    final trimmed = shopName.trim();
    final letter = trimmed.isNotEmpty ? trimmed[0].toUpperCase() : '★';
    return Container(
      color: AppColors.primary.withValues(alpha: 0.1),
      alignment: Alignment.center,
      child: Text(
        letter,
        style: AppFonts.poppins(
          fontSize: 14,
          fontWeight: FontWeight.w700,
          color: AppColors.primary,
        ),
      ),
    );
  }
}

class _UrgencyBadgeData {
  final String label;
  final Color bgColor;
  final Color textColor;
  final bool isUrgentPulse;
  final IconData? icon;

  const _UrgencyBadgeData({
    required this.label,
    required this.bgColor,
    required this.textColor,
    this.isUrgentPulse = false,
    this.icon,
  });
}

class _UrgencyPill extends StatelessWidget {
  final _UrgencyBadgeData data;
  final Animation<double> animation;
  final bool animate;

  const _UrgencyPill({
    required this.data,
    required this.animation,
    required this.animate,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8.5, vertical: 4),
      decoration: BoxDecoration(
        color: data.bgColor,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: Colors.white.withValues(alpha: 0.92),
          width: 1.2,
        ),
        boxShadow: [
          BoxShadow(
            color: data.bgColor.withValues(alpha: 0.32),
            blurRadius: 6,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (data.isUrgentPulse) ...[
            if (animate)
              AnimatedBuilder(
                animation: animation,
                builder: (_, _) {
                  final pulse =
                      0.45 + 0.55 * math.sin(animation.value * math.pi * 4);
                  return Container(
                    width: 6,
                    height: 6,
                    decoration: BoxDecoration(
                      color: data.textColor.withValues(alpha: pulse),
                      shape: BoxShape.circle,
                    ),
                  );
                },
              )
            else
              Container(
                width: 6,
                height: 6,
                decoration: BoxDecoration(
                  color: data.textColor,
                  shape: BoxShape.circle,
                ),
              ),
            const SizedBox(width: 5),
          ] else if (data.icon != null) ...[
            Icon(data.icon, size: 11, color: data.textColor),
            const SizedBox(width: 4),
          ],
          Text(
            data.label,
            style: AppFonts.poppins(
              fontSize: 9.5,
              fontWeight: FontWeight.w700,
              color: data.textColor,
              letterSpacing: 0.15,
              height: 1.15,
            ),
          ),
        ],
      ),
    );
  }
}

class _ClaimCtaButton extends StatelessWidget {
  final String label;
  final Animation<double> animation;
  final bool animate;

  const _ClaimCtaButton({
    required this.label,
    required this.animation,
    required this.animate,
  });

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(20),
      child: Stack(
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 6.5),
            decoration: BoxDecoration(
              gradient: AppColors.primaryGradient,
              borderRadius: BorderRadius.circular(20),
              boxShadow: [
                BoxShadow(
                  color: AppColors.primary.withValues(alpha: 0.34),
                  blurRadius: 8,
                  offset: const Offset(0, 3),
                ),
              ],
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  label,
                  style: AppFonts.poppins(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: Colors.white,
                    height: 1.2,
                  ),
                ),
                const SizedBox(width: 4),
                const Icon(
                  Icons.arrow_forward_rounded,
                  size: 13,
                  color: Colors.white,
                ),
              ],
            ),
          ),
          // Subtle light sheen sweeping across the CTA button
          if (animate)
            Positioned.fill(
              child: IgnorePointer(
                child: AnimatedBuilder(
                  animation: animation,
                  builder: (_, _) {
                    final t = animation.value;
                    if (t > 0.32) return const SizedBox.shrink();
                    final progress = t / 0.32;
                    final x = -1.6 + (progress * 3.2);
                    return DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment(x, -0.5),
                          end: Alignment(x + 0.65, 0.5),
                          colors: [
                            Colors.transparent,
                            Colors.white.withValues(alpha: 0.28),
                            Colors.transparent,
                          ],
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Tear-line Y position, aligned cleanly with the 48px footer strip.
double _voucherNotchY(Size size) =>
    (size.height - 48).clamp(size.height * 0.5, size.height - 28);

/// Builds a classic voucher path with rounded corners and left/right concave
/// semi-circular ticket notches aligned with the footer tear-line.
Path _buildVoucherPath(Size size, double r, double notchRadius) {
  final notchY = _voucherNotchY(size);
  final path = Path()
    ..moveTo(r, 0)
    ..lineTo(size.width - r, 0)
    ..quadraticBezierTo(size.width, 0, size.width, r)
    ..lineTo(size.width, notchY - notchRadius)
    ..arcToPoint(
      Offset(size.width, notchY + notchRadius),
      radius: Radius.circular(notchRadius),
      clockwise: false,
    )
    ..lineTo(size.width, size.height - r)
    ..quadraticBezierTo(size.width, size.height, size.width - r, size.height)
    ..lineTo(r, size.height)
    ..quadraticBezierTo(0, size.height, 0, size.height - r)
    ..lineTo(0, notchY + notchRadius)
    ..arcToPoint(
      Offset(0, notchY - notchRadius),
      radius: Radius.circular(notchRadius),
      clockwise: false,
    )
    ..lineTo(0, r)
    ..quadraticBezierTo(0, 0, r, 0)
    ..close();
  return path;
}

class _VoucherTicketClipper extends CustomClipper<Path> {
  final double borderRadius;
  final double notchRadius;

  const _VoucherTicketClipper({
    required this.borderRadius,
    required this.notchRadius,
  });

  @override
  Path getClip(Size size) => _buildVoucherPath(size, borderRadius, notchRadius);

  @override
  bool shouldReclip(covariant _VoucherTicketClipper oldClipper) =>
      oldClipper.borderRadius != borderRadius ||
      oldClipper.notchRadius != notchRadius;
}

/// Paints a soft drop shadow ONLY outside the card's outer rounded rectangle,
/// leaving the concave left & right half-circle cutouts 100% transparent.
class _OuterOnlyVoucherShadowPainter extends CustomPainter {
  final double borderRadius;

  const _OuterOnlyVoucherShadowPainter({required this.borderRadius});

  @override
  void paint(Canvas canvas, Size size) {
    final outerRRect = RRect.fromRectAndRadius(
      Offset.zero & size,
      Radius.circular(borderRadius),
    );
    final outerPath = Path()..addRRect(outerRRect);
    final clipOutPath = Path.combine(
      PathOperation.difference,
      Path()..addRect(Rect.fromLTWH(-24, -24, size.width + 48, size.height + 48)),
      outerPath,
    );

    canvas.save();
    canvas.clipPath(clipOutPath);
    final shadowPaint = Paint()
      ..color = AppColors.primary.withValues(alpha: 0.14)
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 10);
    canvas.drawRRect(outerRRect.shift(const Offset(0, 4)), shadowPaint);
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _OuterOnlyVoucherShadowPainter oldDelegate) =>
      oldDelegate.borderRadius != borderRadius;
}

class _VoucherTicketBorderPainter extends CustomPainter {
  final double borderRadius;
  final double notchRadius;
  final Color borderColor;
  final Color dashColor;

  const _VoucherTicketBorderPainter({
    required this.borderRadius,
    required this.notchRadius,
    required this.borderColor,
    required this.dashColor,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final path = _buildVoucherPath(size, borderRadius, notchRadius);
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.1
      ..color = borderColor;
    canvas.drawPath(path, paint);

    // Delicate dashed perforation tear-line connecting the side notches.
    final notchY = _voucherNotchY(size);
    final dashPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.1
      ..color = dashColor;
    const dashWidth = 5.0;
    const dashGap = 4.0;
    double x = notchRadius + 7;
    final endX = size.width - notchRadius - 7;
    while (x < endX) {
      final nextX = math.min(x + dashWidth, endX);
      canvas.drawLine(Offset(x, notchY), Offset(nextX, notchY), dashPaint);
      x += dashWidth + dashGap;
    }
  }

  @override
  bool shouldRepaint(covariant _VoucherTicketBorderPainter oldDelegate) =>
      oldDelegate.borderRadius != borderRadius ||
      oldDelegate.notchRadius != notchRadius ||
      oldDelegate.borderColor != borderColor ||
      oldDelegate.dashColor != dashColor;
}
