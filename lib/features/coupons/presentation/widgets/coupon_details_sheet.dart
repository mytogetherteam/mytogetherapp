import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:mytogetherapp/core/theme/app_fonts.dart';

import '../../../../core/auth/auth_service.dart';
import '../../../../core/auth/guest_auth_guard.dart';
import '../../../../core/localization/app_translations.dart';
import '../../../../core/presentation/widgets/app_dialog.dart';
import '../../../../core/presentation/widgets/menu_image_placeholder.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../cart/data/cart_manager.dart';
import '../../../cart/data/coupon_service.dart';
import '../../../cart/data/models/cart_dto.dart';
import '../../../cart/presentation/screens/cart_page.dart';
import '../../../coupons/presentation/screens/saved_coupons_page.dart';
import '../../../home/presentation/screens/restaurant_detail_page.dart';
import '../../../home/presentation/widgets/menu_item_discount_badge.dart';
import 'coupon_display.dart';
import 'redeem_qr_sheet.dart';

/// Bottom sheet that shows full details for a browseable coupon, plus two
/// actions: "Order Online" (go to the shop's detail page to order online) and
/// "Use at Shop" (show the in-shop redeem QR).
class CouponDetailsSheet extends StatelessWidget {
  final CouponModel coupon;

  const CouponDetailsSheet({super.key, required this.coupon});

  static Future<void> show(BuildContext context, CouponModel coupon) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => CouponDetailsSheet(coupon: coupon),
    );
  }

  @override
  Widget build(BuildContext context) {
    return CouponSheetShell(child: CouponDetailsView(coupon: coupon));
  }
}

/// Shared rounded bottom-sheet chrome so the standalone [CouponDetailsSheet] and
/// the embedded shop promotions sheet render identical containers.
class CouponSheetShell extends StatelessWidget {
  final Widget child;

  const CouponSheetShell({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    return Container(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.of(context).size.height * 0.88,
      ),
      decoration: const BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
          child: child,
        ),
      ),
    );
  }
}

/// The inner content of a coupon details view: visual hero reward card,
/// appetizing item unlock cards, scannable perk tiles, live urgency countdown,
/// and high-conversion Order Online / Scan QR actions.
class CouponDetailsView extends StatefulWidget {
  final CouponModel coupon;
  final VoidCallback? onBack;
  final int? currentShopId;

  const CouponDetailsView({
    super.key,
    required this.coupon,
    this.onBack,
    this.currentShopId,
  });

  @override
  State<CouponDetailsView> createState() => _CouponDetailsViewState();
}

