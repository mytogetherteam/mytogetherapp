import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:dio/dio.dart';
import 'package:dio_cache_interceptor/dio_cache_interceptor.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:mytogetherapp/core/auth/auth_service.dart';
import 'package:mytogetherapp/core/localization/app_translations.dart';
import 'package:mytogetherapp/core/localization/locale_controller.dart';
import 'package:mytogetherapp/core/location/geo_distance.dart';
import 'package:mytogetherapp/core/location/location_refresh_mixin.dart';
import 'package:mytogetherapp/core/network/api_client.dart';
import 'package:mytogetherapp/core/network/dio_error_message.dart';
import 'package:mytogetherapp/core/presentation/widgets/gradient_text.dart';
import 'package:mytogetherapp/core/presentation/widgets/menu_image_placeholder.dart';
import 'package:mytogetherapp/core/theme/app_colors.dart';
import 'package:mytogetherapp/core/theme/app_fonts.dart';
import 'package:mytogetherapp/core/utils/price_formatter.dart';
import 'package:mytogetherapp/features/auth/data/repositories/user_location_repository.dart';
import 'package:mytogetherapp/features/home/data/flash_items_cache.dart';
import 'package:mytogetherapp/features/home/data/nearby_radius.dart';
import 'package:mytogetherapp/features/home/data/shop_order_state_cache.dart';
import 'package:mytogetherapp/features/home/presentation/screens/restaurant_detail_page.dart';
import 'package:mytogetherapp/features/wishlist/data/repositories/wishlist_repository.dart';
import 'package:mytogetherapp/features/wishlist/presentation/wishlist_favorite_action.dart';
import 'package:phosphoricons_flutter/phosphoricons_flutter.dart';

import 'image_skeleton_loader.dart';
import 'menu_item_discount_badge.dart';
import 'order_unavailability_ui.dart';

/// Live flash drops and live flash deals presented as a high-impact
/// Obsidian-Velvet Luxury Flash Drop banner with adaptive 1-item spotlight,
/// 2-item balanced grid, and 3+ horizontal carousel layouts.
///
/// Guests see nothing. The row stays hidden until an event has started.
/// A failed load still shows a retry.
class FlashEventsSection extends StatefulWidget {
  /// When null, the section uses the admin distance (fallback 10 km).
  final double? radiusKm;
  final double topGap;

  /// Space under the showcase container. Home passes a smaller value because
  /// "Restaurants Nearby" still adds its own top gap.
  final double gapBelow;

  /// Notified whenever the live flash deals presence changes (e.g. `false` when
  /// signed out or no flash event is currently live; `true` when 1+ deals exist).
  final ValueChanged<bool>? onHasLiveDealsChanged;

  const FlashEventsSection({
    super.key,
    this.radiusKm,
    this.topGap = 12,
    this.gapBelow = 36,
    this.onHasLiveDealsChanged,
  });

  @override
  State<FlashEventsSection> createState() => _FlashEventsSectionState();
}

class _FlashDish {
  final int id;
  final int shopId;
  final String name;
  final String shopName;
  final String imageUrl;
  final double price;
  final double? originalPrice;
  final double? discountPercentage;
  final String currency;
  final double? distanceKm;
  final bool isFavorite;
  final DateTime? endsAt;
  final int? remainingQuantity;
  final int? totalQuantity;

  const _FlashDish({
    required this.id,
    required this.shopId,
    required this.name,
    required this.shopName,
    required this.imageUrl,
    required this.price,
    required this.currency,
    this.originalPrice,
    this.discountPercentage,
    this.distanceKm,
    this.isFavorite = false,
    this.endsAt,
    this.remainingQuantity,
    this.totalQuantity,
  });

  _FlashDish withEndsAt(DateTime? endsAt) {
    return _FlashDish(
      id: id,
      shopId: shopId,
      name: name,
      shopName: shopName,
      imageUrl: imageUrl,
      price: price,
      currency: currency,
      originalPrice: originalPrice,
      discountPercentage: discountPercentage,
      distanceKm: distanceKm,
      isFavorite: isFavorite,
      endsAt: endsAt,
      remainingQuantity: remainingQuantity,
      totalQuantity: totalQuantity,
    );
  }
}

