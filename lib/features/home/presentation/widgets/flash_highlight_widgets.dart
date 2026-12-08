import 'dart:async';

import 'package:flutter/material.dart';
import 'package:mytogetherapp/core/localization/app_translations.dart';
import 'package:mytogetherapp/core/theme/app_colors.dart';
import 'package:mytogetherapp/core/theme/app_fonts.dart';

/// Flush top-left primary-gradient Flash ribbon badge (`⚡ FLASH` or `⚡ -XX%`).
class FlashCornerRibbon extends StatelessWidget {
  final String label;

  const FlashCornerRibbon({super.key, required this.label});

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

/// Isolated 1-second ticking real-time countdown pill (`1d 02:14:35` or `02:14:35`).
///
/// Only this small widget rebuilds each second — parent pages (`RestaurantDetailPage`
/// and `MenuDetailPage`) stay completely untouched for 60fps scrolling.
class FlashLiveCountdownBadge extends StatefulWidget {
  final DateTime endsAt;
  final VoidCallback? onExpired;
  final bool showLabel;

  const FlashLiveCountdownBadge({
    super.key,
    required this.endsAt,
    this.onExpired,
    this.showLabel = true,
  });

  @override
  State<FlashLiveCountdownBadge> createState() =>
      _FlashLiveCountdownBadgeState();
}

class _FlashLiveCountdownBadgeState extends State<FlashLiveCountdownBadge> {
  static const _finalHourWindow = Duration(hours: 1);

  Timer? _timer;
  bool _notifiedExpired = false;

  @override
  void initState() {
    super.initState();
    _arm();
  }

  @override
  void didUpdateWidget(covariant FlashLiveCountdownBadge oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.endsAt != widget.endsAt) {
      _notifiedExpired = false;
      _arm();
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _arm() {
    _timer?.cancel();
    if (widget.endsAt.difference(DateTime.now()) <= Duration.zero) {
      _fireExpired();
      return;
    }
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      if (widget.endsAt.difference(DateTime.now()) <= Duration.zero) {
        _timer?.cancel();
        _fireExpired();
        return;
      }
      setState(() {});
    });
  }

  void _fireExpired() {
    if (_notifiedExpired) return;
    _notifiedExpired = true;
    final cb = widget.onExpired;
    if (cb == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) cb();
    });
  }

  @override
  Widget build(BuildContext context) {
    final remaining = widget.endsAt.difference(DateTime.now());
    final clamped = remaining.isNegative ? Duration.zero : remaining;
    final days = clamped.inDays;
    final hours = (clamped.inHours % 24).toString().padLeft(2, '0');
    final minutes = (clamped.inMinutes % 60).toString().padLeft(2, '0');
    final seconds = (clamped.inSeconds % 60).toString().padLeft(2, '0');
    final isFinalHour = clamped <= _finalHourWindow;

    return Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        if (widget.showLabel) ...[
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
        ],
        if (days > 0) ...[
          _CountdownDigitTile(text: '${days}d', urgent: isFinalHour),
          const SizedBox(width: 3.5),
        ],
        _CountdownDigitTile(text: hours, urgent: isFinalHour),
        const _CountdownColon(),
        _CountdownDigitTile(text: minutes, urgent: isFinalHour),
        const _CountdownColon(),
        _CountdownDigitTile(text: seconds, urgent: isFinalHour),
      ],
    );
  }
}

class _CountdownDigitTile extends StatelessWidget {
  final String text;
  final bool urgent;

  const _CountdownDigitTile({required this.text, required this.urgent});

  @override
  Widget build(BuildContext context) {
    return Container(
      constraints: const BoxConstraints(minWidth: 21, minHeight: 20),
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
      decoration: BoxDecoration(
        color: urgent ? const Color(0xFFFFD666) : null,
        gradient: urgent ? null : AppColors.primaryGradient,
        borderRadius: BorderRadius.circular(5),
        boxShadow: [
          BoxShadow(
            color: (urgent ? const Color(0xFFFFD666) : AppColors.primary)
                .withValues(alpha: 0.30),
            blurRadius: 5,
            offset: const Offset(0, 1.5),
          ),
        ],
      ),
      child: Center(
        child: Text(
          text,
          style: AppFonts.poppins(
            color: urgent ? const Color(0xFF14111D) : Colors.white,
            fontSize: 10.5,
            fontWeight: FontWeight.w800,
            height: 1.15,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ),
    );
  }
}

class _CountdownColon extends StatelessWidget {
  const _CountdownColon();

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2),
      child: Text(
        ':',
        style: AppFonts.poppins(
          color: const Color(0xFFFFD666),
          fontSize: 11,
          fontWeight: FontWeight.w800,
          height: 1.0,
        ),
      ),
    );
  }
}