class _CouponDetailsViewState extends State<CouponDetailsView>
    with SingleTickerProviderStateMixin {
  CouponModel get coupon => widget.coupon;

  Future<CouponShopMedia?>? _shopMediaFuture;
  CouponShopMedia? _resolvedShopMedia;
  late final AnimationController _ambientController;
  Timer? _countdownTimer;
  Duration? _remaining;
  final Map<int, int> _selectedQuantities = {};
  bool _addingToCart = false;

  /// Only discount coupons (not free/BOGO gift coupons) with eligible menus
  /// support direct menu selection and Add-to-Cart from this modal.
  bool get _isSelectableDiscountCoupon =>
      !coupon.isFreeItem &&
      coupon.buyItems.isNotEmpty &&
      coupon.resolvedShopId != null;

  int get _selectedTotalCount =>
      _selectedQuantities.values.fold<int>(0, (sum, q) => sum + q);

  @override
  void initState() {
    super.initState();
    _ambientController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 3400),
    )..repeat();
    _bindShopMedia();
    _initSelection();
    _initCountdown();
  }

  void _initSelection() {
    _selectedQuantities.clear();
    if (_isSelectableDiscountCoupon) {
      for (final item in coupon.buyItems) {
        if (item.menuItemId > 0) {
          _selectedQuantities[item.menuItemId] =
              item.quantity > 0 ? item.quantity : 1;
        }
      }
    }
  }

  void _toggleMenuItem(CouponItem item) {
    if (!_isSelectableDiscountCoupon || item.menuItemId <= 0) return;
    setState(() {
      final current = _selectedQuantities[item.menuItemId] ?? 0;
      if (current > 0) {
        _selectedQuantities.remove(item.menuItemId);
      } else {
        _selectedQuantities[item.menuItemId] =
            item.quantity > 0 ? item.quantity : 1;
      }
    });
  }

  void _changeMenuQty(CouponItem item, int delta) {
    if (!_isSelectableDiscountCoupon || item.menuItemId <= 0) return;
    setState(() {
      final next = (_selectedQuantities[item.menuItemId] ?? 0) + delta;
      if (next <= 0) {
        _selectedQuantities.remove(item.menuItemId);
      } else {
        _selectedQuantities[item.menuItemId] = next.clamp(1, 99);
      }
    });
  }

  void _bindShopMedia() {
    final shopId = coupon.resolvedShopId;
    _resolvedShopMedia = null;
    if (shopId == null) {
      _shopMediaFuture = null;
      return;
    }
    final future = CouponService.instance.fetchShopMedia(shopId);
    _shopMediaFuture = future;
    future.then((media) {
      if (mounted) _resolvedShopMedia = media;
    });
  }

  void _initCountdown() {
    _countdownTimer?.cancel();
    final until = coupon.validUntil?.toLocal();
    if (until == null) {
      _remaining = null;
      return;
    }
    final diff = until.difference(DateTime.now());
    if (diff.isNegative) {
      _remaining = Duration.zero;
      return;
    }
    _remaining = diff;
    // Live-tick every second when expiring within 24 hours for genuine urgency.
    if (diff.inHours < 24) {
      _countdownTimer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (!mounted) return;
        final next = until.difference(DateTime.now());
        if (next.isNegative) {
          _countdownTimer?.cancel();
          setState(() => _remaining = Duration.zero);
        } else {
          setState(() => _remaining = next);
        }
      });
    }
  }

  @override
  void didUpdateWidget(covariant CouponDetailsView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.coupon.id != widget.coupon.id) {
      _bindShopMedia();
      _initSelection();
      _initCountdown();
    }
  }

  @override
  void dispose() {
    _countdownTimer?.cancel();
    _ambientController.dispose();
    super.dispose();
  }

  String _shopName(BuildContext context) {
    final shop = coupon.shop;
    if (shop == null) return '';
    return context.localized(
      en: shop.nameEn,
      mm: shop.nameMm,
      th: shop.nameTh,
    );
  }

  String _formatCountdown(BuildContext context, Duration d) {
    final h = d.inHours.toString().padLeft(2, '0');
    final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    if (d.inHours > 0) {
      return context.trArgs('coupon.time_hms', {
        'h': h,
        'm': m,
        's': s,
      });
    }
    return context.trArgs('coupon.time_ms', {'m': m, 's': s});
  }

  Future<void> _onAddToCart(BuildContext context) async {
    if (_addingToCart) return;
    final shopId = coupon.resolvedShopId;
    if (shopId == null) return;

    final chosen = <(CouponItem, int)>[];
    for (final item in coupon.buyItems) {
      final qty = _selectedQuantities[item.menuItemId] ?? 0;
      if (item.menuItemId > 0 && qty > 0) {
        chosen.add((item, qty));
      }
    }
    if (chosen.isEmpty) {
      AppDialog.showToast(
        context,
        context.tr('coupon.sheet_select_menu_hint'),
        isError: true,
      );
      return;
    }

    setState(() => _addingToCart = true);
    final shop = coupon.shop;
    final displayShop = _shopName(context);
    var totalAdded = 0;

    try {
      for (final (item, qty) in chosen) {
        final dto = await CartManager.instance.addMenuItem(
          request: AddToCartRequest(
            menuItemId: item.menuItemId,
            quantity: qty,
            shopId: shopId,
          ),
          unitPrice: item.price ?? 0,
          itemNameEn: item.name,
          shopNameEn: (shop?.nameEn.isNotEmpty ?? false)
              ? shop!.nameEn
              : displayShop,
          shopNameMm: shop?.nameMm,
          shopNameTh: shop?.nameTh,
          imageUrl: CouponService.resolveImageUrl(item.imageUrl),
          isVerified: _resolvedShopMedia?.isVerified ?? false,
        );
        if (dto != null) {
          CartManager.instance.updateCartFromDto(dto);
        }
        totalAdded += qty;
      }

      if (AuthService().isLoggedIn) {
        unawaited(
          CartManager.instance
              .invalidateCache()
              .then((_) => CartManager.instance.syncWithApi()),
        );
      }

      if (!context.mounted) return;
      final nav = Navigator.of(context);
      AppDialog.showToast(
        context,
        context.trArgs('coupon.sheet_added_to_cart', {'count': '$totalAdded'}),
      );
      nav.pop();
      nav.push(MaterialPageRoute(builder: (_) => const CartPage()));
    } catch (_) {
      if (!context.mounted) return;
      setState(() => _addingToCart = false);
      AppDialog.showToast(
        context,
        context.tr('food.add_to_basket_failed'),
        isError: true,
      );
    }
  }

  void _onOrder(BuildContext context) {
    final shopId = coupon.resolvedShopId;
    if (shopId == null) return;
    if (widget.currentShopId != null && shopId == widget.currentShopId) {
      Navigator.of(context).pop();
      return;
    }
    Navigator.of(context).pop();
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => RestaurantDetailPage(
          id: shopId.toString(),
          name: _shopName(context),
        ),
      ),
    );
  }

  void _onUseNow(BuildContext context) {
    RedeemQrSheet.show(context, couponName: coupon.name);
  }

  @override
  Widget build(BuildContext context) {
    final shopName = _shopName(context);
    final displayShopName =
        shopName.isNotEmpty ? shopName : context.tr('coupon.all_shops');
    final validFrom = formatCouponDate(coupon.validFrom);
    final validUntil = couponValidityLabel(context, coupon);
    final discountHeadline = couponDiscountLabel(context, coupon);
    final offerSentence = couponOfferLabel(context, coupon);
    final isOneTime = coupon.limitType.toUpperCase() == 'ONE_TIME';

    final remaining = _remaining;
    final isUnder24h =
        remaining != null && remaining > Duration.zero && remaining.inHours < 24;
    final isUnder7d =
        remaining != null && remaining > Duration.zero && remaining.inDays <= 7;

    final String? countdownText = isUnder24h
        ? _formatCountdown(context, remaining)
        : (isUnder7d
            ? context.trArgs('coupon.hero_ends_in_days', {
                'days': '${remaining.inDays}',
              })
            : null);

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Top chrome (back bar or centered drag handle)
        if (widget.onBack != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Row(
              children: [
                InkWell(
                  onTap: widget.onBack,
                  borderRadius: BorderRadius.circular(20),
                  child: const Padding(
                    padding: EdgeInsets.all(4),
                    child: Icon(
                      Icons.arrow_back_rounded,
                      size: 22,
                      color: Color(0xFF18181B),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    context.tr('coupon.details_title'),
                    style: AppFonts.poppins(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                      color: const Color(0xFF18181B),
                    ),
                  ),
                ),
                _CouponWishlistButton(couponId: coupon.id),
              ],
            ),
          )
        else
          Center(
            child: Container(
              width: 44,
              height: 4.5,
              margin: const EdgeInsets.only(bottom: 14),
              decoration: BoxDecoration(
                color: const Color(0xFFE4E4E7),
                borderRadius: BorderRadius.circular(4),
              ),
            ),
          ),

        // Scrollable body
        Flexible(
          child: SingleChildScrollView(
            physics: const BouncingScrollPhysics(),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // 1. HERO VOUCHER REWARD CARD (Real shop banner + logo + discount anchor)
                FutureBuilder<CouponShopMedia?>(
                  future: _shopMediaFuture,
                  builder: (context, snapshot) {
                    final media = snapshot.data;
                    final bannerUrl =
                        media?.bannerUrl ??
                        CouponService.resolveImageUrl(coupon.shop?.coverUrl);
                    final logoUrl =
                        media?.logoUrl ??
                        CouponService.resolveImageUrl(coupon.shop?.logoUrl);

                    return _SheetHeroRewardCard(
                      coupon: coupon,
                      shopName: displayShopName,
                      discountHeadline: discountHeadline,
                      offerSentence: offerSentence,
                      logoUrl: logoUrl,
                      bannerUrl: bannerUrl,
                      isVerified: media?.isVerified ?? false,
                      showInlineBookmark: widget.onBack == null,
                    );
                  },
                ),

                // Description / BOGO note (clean normal text style)
                if ((coupon.description ?? '').trim().isNotEmpty ||
                    coupon.isBogoAllItems) ...[
                  const SizedBox(height: 12),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 2),
                    child: Text(
                      (coupon.description ?? '').trim().isNotEmpty
                          ? coupon.description!.trim()
                          : context.tr('coupon.bogo_on_order'),
                      style: AppFonts.poppins(
                        fontSize: 13,
                        height: 1.5,
                        fontWeight: FontWeight.w400,
                        color: const Color(0xFF3F3F46),
                      ),
                    ),
                  ),
                ],

                // 2. ELIGIBLE DEAL / UNLOCK ITEMS (Food page 2-column menu grid style)
                if (coupon.buyItems.isNotEmpty) ...[
                  const SizedBox(height: 16),
                  _ItemsBlock(
                    coupon: coupon,
                    title: coupon.isFreeItem
                        ? context.tr('coupon.sheet_unlock_gift_items')
                        : context.tr('coupon.sheet_unlock_items'),
                    icon: coupon.isFreeItem
                        ? Icons.card_giftcard_rounded
                        : Icons.local_offer_rounded,
                    items: coupon.buyItems,
                    badgeLabel: coupon.isFreeItem
                        ? null
                        : couponDiscountLabel(context, coupon),
                    selectable: _isSelectableDiscountCoupon,
                    selectedQuantities: _selectedQuantities,
                    onToggleItem: _toggleMenuItem,
                    onChangeQty: _changeMenuQty,
                  ),
                ],

                // FREE GIFT ITEMS
                if (coupon.freeItems.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  _ItemsBlock(
                    coupon: coupon,
                    title: context.tr('coupon.free_items_title'),
                    icon: Icons.card_giftcard_rounded,
                    items: coupon.freeItems,
                    highlight: true,
                    badgeLabel: context.tr('coupon.free'),
                  ),
                ],

                // 3. VALIDITY PERIOD TILE
                if (validFrom != null || validUntil != null) ...[
                  const SizedBox(height: 14),
                  _ValidityPeriodCard(
                    isUrgent: isUnder24h || isUnder7d,
                    validFrom: validFrom,
                    validUntil: validUntil,
                  ),
                ],

                // 4. LOCALIZED HOW-TO-USE STRIP
                const SizedBox(height: 12),
                const _HowToUse(),
                const SizedBox(height: 6),
              ],
            ),
          ),
        ),

        const SizedBox(height: 12),

        // 5. PSYCHOLOGICAL NUDGE + HIGH-CONVERSION ACTION BUTTONS
        _ActionNudgeBanner(
          isUrgent: isUnder24h,
          isOneTime: isOneTime,
          text: isUnder24h && countdownText != null
              ? context.trArgs('coupon.sheet_nudge_urgent', {
                  'offer': discountHeadline,
                  'time': countdownText,
                })
              : isOneTime
                  ? context.tr('coupon.sheet_nudge_one_time')
                  : context.trArgs('coupon.sheet_nudge_default', {
                      'offer': discountHeadline,
                    }),
        ),
        const SizedBox(height: 10),

        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (_isSelectableDiscountCoupon)
              _PrimarySheenActionButton(
                enabled: !_addingToCart && _selectedTotalCount > 0,
                isLoading: _addingToCart,
                onPressed: () => _onAddToCart(context),
                icon: Icons.add_shopping_cart_rounded,
                label: _selectedTotalCount > 0
                    ? '${context.tr('coupon.sheet_add_to_cart')} ($_selectedTotalCount)'
                    : context.tr('coupon.sheet_add_to_cart'),
                animation: _ambientController,
              )
            else
              _PrimarySheenActionButton(
                enabled: coupon.resolvedShopId != null,
                onPressed: () => _onOrder(context),
                icon: Icons.shopping_bag_rounded,
                label: context.tr('coupon.sheet_order_online'),
                animation: _ambientController,
              ),
            const SizedBox(height: 10),
            OutlinedButton.icon(
              onPressed: () => _onUseNow(context),
              style: OutlinedButton.styleFrom(
                foregroundColor: AppColors.primary,
                backgroundColor: AppColors.primary.withValues(alpha: 0.04),
                side: BorderSide(
                  color: AppColors.primary.withValues(alpha: 0.35),
                  width: 1.4,
                ),
                padding: const EdgeInsets.symmetric(vertical: 14),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16),
                ),
              ),
              icon: const Icon(Icons.qr_code_2_rounded, size: 20),
              label: Text(
                context.tr('coupon.sheet_scan_qr'),
                style: AppFonts.poppins(
                  fontWeight: FontWeight.w700,
                  fontSize: 14,
                  height: 1.25,
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

/// Editorial VIP hero reward card at the top of the details sheet.
class _SheetHeroRewardCard extends StatelessWidget {
  final CouponModel coupon;
  final String shopName;
  final String discountHeadline;
  final String offerSentence;
  final String? logoUrl;
  final String? bannerUrl;
  final bool isVerified;
  final bool showInlineBookmark;

  const _SheetHeroRewardCard({
    required this.coupon,
    required this.shopName,
    required this.discountHeadline,
    required this.offerSentence,
    required this.logoUrl,
    required this.bannerUrl,
    required this.isVerified,
    required this.showInlineBookmark,
  });

  @override
  Widget build(BuildContext context) {
    final hasBanner = bannerUrl != null && bannerUrl!.isNotEmpty;

    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(20),
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Color(0xFFFFFFFF),
            Color(0xFFFFF6F9),
            Color(0xFFFFF2EA),
          ],
        ),
        border: Border.all(
          color: AppColors.primary.withValues(alpha: 0.16),
          width: 1.1,
        ),
        boxShadow: [
          BoxShadow(
            color: AppColors.primary.withValues(alpha: 0.08),
            blurRadius: 16,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(19),
        child: Stack(
          children: [
            // Bright full-color real restaurant showcase on the right
            if (hasBanner)
              Positioned(
                top: 0,
                right: 0,
                bottom: 0,
                width: 160,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    CachedNetworkImage(
                      imageUrl: bannerUrl!,
                      memCacheWidth: 720,
                      fit: BoxFit.cover,
                      placeholder: (_, _) => const SizedBox.shrink(),
                      errorWidget: (_, _, _) => const SizedBox.shrink(),
                    ),
                    const DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.centerLeft,
                          end: Alignment.centerRight,
                          stops: [0.0, 0.42, 0.78, 1.0],
                          colors: [
                            Color(0xFFFFF9FB),
                            Color(0xD9FFF6F9),
                            Color(0x33FFFFFF),
                            Color(0x00FFFFFF),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              )
            else
              Positioned(
                right: -24,
                bottom: -24,
                child: Icon(
                  Icons.confirmation_number_rounded,
                  size: 110,
                  color: AppColors.primary.withValues(alpha: 0.07),
                ),
              ),

            Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 14, 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Restaurant Logo + Name + Coupon Title + Bookmark
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      Container(
                        width: 46,
                        height: 46,
                        padding: const EdgeInsets.all(2),
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          gradient: AppColors.primaryGradient,
                          boxShadow: [
                            BoxShadow(
                              color: AppColors.primary.withValues(alpha: 0.22),
                              blurRadius: 8,
                              offset: const Offset(0, 3),
                            ),
                          ],
                        ),
                        child: ClipOval(
                          child: Container(
                            color: Colors.white,
                            child: (logoUrl != null && logoUrl!.isNotEmpty)
                                ? CachedNetworkImage(
                                    imageUrl: logoUrl!,
                                    memCacheWidth: 160,
                                    fit: BoxFit.cover,
                                    placeholder: (_, _) =>
                                        _logoFallback(shopName),
                                    errorWidget: (_, _, _) =>
                                        _logoFallback(shopName),
                                  )
                                : _logoFallback(shopName),
                          ),
                        ),
                      ),
                      const SizedBox(width: 11),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Flexible(
                                  child: Text(
                                    shopName,
                                    style: AppFonts.poppins(
                                      fontSize: 13.5,
                                      fontWeight: FontWeight.w700,
                                      color: const Color(0xFF18181B),
                                      height: 1.25,
                                    ),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                                if (isVerified) ...[
                                  const SizedBox(width: 4),
                                  const Icon(
                                    Icons.verified_rounded,
                                    size: 14.5,
                                    color: Color(0xFF0EA5E9),
                                  ),
                                ],
                              ],
                            ),
                            Text(
                              coupon.name,
                              style: AppFonts.poppins(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: AppColors.primary,
                                height: 1.3,
                              ),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ],
                        ),
                      ),
                      if (showInlineBookmark) ...[
                        const SizedBox(width: 8),
                        _CouponWishlistButton(
                          couponId: coupon.id,
                          elevatedOnPhoto: hasBanner,
                        ),
                      ],
                    ],
                  ),

                  const SizedBox(height: 12),

                  // Big brand-gradient discount anchor
                  FractionallySizedBox(
                    widthFactor: hasBanner ? 0.72 : 1.0,
                    alignment: Alignment.centerLeft,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: Alignment.centerLeft,
                          child: ShaderMask(
                            shaderCallback: (bounds) =>
                                AppColors.primaryGradient.createShader(bounds),
                            child: Text(
                              discountHeadline.toUpperCase(),
                              style: AppFonts.poppins(
                                fontSize: 28,
                                fontWeight: FontWeight.w800,
                                color: Colors.white,
                                letterSpacing: -0.4,
                                height: 1.3,
                              ),
                            ),
                          ),
                        ),
                        Text(
                          offerSentence,
                          style: AppFonts.poppins(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            color: const Color(0xFF3F3F46),
                            height: 1.3,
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
    );
  }

  Widget _logoFallback(String name) {
    final trimmed = name.trim();
    final letter = trimmed.isNotEmpty ? trimmed[0].toUpperCase() : '★';
    return Container(
      color: AppColors.primary.withValues(alpha: 0.1),
      alignment: Alignment.center,
      child: Text(
        letter,
        style: AppFonts.poppins(
          fontSize: 18,
          fontWeight: FontWeight.w700,
          color: AppColors.primary,
        ),
      ),
    );
  }
}

/// Food-page 2-column menu grid for coupon items with optional menu selection
/// and live savings recalculation for discount coupons.
class _ItemsBlock extends StatelessWidget {
  final CouponModel coupon;
  final String title;
  final IconData icon;
  final List<CouponItem> items;
  final bool highlight;
  final String? badgeLabel;
  final bool selectable;
  final Map<int, int> selectedQuantities;
  final ValueChanged<CouponItem>? onToggleItem;
  final void Function(CouponItem item, int delta)? onChangeQty;

  const _ItemsBlock({
    required this.coupon,
    required this.title,
    required this.icon,
    required this.items,
    this.highlight = false,
    this.badgeLabel,
    this.selectable = false,
    this.selectedQuantities = const {},
    this.onToggleItem,
    this.onChangeQty,
  });

  String _formatBaht(double amount) {
    final rounded = amount.roundToDouble();
    if ((amount - rounded).abs() < 0.005) {
      return '฿${rounded.toInt()}';
    }
    return '฿${amount.toStringAsFixed(2)}';
  }

  String _formatNum(double amount) {
    final rounded = amount.roundToDouble();
    if ((amount - rounded).abs() < 0.005) {
      return '${rounded.toInt()}';
    }
    return amount.toStringAsFixed(2);
  }

  double? _discountedUnitPrice(double originalPrice) {
    if (highlight) return 0;
    if (coupon.isFreeItem) return null;
    if (coupon.isPercentage && coupon.discountValue > 0) {
      final discounted = originalPrice * (1 - coupon.discountValue / 100);
      return discounted < 0 ? 0 : discounted;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final bool hasPricedItems = items.any((i) => (i.price ?? 0) > 0);
    double originalTotal = 0;
    if (hasPricedItems) {
      for (final i in items) {
        final qty = selectable
            ? (selectedQuantities[i.menuItemId] ?? 0)
            : i.quantity;
        originalTotal += (i.price ?? 0) * qty;
      }
    }

    double? savingsAmount;
    double? finalTotal;
    if (hasPricedItems && originalTotal > 0) {
      if (highlight) {
        savingsAmount = originalTotal;
        finalTotal = 0;
      } else if (!coupon.isFreeItem &&
          coupon.isPercentage &&
          coupon.discountValue > 0) {
        savingsAmount = originalTotal * (coupon.discountValue / 100);
        finalTotal = (originalTotal - savingsAmount).clamp(0, originalTotal);
      } else if (!coupon.isFreeItem &&
          coupon.isFixed &&
          coupon.discountValue > 0) {
        savingsAmount = coupon.discountValue.clamp(0, originalTotal);
        finalTotal = (originalTotal - savingsAmount).clamp(0, originalTotal);
      }
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Header Row: Icon + Section Title + Discount Pill
        Row(
          children: [
            Container(
              padding: const EdgeInsets.all(6),
              decoration: BoxDecoration(
                gradient: AppColors.primaryGradient,
                borderRadius: BorderRadius.circular(9),
                boxShadow: [
                  BoxShadow(
                    color: AppColors.primary.withValues(alpha: 0.22),
                    blurRadius: 6,
                    offset: const Offset(0, 2),
                  ),
                ],
              ),
              child: Icon(icon, size: 14, color: Colors.white),
            ),
            const SizedBox(width: 9),
            Expanded(
              child: Text(
                title,
                style: AppFonts.poppins(
                  fontSize: 14.5,
                  fontWeight: FontWeight.w700,
                  color: const Color(0xFF18181B),
                  height: 1.25,
                ),
              ),
            ),
            if (badgeLabel != null && badgeLabel!.isNotEmpty) ...[
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 9,
                  vertical: 3.5,
                ),
                decoration: BoxDecoration(
                  color: AppColors.primary.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Text(
                  badgeLabel!,
                  style: AppFonts.poppins(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w700,
                    color: AppColors.primary,
                    height: 1.15,
                  ),
                ),
              ),
            ],
          ],
        ),
        const SizedBox(height: 12),

        // 2-Column Food Page Menu List Style Grid
        GridView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          padding: EdgeInsets.zero,
          itemCount: items.length,
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: 2,
            crossAxisSpacing: 12,
            mainAxisSpacing: 14,
            childAspectRatio: selectable ? 0.72 : 0.80,
          ),
          itemBuilder: (context, index) {
            final item = items[index];
            final imageUrl = CouponService.resolveImageUrl(item.imageUrl);
            final hasImage = imageUrl != null && imageUrl.isNotEmpty;
            final origPrice = item.price;
            final hasPrice = origPrice != null && origPrice > 0;
            final discounted =
                hasPrice ? _discountedUnitPrice(origPrice) : null;
            final selectedQty =
                selectable ? (selectedQuantities[item.menuItemId] ?? 0) : 0;
            final isSelected = selectedQty > 0;
            final discountTag = highlight
                ? context.tr('coupon.free')
                : (!coupon.isFreeItem && coupon.isPercentage && coupon.discountValue > 0
                    ? '-${_formatNum(coupon.discountValue)}%'
                    : null);

            return GestureDetector(
              onTap: selectable ? () => onToggleItem?.call(item) : null,
              behavior: HitTestBehavior.opaque,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        AnimatedContainer(
                          duration: const Duration(milliseconds: 180),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(16),
                            border: selectable && isSelected
                                ? Border.all(
                                    color: AppColors.primary,
                                    width: 2,
                                  )
                                : Border.all(
                                    color: Colors.black.withValues(alpha: 0.06),
                                    width: 0.8,
                                  ),
                          ),
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(
                              selectable && isSelected ? 14 : 15,
                            ),
                            child: hasImage
                                ? CachedNetworkImage(
                                    imageUrl: imageUrl,
                                    memCacheWidth: 400,
                                    fit: BoxFit.cover,
                                    placeholder: (_, _) => MenuImagePlaceholder(
                                      title: item.name,
                                    ),
                                    errorWidget: (_, _, _) =>
                                        MenuImagePlaceholder(title: item.name),
                                  )
                                : MenuImagePlaceholder(title: item.name),
                          ),
                        ),
                        if (discountTag != null)
                          Positioned(
                            left: 8,
                            top: 8,
                            child: MenuItemDiscountBadge(label: discountTag),
                          ),
                        if (selectable)
                          Positioned(
                            top: 8,
                            right: 8,
                            child: AnimatedContainer(
                              duration: const Duration(milliseconds: 180),
                              width: 24,
                              height: 24,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                gradient: isSelected
                                    ? AppColors.primaryGradient
                                    : null,
                                color: isSelected
                                    ? null
                                    : Colors.black.withValues(alpha: 0.35),
                                border: Border.all(
                                  color: Colors.white,
                                  width: 1.5,
                                ),
                              ),
                              child: isSelected
                                  ? const Icon(
                                      Icons.check_rounded,
                                      size: 15,
                                      color: Colors.white,
                                    )
                                  : null,
                            ),
                          ),
                      ],
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.only(top: 7, left: 2, right: 2),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          item.name,
                          style: AppFonts.poppins(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: Colors.black87,
                            height: 1.2,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        const SizedBox(height: 3),
                        Row(
                          children: [
                            if (hasPrice) ...[
                              if (discounted != null) ...[
                                Text(
                                  highlight
                                      ? context.tr('coupon.free')
                                      : _formatBaht(discounted),
                                  style: AppFonts.poppins(
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w700,
                                    color: highlight
                                        ? const Color(0xFF059669)
                                        : AppColors.primary,
                                    height: 1.15,
                                  ),
                                ),
                                const SizedBox(width: 5),
                                Flexible(
                                  child: Text(
                                    _formatBaht(origPrice),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: AppFonts.poppins(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w500,
                                      color: const Color(0xFFA1A1AA),
                                      decoration: TextDecoration.lineThrough,
                                      decorationColor: const Color(0xFFA1A1AA),
                                      height: 1.15,
                                    ),
                                  ),
                                ),
                              ] else
                                Text(
                                  _formatBaht(origPrice),
                                  style: AppFonts.poppins(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w700,
                                    color: Colors.black87,
                                    height: 1.15,
                                  ),
                                ),
                            ],
                            if (!selectable) ...[
                              const Spacer(),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 7,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  gradient: highlight
                                      ? AppColors.primaryGradient
                                      : null,
                                  color: highlight
                                      ? null
                                      : AppColors.primary.withValues(
                                          alpha: 0.09,
                                        ),
                                  borderRadius: BorderRadius.circular(10),
                                ),
                                child: Text(
                                  '×${item.quantity}',
                                  style: AppFonts.poppins(
                                    fontSize: 10.5,
                                    fontWeight: FontWeight.w700,
                                    color: highlight
                                        ? Colors.white
                                        : AppColors.primary,
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                        if (selectable) ...[
                          const SizedBox(height: 6),
                          SizedBox(
                            height: 28,
                            child: isSelected
                                ? Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      _QtyMiniButton(
                                        icon: Icons.remove_rounded,
                                        onTap: () =>
                                            onChangeQty?.call(item, -1),
                                      ),
                                      Padding(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 10,
                                        ),
                                        child: Text(
                                          '$selectedQty',
                                          style: AppFonts.poppins(
                                            fontSize: 12.5,
                                            fontWeight: FontWeight.w700,
                                            color: const Color(0xFF18181B),
                                          ),
                                        ),
                                      ),
                                      _QtyMiniButton(
                                        icon: Icons.add_rounded,
                                        filled: true,
                                        onTap: () => onChangeQty?.call(item, 1),
                                      ),
                                    ],
                                  )
                                : Align(
                                    alignment: Alignment.centerLeft,
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 10,
                                        vertical: 4,
                                      ),
                                      decoration: BoxDecoration(
                                        color: const Color(0xFFF4F4F5),
                                        borderRadius: BorderRadius.circular(999),
                                      ),
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          const Icon(
                                            Icons.add_rounded,
                                            size: 14,
                                            color: Color(0xFF52525B),
                                          ),
                                          const SizedBox(width: 2),
                                          Text(
                                            context.tr(
                                              'coupon.sheet_select_item',
                                            ),
                                            style: AppFonts.poppins(
                                              fontSize: 11,
                                              fontWeight: FontWeight.w600,
                                              color: const Color(0xFF52525B),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            );
          },
        ),

        // Bundle Price Anchoring Summary Bar (Live based on selected items)
        if (finalTotal != null &&
            savingsAmount != null &&
            savingsAmount > 0) ...[
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
            decoration: BoxDecoration(
              color: const Color(0xFFFFF8FA),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: AppColors.primary.withValues(alpha: 0.16),
              ),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        context.tr('coupon.sheet_bundle_total'),
                        style: AppFonts.poppins(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w600,
                          color: const Color(0xFF71717A),
                          height: 1.2,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.baseline,
                        textBaseline: TextBaseline.alphabetic,
                        children: [
                          Text(
                            finalTotal == 0
                                ? context.tr('coupon.free')
                                : _formatBaht(finalTotal),
                            style: AppFonts.poppins(
                              fontSize: 16,
                              fontWeight: FontWeight.w800,
                              color: AppColors.primary,
                              height: 1.15,
                            ),
                          ),
                          const SizedBox(width: 7),
                          Text(
                            _formatBaht(originalTotal),
                            style: AppFonts.poppins(
                              fontSize: 12,
                              fontWeight: FontWeight.w500,
                              color: const Color(0xFFA1A1AA),
                              decoration: TextDecoration.lineThrough,
                              decorationColor: const Color(0xFFA1A1AA),
                              height: 1.15,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 5,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0xFFECFDF5),
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(
                      color: const Color(0xFF10B981).withValues(alpha: 0.35),
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(
                        Icons.savings_rounded,
                        size: 13,
                        color: Color(0xFF059669),
                      ),
                      const SizedBox(width: 4),
                      Text(
                        context.trArgs('coupon.sheet_save_amount', {
                          'amount': _formatNum(savingsAmount),
                        }),
                        style: AppFonts.poppins(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          color: const Color(0xFF059669),
                          height: 1.15,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}

class _QtyMiniButton extends StatelessWidget {
  const _QtyMiniButton({
    required this.icon,
    required this.onTap,
    this.filled = false,
  });

  final IconData icon;
  final VoidCallback onTap;
  final bool filled;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: Container(
        width: 26,
        height: 26,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          gradient: filled ? AppColors.primaryGradient : null,
          color: filled ? null : AppColors.primary.withValues(alpha: 0.1),
        ),
        child: Icon(
          icon,
          size: 15,
          color: filled ? Colors.white : AppColors.primary,
        ),
      ),
    );
  }
}

/// Clean validity-period card shown when coupon dates are available.
class _ValidityPeriodCard extends StatelessWidget {
  final bool isUrgent;
  final String? validFrom;
  final String? validUntil;

  const _ValidityPeriodCard({
    required this.isUrgent,
    required this.validFrom,
    required this.validUntil,
  });

  String _validityText(BuildContext context) {
    if (validFrom != null && validUntil != null) {
      return '$validFrom – $validUntil';
    }
    if (validUntil != null) {
      return context.trArgs('coupon.until_short', {'date': validUntil!});
    }
    if (validFrom != null) return validFrom!;
    return '-';
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: isUrgent ? const Color(0xFFFFF5F7) : const Color(0xFFF8F9FB),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: isUrgent
              ? AppColors.primary.withValues(alpha: 0.22)
              : const Color(0xFFECEEF2),
        ),
      ),
      child: Row(
        children: [
          Container(
            width: 30,
            height: 30,
            decoration: BoxDecoration(
              color: isUrgent
                  ? AppColors.primary.withValues(alpha: 0.12)
                  : Colors.white,
              borderRadius: BorderRadius.circular(9),
            ),
            alignment: Alignment.center,
            child: Icon(
              isUrgent ? Icons.timer_outlined : Icons.calendar_today_rounded,
              size: 16,
              color: isUrgent ? AppColors.primary : const Color(0xFF71717A),
            ),
          ),
          const SizedBox(width: 9),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  context.tr('coupon.sheet_validity_period'),
                  style: AppFonts.poppins(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w500,
                    color: const Color(0xFF71717A),
                    height: 1.2,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 1),
                Text(
                  _validityText(context),
                  style: AppFonts.poppins(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: isUrgent
                        ? const Color(0xFFBE123C)
                        : const Color(0xFF18181B),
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
    );
  }
}

class _HowToUse extends StatelessWidget {
  const _HowToUse();

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 11),
      decoration: BoxDecoration(
        color: const Color(0xFFF8F9FB),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFFECEEF2)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            margin: const EdgeInsets.only(top: 1),
            padding: const EdgeInsets.all(5),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(8),
            ),
            child: const Icon(
              Icons.tips_and_updates_rounded,
              size: 15,
              color: AppColors.secondary,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  context.tr('coupon.how_to_use'),
                  style: AppFonts.poppins(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: const Color(0xFF27272A),
                    height: 1.2,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  context.tr('coupon.how_to_use_desc'),
                  style: AppFonts.poppins(
                    fontSize: 11.5,
                    height: 1.45,
                    color: const Color(0xFF52525B),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Subtle urgency / loss-aversion nudge strip directly above the CTA buttons.
class _ActionNudgeBanner extends StatelessWidget {
  final bool isUrgent;
  final bool isOneTime;
  final String text;

  const _ActionNudgeBanner({
    required this.isUrgent,
    required this.isOneTime,
    required this.text,
  });

  @override
  Widget build(BuildContext context) {
    final highlight = isUrgent || isOneTime;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
      decoration: BoxDecoration(
        color: highlight
            ? const Color(0xFFFFF1F3)
            : AppColors.primary.withValues(alpha: 0.05),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(
            isUrgent
                ? Icons.local_fire_department_rounded
                : isOneTime
                    ? Icons.bolt_rounded
                    : Icons.check_circle_rounded,
            size: 14,
            color: highlight ? const Color(0xFFE11D48) : AppColors.primary,
          ),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              text,
              textAlign: TextAlign.center,
              style: AppFonts.poppins(
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                color: highlight
                    ? const Color(0xFFBE123C)
                    : const Color(0xFF3F3F46),
                height: 1.25,
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }
}

/// High-contrast primary gradient CTA with subtle periodic light sheen.
class _PrimarySheenActionButton extends StatelessWidget {
  final bool enabled;
  final bool isLoading;
  final VoidCallback onPressed;
  final IconData icon;
  final String label;
  final Animation<double> animation;

  const _PrimarySheenActionButton({
    required this.enabled,
    this.isLoading = false,
    required this.onPressed,
    required this.icon,
    required this.label,
    required this.animation,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        gradient: enabled
            ? AppColors.primaryGradient
            : AppColors.primaryGradientDisabled,
        borderRadius: BorderRadius.circular(16),
        boxShadow: enabled
            ? [
                BoxShadow(
                  color: AppColors.primary.withValues(alpha: 0.34),
                  blurRadius: 12,
                  offset: const Offset(0, 4),
                ),
              ]
            : null,
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(16),
        child: Stack(
          children: [
            SizedBox(
              width: double.infinity,
              child: ElevatedButton.icon(
                onPressed: enabled && !isLoading ? onPressed : null,
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.transparent,
                  disabledBackgroundColor: Colors.transparent,
                  shadowColor: Colors.transparent,
                  foregroundColor: Colors.white,
                  disabledForegroundColor: Colors.white70,
                  elevation: 0,
                  padding: const EdgeInsets.symmetric(vertical: 15),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(16),
                  ),
                ),
                icon: isLoading
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : Icon(icon, size: 20),
                label: Text(
                  label,
                  style: AppFonts.poppins(
                    fontWeight: FontWeight.w700,
                    fontSize: 15,
                    height: 1.25,
                  ),
                ),
              ),
            ),
            if (enabled)
              Positioned.fill(
                child: IgnorePointer(
                  child: AnimatedBuilder(
                    animation: animation,
                    builder: (_, _) {
                      final t = animation.value;
                      if (t > 0.30) return const SizedBox.shrink();
                      final progress = t / 0.30;
                      final x = -1.6 + (progress * 3.2);
                      return DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment(x, -0.5),
                            end: Alignment(x + 0.55, 0.5),
                            colors: [
                              Colors.transparent,
                              Colors.white.withValues(alpha: 0.22),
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
      ),
    );
  }
}

class _CouponWishlistButton extends StatefulWidget {
  final int couponId;
  final bool elevatedOnPhoto;

  const _CouponWishlistButton({
    required this.couponId,
    this.elevatedOnPhoto = false,
  });

  @override
  State<_CouponWishlistButton> createState() => _CouponWishlistButtonState();
}

class _CouponWishlistButtonState extends State<_CouponWishlistButton> {
  bool _saved = false;
  bool _loading = false;
  bool _initializing = true;

  @override
  void initState() {
    super.initState();
    _loadSavedState();
  }

  Future<void> _loadSavedState() async {
    if (!AuthService().isLoggedIn) {
      if (mounted) setState(() => _initializing = false);
      return;
    }
    try {
      final saved =
          await CouponService.instance.isWishlisted(widget.couponId);
      if (!mounted) return;
      setState(() {
        _saved = saved;
        _initializing = false;
      });
    } catch (_) {
      if (mounted) setState(() => _initializing = false);
    }
  }

  Future<void> _toggle() async {
    if (_loading || _initializing) return;
    if (!await GuestAuthGuard.requireAccount(context)) return;
    setState(() => _loading = true);
    try {
      final saved = await CouponService.instance.toggleWishlist(widget.couponId);
      if (!mounted) return;
      setState(() {
        _saved = saved;
        _loading = false;
      });
      if (saved) {
        final rootNavigator = Navigator.of(context, rootNavigator: true);
        AppDialog.showToast(
          context,
          context.tr('coupon.saved_to_wishlist'),
          actionLabel: context.tr('wishlist.view_action'),
          onAction: () {
            rootNavigator.push(
              MaterialPageRoute(builder: (_) => const SavedCouponsPage()),
            );
          },
        );
      } else {
        AppDialog.showToast(
          context,
          context.tr('coupon.removed_from_wishlist'),
        );
      }
    } catch (_) {
      if (mounted) {
        setState(() => _loading = false);
        AppDialog.showToast(
          context,
          context.tr('common.favorite_failed'),
          isError: true,
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final label = context.tr(_saved ? 'coupon.saved' : 'coupon.save_for_later');

    return Tooltip(
      message: label,
      child: IconButton(
        onPressed: (_loading || _initializing) ? null : _toggle,
        icon: _loading
            ? SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: AppColors.primary.withValues(alpha: 0.7),
                ),
              )
            : Icon(
                _saved ? Icons.bookmark_rounded : Icons.bookmark_border_rounded,
                size: 20,
                color: _saved ? AppColors.primary : const Color(0xFF3F3F46),
              ),
        style: IconButton.styleFrom(
          backgroundColor: widget.elevatedOnPhoto
              ? Colors.white.withValues(alpha: 0.92)
              : (_saved
                  ? AppColors.primary.withValues(alpha: 0.1)
                  : const Color(0xFFF4F4F5)),
          minimumSize: const Size(36, 36),
          padding: EdgeInsets.zero,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(11),
          ),
        ),
      ),
    );
  }
}