class _FlashEventsSectionState extends State<FlashEventsSection>
    with LocationRefreshMixin {
  Future<List<_FlashDish>>? _future;

  /// True after a build that hid the row because the user was signed out.
  /// The next signed-in build must fetch; the old future is an empty guest skip.
  bool _skippedAsGuest = false;

  /// The end instant we already reloaded for, so a clock that is still at
  /// zero cannot request another fetch on every rebuild.
  DateTime? _reloadedForEnd;
  bool? _lastReportedHasLiveDeals;

  void _notifyLiveDeals(bool hasLiveDeals) {
    if (_lastReportedHasLiveDeals == hasLiveDeals) return;
    _lastReportedHasLiveDeals = hasLiveDeals;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        widget.onHasLiveDealsChanged?.call(hasLiveDeals);
      }
    });
  }

  double _rowHeight(BuildContext context) {
    final scale = MediaQuery.textScalerOf(context).scale(1);
    final extra = scale <= 1 ? 0.0 : 100 * (scale - 1);
    return 212 + extra;
  }

  double _spotlightHeight(BuildContext context) {
    final scale = MediaQuery.textScalerOf(context).scale(1);
    final extra = scale <= 1 ? 0.0 : 54 * (scale - 1);
    return 130 + extra;
  }

  @override
  void initState() {
    super.initState();
    _future = _load();
  }

  @override
  void onActiveLocationChanged() {
    setState(() {
      _future = _load();
    });
  }

  void _reload() {
    setState(() {
      _future = _load();
    });
  }

  void _reloadAfterEnd(DateTime end) {
    if (_reloadedForEnd == end) return;
    _reloadedForEnd = end;
    _reload();
  }

  Future<List<_FlashDish>> _load() async {
    if (!AuthService().isLoggedIn) {
      _notifyLiveDeals(false);
      return const [];
    }
    try {
      final coords =
          await UserLocationRepository.instance.resolveActiveCoordinates();
      final radiusKm = widget.radiusKm ?? await NearbyRadius.currentKm();
      final response = await ApiClient().dio.get(
        '${ApiClient.apiPrefix}/user/flash-events',
        queryParameters: {
          'page': 1,
          'size': 40,
          'latitude': coords.lat,
          'longitude': coords.lon,
          'radiusKm': radiusKm,
          'deliveryEnabled': true,
        },
        options: Options(
          extra: {
            '@dio_cache_interceptor@': CacheOptions(
              store: MemCacheStore(),
              policy: CachePolicy.refresh,
            ),
          },
        ),
      );
      final dishes = _parse(response.data, coords.lat, coords.lon);
      _notifyLiveDeals(dishes.isNotEmpty);
      return dishes;
    } catch (error, stack) {
      _notifyLiveDeals(false);
      if (kDebugMode) {
        debugPrint('FlashEventsSection: $error\n$stack');
      }
      rethrow;
    }
  }

  List<_FlashDish> _parse(dynamic body, double originLat, double originLon) {
    final raw = body is Map ? body['data'] : null;
    if (raw is! List) return const [];
    final dishes = <_FlashDish>[];
    final indexById = <int, int>{};
    for (final event in raw) {
      if (event is! Map) continue;
      final startsAt = _asDate(event['startTime']);
      if (startsAt != null && startsAt.isAfter(DateTime.now())) continue;
      if (event['phase']?.toString() != 'LIVE') continue;
      final endsAt = _asDate(event['endTime']);
      final items = event['items'];
      if (items is! List) continue;
      for (final item in items) {
        if (item is! Map) continue;
        final id = _asInt(item['id']);
        if (id == null) continue;
        final existing = indexById[id];
        if (existing != null) {
          final sooner = _sooner(dishes[existing].endsAt, endsAt);
          if (sooner != dishes[existing].endsAt) {
            dishes[existing] = dishes[existing].withEndsAt(sooner);
          }
          continue;
        }
        if (item['deliveryEnabled'] == false) continue;
        final shop = item['shop'];
        final shopMap = shop is Map ? shop : null;
        if (shopMap?['deliveryEnabled'] == false) continue;
        final shopId = _asInt(item['shopId']) ?? _asInt(shopMap?['id']);
        if (shopId == null) continue;
        final price = _asDouble(item['price']);
        if (price == null) continue;
        final original = _asDouble(item['originalPrice']);
        final discountPct = _asDouble(
          item['discountPercentage'] ?? item['discountPercent'],
        );
        final remainingQty = _asInt(
          item['remainingQuantity'] ??
              item['stockLeft'] ??
              item['quantityLeft'] ??
              item['remainingStock'] ??
              item['availableQuantity'],
        );
        final totalQty = _asInt(
          item['totalQuantity'] ??
              item['maxQuantity'] ??
              item['stockLimit'] ??
              item['limit'] ??
              item['initialQuantity'],
        );
        final shopLat = _asDouble(shopMap?['latitude']);
        final shopLon = _asDouble(shopMap?['longitude']);
        dishes.add(
          _FlashDish(
            id: id,
            shopId: shopId,
            name: LocaleController.instance.localizedOr(
              item['nameEn']?.toString() ?? '',
              en: item['nameEn']?.toString(),
              mm: item['nameMm']?.toString(),
              th: item['nameTh']?.toString(),
            ),
            shopName: LocaleController.instance.localizedOr(
              item['shopName']?.toString() ??
                  shopMap?['nameEn']?.toString() ??
                  '',
              en: shopMap?['nameEn']?.toString(),
              mm: shopMap?['nameMm']?.toString(),
              th: shopMap?['nameTh']?.toString(),
            ),
            imageUrl: item['imageUrl']?.toString() ?? '',
            price: price,
            originalPrice:
                original != null && original > price ? original : null,
            discountPercentage:
                discountPct != null && discountPct > 0 ? discountPct : null,
            currency: item['currency']?.toString() ?? '฿',
            distanceKm: shopLat == null || shopLon == null
                ? null
                : GeoDistance.estimatedRoutingKm(
                    originLat,
                    originLon,
                    shopLat,
                    shopLon,
                  ),
            isFavorite: item['isFavorite'] == true,
            endsAt: endsAt,
            remainingQuantity:
                remainingQty != null && remainingQty >= 0 ? remainingQty : null,
            totalQuantity: totalQty != null && totalQty > 0 ? totalQty : null,
          ),
        );
        indexById[id] = dishes.length - 1;
      }
    }
    // Prime shared FlashItemsCache for free so RestaurantDetailPage & MenuDetailPage
    // highlight live flash items instantly with zero extra API calls.
    FlashItemsCache.instance.recordItems(
      dishes.map(
        (d) => FlashItemMeta(
          menuItemId: d.id,
          shopId: d.shopId,
          endsAt: d.endsAt,
        ),
      ),
      replaceAll: true,
    );
    return dishes;
  }

  @override
  Widget build(BuildContext context) {
    if (!AuthService().isLoggedIn) {
      _skippedAsGuest = true;
      _notifyLiveDeals(false);
      return const SizedBox.shrink();
    }
    if (_skippedAsGuest) {
      _skippedAsGuest = false;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && AuthService().isLoggedIn) _reload();
      });
    }

    return FutureBuilder<List<_FlashDish>>(
      future: _future,
      builder: (context, snapshot) {
        final waiting = snapshot.connectionState == ConnectionState.waiting &&
            !snapshot.hasData &&
            !snapshot.hasError;
        final dishes = snapshot.data ?? const <_FlashDish>[];
        if (waiting || (!snapshot.hasError && dishes.isEmpty)) {
          return const SizedBox.shrink();
        }
        final span = snapshot.hasError ? null : _endSpan(dishes);

        // Compact retry fallback only when loading fails (hidden when simply empty).
        if (snapshot.hasError) {
          return Padding(
            padding: EdgeInsets.fromLTRB(16, widget.topGap, 16, widget.gapBelow),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Icon(
                      Icons.bolt_rounded,
                      color: AppColors.primary,
                      size: 20,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      context.tr('home.flash_now'),
                      style: AppFonts.poppins(
                        fontWeight: FontWeight.w700,
                        fontSize: 18,
                        color: const Color(0xFF161823),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        userFacingError(snapshot.error!),
                        style: AppFonts.poppins(
                          fontSize: 13,
                          color: const Color(0xFF6B7280),
                        ),
                      ),
                    ),
                    TextButton(
                      onPressed: _reload,
                      style: TextButton.styleFrom(
                        foregroundColor: AppColors.primary,
                      ),
                      child: Text(
                        context.tr('common.retry'),
                        style: AppFonts.poppins(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          );
        }

        final rowHeight = _rowHeight(context);
        final Widget content;
        if (dishes.length == 1) {
          // Single live flash deal -> Full-width VIP Hero Spotlight Card (zero empty void!)
          content = Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 2),
            child: _FlashHeroSpotlightCard(
              dish: dishes.first,
              height: _spotlightHeight(context),
            ),
          );
        } else if (dishes.length == 2) {
          // Two live flash deals -> Balanced 2-column equal-width row (zero empty void!)
          content = Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 2),
            child: SizedBox(
              height: rowHeight,
              child: Row(
                children: [
                  Expanded(
                    child: _FlashSaleProductCard(
                      dish: dishes[0],
                      width: null,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: _FlashSaleProductCard(
                      dish: dishes[1],
                      width: null,
                    ),
                  ),
                ],
              ),
            ),
          );
        } else {
          // 3+ live flash deals -> Responsive rail showing 2 full cards + clear peek of card #3
          // plus a sleek scroll progress indicator & right-edge scroll hint.
          content = _FlashHorizontalRail(
            dishes: dishes,
            rowHeight: rowHeight,
          );
        }

        // Premium Obsidian-Velvet Luxury Flash Drop showcase banner
        return Padding(
          padding: EdgeInsets.fromLTRB(12, widget.topGap, 12, widget.gapBelow),
          child: Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(22),
              gradient: const LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  Color(0xFF14111D),
                  Color(0xFF231328),
                  Color(0xFF331326),
                ],
                stops: [0.0, 0.55, 1.0],
              ),
              border: Border.all(
                color: const Color(0xFFFFD666).withValues(alpha: 0.24),
                width: 1,
              ),
              boxShadow: [
                BoxShadow(
                  color: const Color(0xFF14111D).withValues(alpha: 0.24),
                  blurRadius: 20,
                  offset: const Offset(0, 8),
                ),
                BoxShadow(
                  color: AppColors.primary.withValues(alpha: 0.14),
                  blurRadius: 14,
                  offset: const Offset(0, 4),
                ),
              ],
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(21),
              child: Stack(
                children: [
                  // Luxury ambient rose-crimson & warm-gold mesh glow + delicate arcs
                  const Positioned.fill(
                    child: IgnorePointer(
                      child: CustomPaint(
                        painter: _FlashCampaignPatternPainter(),
                      ),
                    ),
                  ),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(14, 14, 14, 12),
                        child: _FlashBannerHeader(
                          span: span,
                          onExpired: _reloadAfterEnd,
                        ),
                      ),
                      content,
                      const SizedBox(height: 12),
                    ],
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Luxury dark obsidian ambient aura: soft brand-crimson & warm-gold radial
/// lighting plus delicate champagne-gold geometric arcs (VIP drop aesthetic).
class _FlashCampaignPatternPainter extends CustomPainter {
  const _FlashCampaignPatternPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final bounds = Rect.fromLTWH(0, 0, size.width, size.height);

    // Top-right warm crimson aura behind the countdown
    final topRightGlow = Paint()
      ..shader = RadialGradient(
        center: const Alignment(0.92, -0.85),
        radius: 0.95,
        colors: [
          AppColors.primary.withValues(alpha: 0.34),
          AppColors.primary.withValues(alpha: 0.08),
          Colors.transparent,
        ],
        stops: const [0.0, 0.48, 1.0],
      ).createShader(bounds);
    canvas.drawRect(bounds, topRightGlow);

    // Bottom-left warm coral-gold ambient aura
    final bottomLeftGlow = Paint()
      ..shader = RadialGradient(
        center: const Alignment(-0.90, 0.95),
        radius: 0.85,
        colors: [
          AppColors.secondary.withValues(alpha: 0.22),
          Colors.transparent,
        ],
      ).createShader(bounds);
    canvas.drawRect(bounds, bottomLeftGlow);

    // Subtle champagne-gold geometric accent rings in top-right
    final ringPaint = Paint()
      ..color = const Color(0xFFFFD666).withValues(alpha: 0.09)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0;
    final center = Offset(size.width * 0.92, size.height * 0.08);
    canvas.drawCircle(center, 72, ringPaint);
    canvas.drawCircle(center, 114, ringPaint);

    // Crisp subtle top inner highlight hairline
    final topRimPaint = Paint()
      ..shader = LinearGradient(
        begin: Alignment.centerLeft,
        end: Alignment.centerRight,
        colors: [
          Colors.white.withValues(alpha: 0.0),
          const Color(0xFFFFD666).withValues(alpha: 0.25),
          Colors.white.withValues(alpha: 0.0),
        ],
      ).createShader(Rect.fromLTWH(0, 0, size.width, 2))
      ..strokeWidth = 1.2;
    canvas.drawLine(Offset.zero, Offset(size.width, 0), topRimPaint);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

/// Two-tier luxury Flash Drop header:
/// Row 1: Gold-accented FLASH · LIVE eyebrow pill (left) + Live Countdown (right)
/// Row 2: Full-width expressive title & description (zero truncation on any language).
class _FlashBannerHeader extends StatelessWidget {
  final _EndSpan? span;
  final ValueChanged<DateTime> onExpired;

  const _FlashBannerHeader({
    required this.span,
    required this.onExpired,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        // Row 1: Eyebrow pill + Live Countdown
        Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3.5),
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.10),
                borderRadius: BorderRadius.circular(20),
                border: Border.all(
                  color: const Color(0xFFFFD666).withValues(alpha: 0.35),
                  width: 0.8,
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(
                    Icons.bolt_rounded,
                    color: Color(0xFFFFD666),
                    size: 13,
                  ),
                  const SizedBox(width: 2),
                  Text(
                    context.tr('home.flash_special_badge'),
                    style: AppFonts.poppins(
                      color: Colors.white,
                      fontSize: 10,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 0.6,
                      height: 1.1,
                    ),
                  ),
                  const SizedBox(width: 5),
                  Container(
                    width: 5,
                    height: 5,
                    decoration: const BoxDecoration(
                      color: Color(0xFFFFD666),
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 4),
                  Text(
                    context.tr('home.flash_live'),
                    style: AppFonts.poppins(
                      color: const Color(0xFFFFD666),
                      fontSize: 9.5,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 0.5,
                      height: 1.1,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            if (span != null)
              Expanded(
                child: Align(
                  alignment: Alignment.centerRight,
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerRight,
                    child: _FlashBannerCountdown(
                      span: span!,
                      onExpired: onExpired,
                    ),
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: 10),
        // Row 2: Full-width expressive localized title
        Text(
          context.tr('home.flash_now'),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: AppFonts.poppins(
            fontWeight: FontWeight.w800,
            fontSize: 17,
            color: Colors.white,
            letterSpacing: -0.2,
            height: 1.3,
          ),
        ),
        const SizedBox(height: 3),
        // Row 3: Full-width expressive localized description
        Text(
          context.tr('home.flash_subtitle'),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: AppFonts.poppins(
            fontSize: 11.5,
            fontWeight: FontWeight.w500,
            color: const Color(0xFFE7DCEB),
            height: 1.3,
          ),
        ),
      ],
    );
  }
}

/// High-contrast real-time 1-second ticking countdown (`2d 14:35:08` or `14:35:08`).
/// Pure white tiles with crimson digits on the vibrant banner; switches to
/// bright gold tiles in the final 1 hour for urgency.
class _FlashBannerCountdown extends StatefulWidget {
  final _EndSpan span;
  final ValueChanged<DateTime> onExpired;

  const _FlashBannerCountdown({
    required this.span,
    required this.onExpired,
  });

  @override
  State<_FlashBannerCountdown> createState() => _FlashBannerCountdownState();
}

class _FlashBannerCountdownState extends State<_FlashBannerCountdown> {
  Timer? _timer;
  bool _expired = false;

  @override
  void initState() {
    super.initState();
    _startTick();
  }

  @override
  void didUpdateWidget(covariant _FlashBannerCountdown oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.span.earliest != widget.span.earliest ||
        oldWidget.span.latest != widget.span.latest) {
      _expired = false;
      _startTick();
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _startTick() {
    _timer?.cancel();
    if (widget.span.earliest.difference(DateTime.now()) <= Duration.zero) {
      _notifyExpired();
      return;
    }
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      if (widget.span.earliest.difference(DateTime.now()) <= Duration.zero) {
        _timer?.cancel();
        _notifyExpired();
        return;
      }
      setState(() {});
    });
  }

  void _notifyExpired() {
    if (_expired) return;
    _expired = true;
    final end = widget.span.earliest;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      widget.onExpired(end);
    });
  }

  @override
  Widget build(BuildContext context) {
    final remaining = widget.span.earliest.difference(DateTime.now());
    final clamped = remaining.isNegative ? Duration.zero : remaining;
    final days = clamped.inDays;
    final hours = (clamped.inHours % 24).toString().padLeft(2, '0');
    final minutes = (clamped.inMinutes % 60).toString().padLeft(2, '0');
    final seconds = (clamped.inSeconds % 60).toString().padLeft(2, '0');
    final isFinalHour = clamped <= _countdownWindow;

    return Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Text(
          context.tr('home.flash_ends_in'),
          style: AppFonts.poppins(
            fontSize: 9.5,
            fontWeight: FontWeight.w600,
            color: const Color(0xFFFFD666),
            letterSpacing: 0.3,
            height: 1.1,
          ),
        ),
        const SizedBox(width: 6),
        if (days > 0) ...[
          _BannerDigitTile(text: '${days}d', urgent: isFinalHour),
          const SizedBox(width: 3.5),
        ],
        _BannerDigitTile(text: hours, urgent: isFinalHour),
        const _BannerColon(),
        _BannerDigitTile(text: minutes, urgent: isFinalHour),
        const _BannerColon(),
        _BannerDigitTile(text: seconds, urgent: isFinalHour),
      ],
    );
  }
}

