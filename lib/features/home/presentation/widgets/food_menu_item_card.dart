import 'package:flutter/material.dart';
import 'package:mytogetherapp/core/localization/app_translations.dart';
import 'package:mytogetherapp/core/theme/app_fonts.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:phosphoricons_flutter/phosphoricons_flutter.dart';
import '../../../../core/utils/price_formatter.dart';
import 'shop_item_metadata_row.dart';
import 'package:mytogetherapp/core/theme/app_colors.dart';
import 'package:mytogetherapp/core/presentation/widgets/gradient_text.dart';
import 'package:mytogetherapp/core/network/api_client.dart';
import 'image_skeleton_loader.dart';
import 'flash_highlight_widgets.dart';
import 'menu_item_discount_badge.dart';
import '../screens/menu_detail_page.dart';
import '../screens/restaurant_detail_page.dart';
import 'package:mytogetherapp/core/presentation/widgets/app_dialog.dart';
import '../../../../core/auth/guest_auth_guard.dart';
import '../../../../core/presentation/widgets/menu_image_placeholder.dart';
import 'order_unavailability_ui.dart';
import '../../data/models/shop_dto.dart' show OperatingHourDto;
import '../../data/restaurant_order_availability.dart';
import '../../data/shop_order_state_cache.dart';
import '../../../wishlist/data/repositories/wishlist_repository.dart';
import '../../../wishlist/presentation/wishlist_favorite_action.dart';

class FoodMenuItemCard extends StatefulWidget {
  final String id;
  final String restaurantId;
  final String title;
  final double price;
  final String currency;
  final String imagePath;
  final String restaurantName;
  final bool isFavorite;
  final double rating;
  final double? originalPrice;
  final String? displayPrice;
  final bool showRestaurantName;
  final int reviewCount;
  final double? distanceKm;
  final String? estimatedTime;
  final String? deliveryFee;
  final String? originalDeliveryFee;
  final VoidCallback? onFavoriteToggle;
  /// When true (default) a "saved/removed" toast is shown automatically on
  /// favorite tap. Set false when the parent already shows its own toast.
  final bool showFavoriteToast;
  /// When true (default) and a valid menu item [id] is present, the heart
  /// manages itself against the shared wishlist (instant, cross-page in sync)
  /// and [onFavoriteToggle] acts only as a gate. Set false for the legacy
  /// parent-driven behaviour (used by the wishlist screen).
  final bool selfManageFavorite;
  final bool isHighlighted;
  final bool isFlash;
  final DateTime? flashEndsAt;
  final bool forceRestaurantNavigation;
  final String? targetMenuItemId;
  // Real-time status fields
  final bool isAvailable;
  final String publishStatus;
  final bool deliveryEnabled;
  final List<OperatingHourDto> operatingHours;
  final String restaurantStatus;
  final RestaurantOrderAvailability? orderAvailability;
  /// When true, skips the per-card closed/delivery status line (restaurant
  /// detail page shows one strip + hint instead).
  final bool suppressOrderStatusLine;
  /// Last order's size, extras, options, and note. Used by Order Again.
  final int? reorderVariantId;
  final List<int>? reorderAdditionalVariantIds;
  final List<int>? reorderOptionIds;
  final String? reorderInstructions;

  const FoodMenuItemCard({
    super.key,
    required this.id,
    required this.restaurantId,
    required this.title,
    required this.price,
    required this.currency,
    required this.imagePath,
    required this.restaurantName,
    this.isFavorite = false,
    this.rating = 0.0,
    this.originalPrice,
    this.displayPrice,
    this.showRestaurantName = true,
    this.distanceKm,
    this.reviewCount = 0,
    this.estimatedTime,
    this.deliveryFee,
    this.originalDeliveryFee,
    this.onFavoriteToggle,
    this.showFavoriteToast = true,
    this.selfManageFavorite = true,
    this.isHighlighted = false,
    this.isFlash = false,
    this.flashEndsAt,
    this.forceRestaurantNavigation = false,
    this.targetMenuItemId,
    this.isAvailable = true,
    this.publishStatus = 'PUBLISHED',
    this.deliveryEnabled = true,
    this.operatingHours = const [],
    this.restaurantStatus = 'Open',
    this.orderAvailability,
    this.suppressOrderStatusLine = false,
    this.reorderVariantId,
    this.reorderAdditionalVariantIds,
    this.reorderOptionIds,
    this.reorderInstructions,
  });