/// Compact Obsidian-Velvet Flash Strip placed at the top of the Menu section on
/// `RestaurantDetailPage` whenever the shop has >= 1 live flash dish.
/// Uses ONE single shared countdown timer for the entire menu page.
class FlashShopCompactStrip extends StatelessWidget {
  final int flashCount;
  final DateTime? earliestEndsAt;
  final VoidCallback? onExpired;

  const FlashShopCompactStrip({
    super.key,
    required this.flashCount,
    this.earliestEndsAt,
    this.onExpired,
  });

  @override
  Widget build(BuildContext context) {
    final headline = flashCount <= 1
        ? context.tr('home.flash_shop_deal_single')
        : context.trArgs('home.flash_shop_deals', {'count': '$flashCount'});

    return Container(
      margin: const EdgeInsets.fromLTRB(16, 12, 16, 2),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(16),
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
          color: const Color(0xFFFFD666).withValues(alpha: 0.28),
          width: 1,
        ),
        boxShadow: [
          BoxShadow(
            color: const Color(0xFF14111D).withValues(alpha: 0.16),
            blurRadius: 12,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              const _FlashLiveEyebrowPill(),
              const SizedBox(width: 8),
              if (earliestEndsAt != null)
                Expanded(
                  child: Align(
                    alignment: Alignment.centerRight,
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerRight,
                      child: FlashLiveCountdownBadge(
                        endsAt: earliestEndsAt!,
                        onExpired: onExpired,
                      ),
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            headline,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: AppFonts.poppins(
              color: Colors.white,
              fontSize: 13.5,
              fontWeight: FontWeight.w700,
              height: 1.3,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            context.tr('home.flash_subtitle'),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: AppFonts.poppins(
              color: const Color(0xFFE7DCEB),
              fontSize: 11,
              fontWeight: FontWeight.w500,
              height: 1.25,
            ),
          ),
        ],
      ),
    );
  }
}

/// Compact Obsidian-Velvet Flash Banner displayed right above the dish title
/// on `MenuDetailPage` when the menu item is a live flash item.
class FlashMenuDetailBanner extends StatelessWidget {
  final DateTime? endsAt;
  final VoidCallback? onExpired;

  const FlashMenuDetailBanner({
    super.key,
    this.endsAt,
    this.onExpired,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(16),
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
          color: const Color(0xFFFFD666).withValues(alpha: 0.30),
          width: 1,
        ),
        boxShadow: [
          BoxShadow(
            color: AppColors.primary.withValues(alpha: 0.14),
            blurRadius: 12,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              const _FlashLiveEyebrowPill(),
              const SizedBox(width: 8),
              if (endsAt != null)
                Expanded(
                  child: Align(
                    alignment: Alignment.centerRight,
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerRight,
                      child: FlashLiveCountdownBadge(
                        endsAt: endsAt!,
                        onExpired: onExpired,
                      ),
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            context.tr('home.flash_now'),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: AppFonts.poppins(
              color: Colors.white,
              fontSize: 14,
              fontWeight: FontWeight.w800,
              height: 1.3,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            context.tr('home.flash_subtitle'),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: AppFonts.poppins(
              color: const Color(0xFFE7DCEB),
              fontSize: 11,
              fontWeight: FontWeight.w500,
              height: 1.3,
            ),
          ),
        ],
      ),
    );
  }
}

class _FlashLiveEyebrowPill extends StatelessWidget {
  const _FlashLiveEyebrowPill();

  @override
  Widget build(BuildContext context) {
    return Container(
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
    );
  }
}