class _BannerDigitTile extends StatelessWidget {
  final String text;
  final bool urgent;

  const _BannerDigitTile({required this.text, required this.urgent});

  @override
  Widget build(BuildContext context) {
    return Container(
      constraints: const BoxConstraints(minWidth: 22, minHeight: 21),
      padding: const EdgeInsets.symmetric(horizontal: 4.5, vertical: 2),
      decoration: BoxDecoration(
        color: urgent ? const Color(0xFFFFD666) : null,
        gradient: urgent ? null : AppColors.primaryGradient,
        borderRadius: BorderRadius.circular(5),
        boxShadow: [
          BoxShadow(
            color: (urgent ? const Color(0xFFFFD666) : AppColors.primary)
                .withValues(alpha: 0.32),
            blurRadius: 6,
            offset: const Offset(0, 1.5),
          ),
        ],
      ),
      child: Center(
        child: Text(
          text,
          style: AppFonts.poppins(
            color: urgent ? const Color(0xFF14111D) : Colors.white,
            fontSize: 11,
            fontWeight: FontWeight.w800,
            height: 1.15,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ),
    );
  }
}

class _BannerColon extends StatelessWidget {
  const _BannerColon();

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2),
      child: Text(
        ':',
        style: AppFonts.poppins(
          color: const Color(0xFFFFD666),
          fontSize: 11.5,
          fontWeight: FontWeight.w800,
          height: 1.0,
        ),
      ),
    );
  }
}