  @override
  State<FoodMenuItemCard> createState() => _FoodMenuItemCardState();
}

class _FoodMenuItemCardState extends State<FoodMenuItemCard> with TickerProviderStateMixin {
  late AnimationController _controller;
  late AnimationController _borderController;
  late AnimationController _floatController;
  late Animation<double> _scaleAnimation;
  late Animation<Offset> _floatAnimation;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2500),
    );

    _scaleAnimation = TweenSequence<double>([
      TweenSequenceItem(tween: Tween(begin: 1.0, end: 1.05).chain(CurveTween(curve: Curves.easeInOutCubic)), weight: 40),
      TweenSequenceItem(tween: Tween(begin: 1.05, end: 1.0).chain(CurveTween(curve: Curves.elasticOut)), weight: 60),
    ]).animate(_controller);

    _floatController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1500),
    );

    _floatAnimation = Tween<Offset>(
      begin: Offset.zero,
      end: const Offset(0, -0.04), // 4% upward translation
    ).animate(CurvedAnimation(parent: _floatController, curve: Curves.easeInOutSine));

    _borderController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2000),
    );

    if (widget.isHighlighted) {
      _controller.forward();
      _floatController.repeat(reverse: true);
      // Start border tracing animation after a slight delay
      Future.delayed(const Duration(milliseconds: 400), () {
        if (mounted) _borderController.repeat();
      });
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    _borderController.dispose();
    _floatController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    ShopOrderStateCache.instance.ensureListening();

    final bool isAsset = widget.imagePath.startsWith('assets/');
    final bool isNetworkImage = !isAsset && widget.imagePath.trim().isNotEmpty;
    
    String networkUrl = widget.imagePath;
    if (isNetworkImage && !networkUrl.startsWith('http')) {
      networkUrl = '${ApiClient.baseUrl}/${networkUrl.startsWith('/') ? networkUrl.substring(1) : networkUrl}';
    }

    final double effectivePrice = (widget.price == 0 && widget.originalPrice != null && widget.originalPrice! > 0)
        ? widget.originalPrice!
        : widget.price;
    final bool hasDiscount = widget.originalPrice != null && widget.originalPrice! > effectivePrice;
    final discountBadge = menuItemDiscountBadgeLabel(
      originalPrice: widget.originalPrice,
      sellingPrice: effectivePrice,
    );

    final bool effectiveIsHidden = (widget.publishStatus == 'UNPUBLISHED' || 
                                   widget.publishStatus == 'ARCHIVED' || 
                                   widget.publishStatus == 'DRAFT');
    final bool effectiveIsDisabled = !effectiveIsHidden && !widget.isAvailable;

    if (effectiveIsHidden) return const SizedBox.shrink();

    return ListenableBuilder(
      listenable: ShopOrderStateCache.instance,
      builder: (context, _) {
        final shopId = int.tryParse(widget.restaurantId) ?? 0;
        final availability = widget.orderAvailability ??
            (shopId > 0
                ? ShopOrderStateCache.instance.availabilityForShopIdOrDefault(
                    shopId,
                    deliveryEnabled: widget.deliveryEnabled,
                    operatingHours: widget.operatingHours,
                    status: widget.restaurantStatus,
                  )
                : RestaurantOrderAvailability.fromParts(
                    deliveryEnabled: widget.deliveryEnabled,
                    operatingHours: widget.operatingHours,
                    status: widget.restaurantStatus,
                  ));
        final bool orderBlocked = availability.isBlocked;
        final showBadge = orderBlocked && !effectiveIsDisabled;
        final shouldDimImage = showBadge && availability.shouldDimImage;
        final hintLine = widget.suppressOrderStatusLine || showBadge
            ? ''
            : availability.menuCardHintLine(context);

        return AnimatedBuilder(
      animation: Listenable.merge([_controller, _floatController]),
      builder: (context, _) {
        return FractionalTranslation(
          translation: _floatAnimation.value,
          child: Transform.scale(
            scale: _scaleAnimation.value,
            child: _OutOfStockWrapper(
              isDisabled: effectiveIsDisabled,
              orderBlocked: orderBlocked && !effectiveIsDisabled,
              child: GestureDetector(
                onTap: effectiveIsDisabled
                    ? null
                    : () {
                        if (widget.forceRestaurantNavigation) {
                          Navigator.push(
                            context,
                            MaterialPageRoute(
                              builder: (context) => RestaurantDetailPage(
                                id: widget.restaurantId,
                                name: widget.restaurantName,
                                targetMenuItemId: widget.id,
                                isFavorite: false,
                              ),
                            ),
                          );
                          return;
                        }
                        Navigator.push(
                          context,
                          MaterialPageRoute(
                            builder: (context) => MenuDetailPage(
                              id: widget.id,
                              restaurantId: widget.restaurantId,
                              title: widget.title,
                              price: effectivePrice,
                              currency: widget.currency,
                              imagePath: widget.imagePath,
                              restaurantName: widget.restaurantName,
                              displayPrice: widget.displayPrice,
                              description: '',
                              isFavorite: widget.isFavorite,
                              initialVariantId: widget.reorderVariantId,
                              initialAdditionalVariantIds:
                                  widget.reorderAdditionalVariantIds,
                              initialOptionIds: widget.reorderOptionIds,
                              initialInstructions: widget.reorderInstructions,
                              isFlash: widget.isFlash,
                              flashEndsAt: widget.flashEndsAt,
                            ),
                          ),
                        );
                      },
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Image Section
                  Expanded(
                    child: Stack(
                      children: [
                        Positioned.fill(
                          child: AnimatedBuilder(
                            animation: _borderController,
                            builder: (context, child) {
                              return ShaderMask(
                                blendMode: BlendMode.srcATop,
                                shaderCallback: (Rect bounds) {
                                  final double slide = (_borderController.value * 3) - 1.5;
                                  return LinearGradient(
                                    begin: Alignment.topLeft,
                                    end: Alignment.bottomRight,
                                    colors: [
                                      Colors.white.withValues(alpha: 0.0),
                                      Colors.white.withValues(alpha: 0.0),
                                      Colors.white.withValues(alpha: 0.6),
                                      Colors.white.withValues(alpha: 0.8),
                                      Colors.white.withValues(alpha: 0.6),
                                      Colors.white.withValues(alpha: 0.0),
                                      Colors.white.withValues(alpha: 0.0),
                                    ],
                                    stops: const [0.0, 0.35, 0.45, 0.5, 0.55, 0.65, 1.0],
                                    transform: GradientRotation(0.35),
                                    tileMode: TileMode.clamp,
                                  ).createShader(
                                    Rect.fromLTWH(
                                      bounds.width * slide,
                                      bounds.height * slide,
                                      bounds.width,
                                      bounds.height,
                                    ),
                                  );
                                },
                                child: child,
                              );
                            },
                            child: UnavailableImageDim(
                              active: shouldDimImage,
                              child: Container(
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(16),
                                  border: widget.isFlash
                                      ? Border.all(
                                          color: AppColors.primary
                                              .withValues(alpha: 0.65),
                                          width: 1.5,
                                        )
                                      : null,
                                  boxShadow: widget.isFlash
                                      ? [
                                          BoxShadow(
                                            color: AppColors.primary
                                                .withValues(alpha: 0.16),
                                            blurRadius: 10,
                                            offset: const Offset(0, 3),
                                          ),
                                        ]
                                      : null,
                                ),
                                child: ClipRRect(
                                  borderRadius: BorderRadius.circular(
                                    widget.isFlash ? 14.5 : 16,
                                  ),
                                  clipBehavior: Clip.antiAlias,
                                  child: (widget.imagePath.isEmpty || widget.imagePath.trim().isEmpty)
                                      ? MenuImagePlaceholder(title: widget.title)
                                      : (isNetworkImage
                                          ? CachedNetworkImage(
                                              imageUrl: networkUrl,
                                              width: double.infinity,
                                              fit: BoxFit.cover,
                                              memCacheWidth: 400,
                                              placeholder: (context, url) => const ImageSkeletonLoader(),
                                              errorWidget: (context, url, error) => MenuImagePlaceholder(title: widget.title),
                                              fadeInDuration: Duration.zero, 
                                              fadeOutDuration: Duration.zero,
                                            )
                                          : Image.asset(
                                              widget.imagePath,
                                              width: double.infinity,
                                              fit: BoxFit.cover,
                                              errorBuilder: (context, error, stackTrace) => MenuImagePlaceholder(title: widget.title),
                                            )),
                                ),
                              ),
                            ),
                          ),
                        ),
                        if (showBadge)
                          Positioned(
                            left: 8,
                            bottom: 8,
                            child: OrderStatusImageBadge(
                              reason: availability.reason,
                            ),
                          ),
                        if (widget.isFlash)
                          Positioned(
                            left: 1.5,
                            top: 1.5,
                            child: ClipRRect(
                              borderRadius: const BorderRadius.only(
                                topLeft: Radius.circular(14.5),
                              ),
                              child: FlashCornerRibbon(
                                label: discountBadge ??
                                    context.tr('home.flash_special_badge'),
                              ),
                            ),
                          )
                        else if (discountBadge != null)
                          Positioned(
                            left: 8,
                            top: 8,
                            child: MenuItemDiscountBadge(label: discountBadge),
                          ),
                        Positioned(
                          top: 8,
                          right: 8,
                          child: _buildFavoriteButton(context),
                        ),
                      ],
                    ),
                  ),
                  // Text Info Section
                  Padding(
                    padding: const EdgeInsets.only(top: 8.0, left: 2.0, right: 2.0),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          widget.title,
                          style: AppFonts.poppins(
                            fontWeight: FontWeight.w600,
                            fontSize: 13,
                            color: Colors.black87,
                            height: 1.2,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        const SizedBox(height: 4),
                        if (effectivePrice > 0 ||
                            hasDiscount ||
                            (widget.displayPrice != null &&
                                widget.displayPrice != '฿ 0' &&
                                widget.displayPrice != '฿0' &&
                                widget.displayPrice != '0')) ...[
                          FittedBox(
                            fit: BoxFit.scaleDown,
                            alignment: Alignment.centerLeft,
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.baseline,
                              textBaseline: TextBaseline.alphabetic,
                              children: [
                                GradientText(
                                  widget.displayPrice ??
                                      effectivePrice
                                          .toStringAsFixed(0)
                                          .toFormattedPrice(currency: widget.currency),
                                  style: AppFonts.poppins(
                                    fontWeight: FontWeight.w700,
                                    fontSize: 14,
                                  ),
                                ),
                                if (hasDiscount) ...[
                                  const SizedBox(width: 6),
                                  Text(
                                    widget.originalPrice!
                                        .toStringAsFixed(0)
                                        .toFormattedPrice(currency: widget.currency),
                                    style: AppFonts.poppins(
                                      color: Colors.grey[500],
                                      fontWeight: FontWeight.w400,
                                      fontSize: 11,
                                      decoration: TextDecoration.lineThrough,
                                    ),
                                  ),
                                ] else if (widget.isFlash) ...[
                                  const SizedBox(width: 5),
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 4.5,
                                      vertical: 1.5,
                                    ),
                                    decoration: BoxDecoration(
                                      gradient: LinearGradient(
                                        colors: [
                                          AppColors.primary.withValues(alpha: 0.12),
                                          AppColors.secondary.withValues(alpha: 0.14),
                                        ],
                                      ),
                                      borderRadius: BorderRadius.circular(4),
                                      border: Border.all(
                                        color: AppColors.secondary
                                            .withValues(alpha: 0.35),
                                        width: 0.7,
                                      ),
                                    ),
                                    child: GradientText(
                                      context.tr('home.flash_price_tag'),
                                      gradient: AppColors.primaryGradient,
                                      style: AppFonts.poppins(
                                        fontSize: 8.5,
                                        fontWeight: FontWeight.w700,
                                        height: 1.1,
                                      ),
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                          const SizedBox(height: 2),
                        ],
                        OrderBlockedMenuHint(
                          text: hintLine,
                          reason: availability.reason,
                        ),
                        if (hintLine.isNotEmpty) const SizedBox(height: 2),
                        if (widget.showRestaurantName && widget.restaurantName.isNotEmpty) ...[
                          Row(
                            children: [
                              Icon(PhosphorIcons.storefront, size: 12, color: Colors.grey[600]),
                              const SizedBox(width: 4),
                              Expanded(
                                child: Text(
                                  widget.restaurantName,
                                  style: AppFonts.poppins(
                                    fontSize: 11,
                                    color: Colors.grey[600],
                                    fontWeight: FontWeight.w500,
                                  ),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 4),
                        ],
                        Transform.translate(
                          offset: const Offset(-1.5, 0),
                          child: ShopItemMetadataRow(
                            rating: widget.rating > 0 ? widget.rating : null,
                            reviewCount: widget.reviewCount,
                            distanceKm: widget.distanceKm,
                            deliveryTime: widget.estimatedTime,
                            showDeliveryFee: false,
                            fontSize: 10,
                            iconSize: 12,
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
            );
          },
        );
      },
    );
  }

  /// Builds the favorite heart. When self-managing with a valid menu item id,
  /// the heart reflects the shared wishlist reactively and toggles through it,
  /// keeping the saved state in sync across every screen.
  Widget _buildFavoriteButton(BuildContext context) {
    final int menuId = int.tryParse(widget.id) ?? 0;
    final bool selfManaged = widget.selfManageFavorite &&
        menuId > 0 &&
        widget.onFavoriteToggle != null;

    if (selfManaged) {
      return ListenableBuilder(
        listenable: WishlistRepository.instance,
        builder: (context, _) {
          final saved = WishlistFavoriteAction.isSaved(
            WishlistKind.menuItem,
            menuId,
            widget.isFavorite,
          );
          return _favoriteIcon(
            saved: saved,
            onTap: () => WishlistFavoriteAction.toggle(
              context,
              WishlistKind.menuItem,
              menuId,
              currentlySaved: saved,
              showToast: widget.showFavoriteToast,
            ),
          );
        },
      );
    }

    return _favoriteIcon(
      saved: widget.isFavorite,
      onTap: widget.onFavoriteToggle != null
          ? _handleFavoriteTap
          : () => AppDialog.showUnavailable(context),
    );
  }

  Widget _favoriteIcon({required bool saved, required VoidCallback onTap}) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.all(6),
        decoration: BoxDecoration(
          color: Colors.white,
          shape: BoxShape.circle,
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.1),
              blurRadius: 4,
              offset: const Offset(0, 2),
            ),
          ],
        ),
        child: Icon(
          saved ? PhosphorIcons.heartFill : PhosphorIcons.heart,
          color: saved ? AppColors.primary : Colors.grey[400],
          size: 18,
        ),
      ),
    );
  }

  Future<void> _handleFavoriteTap() async {
    if (!await GuestAuthGuard.requireAccount(context)) return;
    if (!mounted) return;

    final willBeSaved = !widget.isFavorite;
    widget.onFavoriteToggle?.call();
    if (widget.showFavoriteToast) {
      AppDialog.showToast(
        context,
        context.tr(willBeSaved ? 'wishlist.saved' : 'wishlist.removed'),
      );
    }
  }
}

class _OutOfStockWrapper extends StatelessWidget {
  final bool isDisabled;
  final bool orderBlocked;
  final Widget child;

  const _OutOfStockWrapper({
    required this.isDisabled,
    this.orderBlocked = false,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    if (!isDisabled && !orderBlocked) return child;
    if (orderBlocked && !isDisabled) return child;
    return Stack(
      children: [
        child,
        // "Unavailable" overlay centered specifically over the image area
        Positioned.fill(
          child: LayoutBuilder(
            builder: (context, constraints) {
              // The image section usually takes the top ~60-70% of the card
              // We want to center the label in that area.
              return Column(
                children: [
                  Expanded(
                    child: Center(
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.7),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: Colors.white24, width: 1),
                        ),
                        child: Text(
                          context.tr('common.unavailable'),
                          style: AppFonts.poppins(
                            color: Colors.white,
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            letterSpacing: 0.5,
                          ),
                        ),
                      ),
                    ),
                  ),
                  const Spacer(), // Pushes the center above the text info area
                ],
              );
            },
          ),
        ),
      ],
    );
  }
}