/// Full-width horizontal VIP Hero Spotlight Card shown when exactly 1 flash
/// dish is live — eliminates empty void space and showcases the single deal
/// with a large photo, prominent price, scarcity bar, and Grab Deal CTA.
class _FlashHeroSpotlightCard extends StatefulWidget {
  final _FlashDish dish;
  final double height;

  const _FlashHeroSpotlightCard({
    required this.dish,
    required this.height,
  });

  @override
  State<_FlashHeroSpotlightCard> createState() =>
      _FlashHeroSpotlightCardState();
}

class _FlashHeroSpotlightCardState extends State<_FlashHeroSpotlightCard> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    ShopOrderStateCache.instance.ensureListening();
    final dish = widget.dish;
    final hasDiscount =
        dish.originalPrice != null && dish.originalPrice! > dish.price;
    final discountBadge = menuItemDiscountBadgeLabel(
      originalPrice: dish.originalPrice,
      sellingPrice: dish.price,
      discountPercentage: dish.discountPercentage,
    );
    final resolvedImage = _resolveDishImageUrl(dish.imageUrl);
    final isAsset = resolvedImage.startsWith('assets/');
    final isNetwork = !isAsset && resolvedImage.isNotEmpty;

    return ListenableBuilder(
      listenable: ShopOrderStateCache.instance,
      builder: (context, _) {
        final availability = ShopOrderStateCache.instance
            .availabilityForShopIdOrDefault(
          dish.shopId,
          deliveryEnabled: true,
          operatingHours: const [],
          status: 'Open',
        );
        final showClosedBadge = availability.isBlocked;
        final shouldDimImage = showClosedBadge && availability.shouldDimImage;
        final hintLine = showClosedBadge
            ? ''
            : availability.menuCardHintLine(context);

        return AnimatedScale(
          scale: _pressed ? 0.98 : 1.0,
          duration: const Duration(milliseconds: 100),
          curve: Curves.easeOut,
          child: GestureDetector(
            onTapDown: (_) => setState(() => _pressed = true),
            onTapUp: (_) => setState(() => _pressed = false),
            onTapCancel: () => setState(() => _pressed = false),
            onTap: () => _openFlashDish(context, dish),
            child: Container(
              height: widget.height,
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(16),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.14),
                    blurRadius: 12,
                    offset: const Offset(0, 4),
                  ),
                ],
              ),
              clipBehavior: Clip.antiAlias,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // Left: Large full-bleed food photo
                  SizedBox(
                    width: 132,
                    child: Container(
                      decoration: const BoxDecoration(
                        color: Color(0xFFF8FAFC),
                        border: Border(
                          right: BorderSide(
                            color: Color(0xFFF1F5F9),
                            width: 1,
                          ),
                        ),
                      ),
                      child: Stack(
                        children: [
                          Positioned.fill(
                            child: UnavailableImageDim(
                              active: shouldDimImage,
                              borderRadius: BorderRadius.zero,
                              child: _FlashDishImage(
                                resolvedImage: resolvedImage,
                                isNetwork: isNetwork,
                                dishName: dish.name,
                              ),
                            ),
                          ),
                          Positioned(
                            top: 0,
                            left: 0,
                            child: _FlashCornerRibbon(
                              label: discountBadge ??
                                  context.tr('home.flash_special_badge'),
                            ),
                          ),
                          if (showClosedBadge)
                            Positioned(
                              left: 6,
                              bottom: 6,
                              child: OrderStatusImageBadge(
                                reason: availability.reason,
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),

                  // Right: Rich details, scarcity bar, bold price & CTA
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(12, 10, 10, 10),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          // Title + Favorite Heart
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(
                                child: Text(
                                  dish.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: AppFonts.poppins(
                                    fontWeight: FontWeight.w700,
                                    fontSize: 14,
                                    color: const Color(0xFF161823),
                                    height: 1.25,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 6),
                              _CompactFavoriteButton(
                                menuId: dish.id,
                                initialFavorite: dish.isFavorite,
                                subtleSurface: true,
                              ),
                            ],
                          ),
                          const SizedBox(height: 2),

                          // Shop name (left) & Distance (clean right-aligned, no floating dot)
                          Row(
                            children: [
                              const Icon(
                                PhosphorIcons.storefront,
                                size: 11.5,
                                color: Color(0xFF6B7280),
                              ),
                              const SizedBox(width: 4),
                              Expanded(
                                child: Text(
                                  dish.shopName,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: AppFonts.poppins(
                                    fontSize: 11,
                                    color: const Color(0xFF6B7280),
                                    fontWeight: FontWeight.w500,
                                    height: 1.2,
                                  ),
                                ),
                              ),
                              if (dish.distanceKm != null) ...[
                                const SizedBox(width: 6),
                                Text(
                                  _formatDishDistance(dish.distanceKm!),
                                  style: AppFonts.poppins(
                                    fontSize: 10.5,
                                    color: const Color(0xFF9CA3AF),
                                    fontWeight: FontWeight.w500,
                                    height: 1.2,
                                  ),
                                ),
                              ],
                            ],
                          ),

                          if (hintLine.isNotEmpty) ...[
                            const SizedBox(height: 2),
                            OrderBlockedMenuHint(
                              text: hintLine,
                              reason: availability.reason,
                            ),
                          ],

                          const Spacer(),

                          // Bottom Price + CTA Button
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.end,
                            children: [
                              Expanded(
                                child: FittedBox(
                                  fit: BoxFit.scaleDown,
                                  alignment: Alignment.centerLeft,
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      if (hasDiscount)
                                        Text(
                                          dish.originalPrice!.toFormattedPrice(
                                            currency: dish.currency,
                                          ),
                                          style: AppFonts.poppins(
                                            color: const Color(0xFF9CA3AF),
                                            fontWeight: FontWeight.w400,
                                            fontSize: 10.5,
                                            decoration:
                                                TextDecoration.lineThrough,
                                            height: 1.1,
                                          ),
                                        )
                                      else
                                        const Padding(
                                          padding: EdgeInsets.only(bottom: 2),
                                          child: _SpecialPriceTag(),
                                        ),
                                      GradientText(
                                        dish.price.toFormattedPrice(
                                          currency: dish.currency,
                                        ),
                                        gradient: AppColors.primaryGradient,
                                        style: AppFonts.poppins(
                                          fontWeight: FontWeight.w800,
                                          fontSize: 17.5,
                                          height: 1.1,
                                          letterSpacing: -0.3,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 11,
                                  vertical: 6.5,
                                ),
                                decoration: BoxDecoration(
                                  gradient: showClosedBadge
                                      ? null
                                      : AppColors.primaryGradient,
                                  color: showClosedBadge
                                      ? const Color(0xFFF1F5F9)
                                      : null,
                                  borderRadius: BorderRadius.circular(10),
                                  boxShadow: showClosedBadge
                                      ? null
                                      : [
                                          BoxShadow(
                                            color: AppColors.primary
                                                .withValues(alpha: 0.30),
                                            blurRadius: 6,
                                            offset: const Offset(0, 2),
                                          ),
                                        ],
                                ),
                                child: Text(
                                  showClosedBadge
                                      ? context.tr('home.view_menu')
                                      : context.tr('home.flash_grab_deal'),
                                  style: AppFonts.poppins(
                                    color: showClosedBadge
                                        ? const Color(0xFF475569)
                                        : Colors.white,
                                    fontSize: 11,
                                    fontWeight: FontWeight.w700,
                                    height: 1.1,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Responsive 3+ item Flash rail that dynamically sizes cards so EVERY phone
/// width shows 2 full cards + a clear ~32px peek of the 3rd card, paired with
/// a subtle right-edge next arrow and a sleek sliding scroll indicator.
class _FlashHorizontalRail extends StatefulWidget {
  final List<_FlashDish> dishes;
  final double rowHeight;

  const _FlashHorizontalRail({
    required this.dishes,
    required this.rowHeight,
  });

  @override
  State<_FlashHorizontalRail> createState() => _FlashHorizontalRailState();
}

class _FlashHorizontalRailState extends State<_FlashHorizontalRail> {
  final ScrollController _scrollController = ScrollController();
  final ValueNotifier<double> _scrollProgress = ValueNotifier<double>(0.0);

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _onScroll();
    });
  }

  @override
  void didUpdateWidget(covariant _FlashHorizontalRail oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.dishes.length != widget.dishes.length) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _onScroll();
      });
    }
  }

  @override
  void dispose() {
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    _scrollProgress.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_scrollController.hasClients) return;
    final maxExtent = _scrollController.position.maxScrollExtent;
    if (maxExtent <= 0) {
      _scrollProgress.value = 0.0;
      return;
    }
    final offset = _scrollController.offset.clamp(0.0, maxExtent);
    _scrollProgress.value = (offset / maxExtent).clamp(0.0, 1.0);
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        const double horizontalPad = 12;
        const double gap = 10;
        const double thirdCardPeek = 34;
        // Dynamically size each card so 2 full cards + ~34px peek of card #3
        // always fit cleanly across any phone screen width.
        final double cardWidth =
            ((constraints.maxWidth - horizontalPad - (gap * 2) - thirdCardPeek) /
                    2)
                .clamp(138.0, 174.0);

        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              height: widget.rowHeight,
              child: ListView.separated(
                controller: _scrollController,
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.fromLTRB(
                  horizontalPad,
                  0,
                  horizontalPad,
                  2,
                ),
                itemCount: widget.dishes.length,
                separatorBuilder: (_, _) => const SizedBox(width: gap),
                itemBuilder: (context, index) {
                  return _FlashSaleProductCard(
                    dish: widget.dishes[index],
                    width: cardWidth,
                  );
                },
              ),
            ),
            const SizedBox(height: 10),
            // Sleek sliding horizontal scroll progress bar (Grab / TikTok Shop cue)
            ValueListenableBuilder<double>(
              valueListenable: _scrollProgress,
              builder: (context, progress, _) {
                const double trackWidth = 44;
                const double thumbWidth = 18;
                final double maxTravel = trackWidth - thumbWidth;
                return Container(
                  width: trackWidth,
                  height: 3.5,
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.18),
                    borderRadius: BorderRadius.circular(99),
                  ),
                  child: Stack(
                    children: [
                      Positioned(
                        left: progress * maxTravel,
                        top: 0,
                        bottom: 0,
                        child: Container(
                          width: thumbWidth,
                          decoration: BoxDecoration(
                            gradient: const LinearGradient(
                              colors: [Color(0xFFFFD666), Color(0xFFF96232)],
                            ),
                            borderRadius: BorderRadius.circular(99),
                          ),
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ],
        );
      },
    );
  }
}

/// Crisp pure-white elevated vertical Flash Sale card used in the 2-column
/// balanced layout (`width: null`) and 3+ horizontal carousel (`width: 176`).
class _FlashSaleProductCard extends StatefulWidget {
  final _FlashDish dish;
  final double? width;

  const _FlashSaleProductCard({
    required this.dish,
    this.width = 176,
  });

  @override
  State<_FlashSaleProductCard> createState() => _FlashSaleProductCardState();
}

class _FlashSaleProductCardState extends State<_FlashSaleProductCard> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    ShopOrderStateCache.instance.ensureListening();
    final dish = widget.dish;

    final hasDiscount =
        dish.originalPrice != null && dish.originalPrice! > dish.price;
    final discountBadge = menuItemDiscountBadgeLabel(
      originalPrice: dish.originalPrice,
      sellingPrice: dish.price,
      discountPercentage: dish.discountPercentage,
    );
    final resolvedImage = _resolveDishImageUrl(dish.imageUrl);
    final isAsset = resolvedImage.startsWith('assets/');
    final isNetwork = !isAsset && resolvedImage.isNotEmpty;

    return ListenableBuilder(
      listenable: ShopOrderStateCache.instance,
      builder: (context, _) {
        final availability = ShopOrderStateCache.instance
            .availabilityForShopIdOrDefault(
          dish.shopId,
          deliveryEnabled: true,
          operatingHours: const [],
          status: 'Open',
        );
        final showClosedBadge = availability.isBlocked;
        final shouldDimImage = showClosedBadge && availability.shouldDimImage;
        final hintLine = showClosedBadge
            ? ''
            : availability.menuCardHintLine(context);

        return AnimatedScale(
          scale: _pressed ? 0.97 : 1.0,
          duration: const Duration(milliseconds: 100),
          curve: Curves.easeOut,
          child: GestureDetector(
            onTapDown: (_) => setState(() => _pressed = true),
            onTapUp: (_) => setState(() => _pressed = false),
            onTapCancel: () => setState(() => _pressed = false),
            onTap: () => _openFlashDish(context, dish),
            child: Container(
              width: widget.width,
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(14),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.14),
                    blurRadius: 10,
                    offset: const Offset(0, 4),
                  ),
                ],
              ),
              clipBehavior: Clip.antiAlias,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Full-bleed food photo with subtle backdrop & bottom hairline
                  Expanded(
                    child: Container(
                      decoration: const BoxDecoration(
                        color: Color(0xFFF8FAFC),
                        border: Border(
                          bottom: BorderSide(
                            color: Color(0xFFF1F5F9),
                            width: 1,
                          ),
                        ),
                      ),
                      child: Stack(
                        children: [
                          Positioned.fill(
                            child: UnavailableImageDim(
                              active: shouldDimImage,
                              borderRadius: BorderRadius.zero,
                              child: _FlashDishImage(
                                resolvedImage: resolvedImage,
                                isNetwork: isNetwork,
                                dishName: dish.name,
                              ),
                            ),
                          ),
                          Positioned(
                            top: 0,
                            left: 0,
                            child: _FlashCornerRibbon(
                              label: discountBadge ??
                                  context.tr('home.flash_special_badge'),
                            ),
                          ),
                          Positioned(
                            top: 6,
                            right: 6,
                            child: _CompactFavoriteButton(
                              menuId: dish.id,
                              initialFavorite: dish.isFavorite,
                            ),
                          ),
                          if (showClosedBadge)
                            Positioned(
                              left: 6,
                              bottom: 6,
                              child: OrderStatusImageBadge(
                                reason: availability.reason,
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),

                  // Crisp price-first product body
                  Padding(
                    padding: const EdgeInsets.fromLTRB(10, 7, 10, 8),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        // 1. Bold Flash Price + Original Price / distinct Special tag
                        FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: Alignment.centerLeft,
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.baseline,
                            textBaseline: TextBaseline.alphabetic,
                            children: [
                              GradientText(
                                dish.price.toFormattedPrice(
                                  currency: dish.currency,
                                ),
                                gradient: AppColors.primaryGradient,
                                style: AppFonts.poppins(
                                  fontWeight: FontWeight.w800,
                                  fontSize: 15.5,
                                  height: 1.1,
                                  letterSpacing: -0.2,
                                ),
                              ),
                              if (hasDiscount) ...[
                                const SizedBox(width: 5),
                                Text(
                                  dish.originalPrice!.toFormattedPrice(
                                    currency: dish.currency,
                                  ),
                                  style: AppFonts.poppins(
                                    color: const Color(0xFF9CA3AF),
                                    fontWeight: FontWeight.w400,
                                    fontSize: 11,
                                    decoration: TextDecoration.lineThrough,
                                    height: 1.1,
                                  ),
                                ),
                              ] else ...[
                                const SizedBox(width: 6),
                                const _SpecialPriceTag(),
                              ],
                            ],
                          ),
                        ),
                        const SizedBox(height: 3),

                        // 2. Dish title
                        Text(
                          dish.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppFonts.poppins(
                            fontWeight: FontWeight.w700,
                            fontSize: 13,
                            color: const Color(0xFF161823),
                            height: 1.2,
                          ),
                        ),

                        if (hintLine.isNotEmpty) ...[
                          const SizedBox(height: 2),
                          OrderBlockedMenuHint(
                            text: hintLine,
                            reason: availability.reason,
                          ),
                        ],

                        const SizedBox(height: 5),

                        // 3. Clean shop name (left) & distance (right-aligned, no floating dot)
                        Row(
                          children: [
                            const Icon(
                              PhosphorIcons.storefront,
                              size: 11,
                              color: Color(0xFF6B7280),
                            ),
                            const SizedBox(width: 3),
                            Expanded(
                              child: Text(
                                dish.shopName,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: AppFonts.poppins(
                                  fontSize: 10.5,
                                  color: const Color(0xFF6B7280),
                                  fontWeight: FontWeight.w500,
                                  height: 1.15,
                                ),
                              ),
                            ),
                            if (dish.distanceKm != null) ...[
                              const SizedBox(width: 6),
                              Text(
                                _formatDishDistance(dish.distanceKm!),
                                style: AppFonts.poppins(
                                  fontSize: 10,
                                  color: const Color(0xFF9CA3AF),
                                  fontWeight: FontWeight.w500,
                                  height: 1.15,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _FlashDishImage extends StatelessWidget {
  final String resolvedImage;
  final bool isNetwork;
  final String dishName;

  const _FlashDishImage({
    required this.resolvedImage,
    required this.isNetwork,
    required this.dishName,
  });

  @override
  Widget build(BuildContext context) {
    if (resolvedImage.isEmpty) {
      return MenuImagePlaceholder(title: dishName);
    }
    if (isNetwork) {
      return CachedNetworkImage(
        imageUrl: resolvedImage,
        width: double.infinity,
        fit: BoxFit.cover,
        memCacheWidth: 400,
        placeholder: (context, url) => const ImageSkeletonLoader(),
        errorWidget: (context, url, error) =>
            MenuImagePlaceholder(title: dishName),
        fadeInDuration: Duration.zero,
        fadeOutDuration: Duration.zero,
      );
    }
    return Image.asset(
      resolvedImage,
      width: double.infinity,
      fit: BoxFit.cover,
      errorBuilder: (_, _, _) => MenuImagePlaceholder(title: dishName),
    );
  }
}

class _FlashCornerRibbon extends StatelessWidget {
  final String label;

  const _FlashCornerRibbon({required this.label});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3.5),
      decoration: const BoxDecoration(
        gradient: AppColors.primaryGradient,
        borderRadius: BorderRadius.only(
          bottomRight: Radius.circular(10),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(
            Icons.bolt_rounded,
            color: Color(0xFFFFE14D),
            size: 11.5,
          ),
          const SizedBox(width: 1),
          Text(
            label,
            style: AppFonts.poppins(
              color: Colors.white,
              fontSize: 10,
              fontWeight: FontWeight.w800,
              letterSpacing: 0.2,
              height: 1.1,
            ),
          ),
        ],
      ),
    );
  }
}

class _SpecialPriceTag extends StatelessWidget {
  const _SpecialPriceTag();

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: [
            AppColors.primary.withValues(alpha: 0.12),
            AppColors.secondary.withValues(alpha: 0.14),
          ],
          begin: Alignment.centerLeft,
          end: Alignment.centerRight,
        ),
        borderRadius: BorderRadius.circular(4),
        border: Border.all(
          color: AppColors.secondary.withValues(alpha: 0.35),
          width: 0.7,
        ),
      ),
      child: GradientText(
        context.tr('home.flash_price_tag'),
        gradient: AppColors.primaryGradient,
        style: AppFonts.poppins(
          fontSize: 8.5,
          fontWeight: FontWeight.w700,
          height: 1.15,
        ),
      ),
    );
  }
}

class _CompactFavoriteButton extends StatelessWidget {
  final int menuId;
  final bool initialFavorite;
  final bool subtleSurface;

  const _CompactFavoriteButton({
    required this.menuId,
    required this.initialFavorite,
    this.subtleSurface = false,
  });

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: WishlistRepository.instance,
      builder: (context, _) {
        final saved = WishlistFavoriteAction.isSaved(
          WishlistKind.menuItem,
          menuId,
          initialFavorite,
        );
        return GestureDetector(
          onTap: () => WishlistFavoriteAction.toggle(
            context,
            WishlistKind.menuItem,
            menuId,
            currentlySaved: saved,
          ),
          child: Container(
            width: 26,
            height: 26,
            decoration: BoxDecoration(
              color: subtleSurface
                  ? const Color(0xFFF8FAFC)
                  : Colors.white.withValues(alpha: 0.92),
              shape: BoxShape.circle,
              border: subtleSurface
                  ? Border.all(color: const Color(0xFFE2E8F0), width: 0.8)
                  : null,
              boxShadow: subtleSurface
                  ? null
                  : [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.10),
                        blurRadius: 4,
                        offset: const Offset(0, 1),
                      ),
                    ],
            ),
            child: Center(
              child: saved
                  ? ShaderMask(
                      blendMode: BlendMode.srcIn,
                      shaderCallback: (bounds) =>
                          AppColors.primaryGradient.createShader(bounds),
                      child: const Icon(
                        PhosphorIcons.heartFill,
                        color: Colors.white,
                        size: 14.5,
                      ),
                    )
                  : const Icon(
                      PhosphorIcons.heart,
                      color: Color(0xFF6B7280),
                      size: 14.5,
                    ),
            ),
          ),
        );
      },
    );
  }
}

void _openFlashDish(BuildContext context, _FlashDish dish) {
  Navigator.push(
    context,
    MaterialPageRoute(
      builder: (_) => RestaurantDetailPage(
        id: dish.shopId.toString(),
        name: dish.shopName,
        targetMenuItemId: dish.id.toString(),
        isFavorite: false,
      ),
    ),
  );
}

String _resolveDishImageUrl(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty || trimmed.startsWith('assets/')) return trimmed;
  if (trimmed.startsWith('http://') || trimmed.startsWith('https://')) {
    return trimmed;
  }
  return '${ApiClient.baseUrl}/${trimmed.startsWith('/') ? trimmed.substring(1) : trimmed}';
}

String _formatDishDistance(double km) {
  return km < 1.0 ? '${(km * 1000).toInt()}m' : '${km.toStringAsFixed(1)}km';
}

class _EndSpan {
  final DateTime earliest;
  final DateTime latest;

  const _EndSpan(this.earliest, this.latest);
}

/// Earliest and latest end among the dishes actually on screen.
_EndSpan? _endSpan(List<_FlashDish> dishes) {
  DateTime? earliest;
  DateTime? latest;
  for (final dish in dishes) {
    final end = dish.endsAt;
    if (end == null) continue;
    if (earliest == null || end.isBefore(earliest)) earliest = end;
    if (latest == null || end.isAfter(latest)) latest = end;
  }
  if (earliest == null || latest == null) return null;
  return _EndSpan(earliest, latest);
}

DateTime? _sooner(DateTime? a, DateTime? b) {
  if (a == null) return b;
  if (b == null) return a;
  return a.isBefore(b) ? a : b;
}

const _countdownWindow = Duration(hours: 1);

int? _asInt(dynamic value) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  return int.tryParse(value?.toString() ?? '');
}

double? _asDouble(dynamic value) {
  if (value is num) return value.toDouble();
  return double.tryParse(value?.toString() ?? '');
}

DateTime? _asDate(dynamic value) {
  if (value is DateTime) return value.toLocal();
  final parsed = DateTime.tryParse(value?.toString() ?? '');
  return parsed?.toLocal();
}
