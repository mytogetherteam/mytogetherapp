import 'package:flutter/foundation.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:mytogetherapp/core/localization/app_translations.dart';
import 'package:flutter/services.dart';
import 'package:dio/dio.dart';
import 'package:mytogetherapp/core/theme/app_fonts.dart';
import 'package:phosphoricons_flutter/phosphoricons_flutter.dart';
import 'package:share_plus/share_plus.dart';
import 'package:cached_network_image/cached_network_image.dart';
import '../widgets/image_skeleton_loader.dart';
import '../widgets/review_card.dart';
import '../widgets/view_all_icon_button.dart';
import '../../../../core/utils/price_formatter.dart';
import '../../../../core/utils/menu_item_price.dart';
import '../../../cart/data/cart_manager.dart';
import '../../../cart/data/models/cart_dto.dart';
import '../../data/restaurant_data.dart';
import '../../data/restaurant_order_availability.dart';
import '../../data/shop_order_state_cache.dart';
import '../../data/flash_items_cache.dart';
import '../widgets/flash_highlight_widgets.dart';
import '../../data/repositories/restaurant_repository.dart';
import '../../../auth/data/repositories/user_location_repository.dart';
import '../widgets/order_unavailability_ui.dart';
import '../../data/models/food_detail_dto.dart';
import '../../../../core/presentation/widgets/custom_loading_indicator.dart';
import '../../../../core/network/dio_error_message.dart';
import '../../../../core/presentation/widgets/menu_image_placeholder.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../../core/auth/guest_auth_guard.dart';
import '../../../../core/presentation/widgets/gradient_text.dart';
import '../../../../core/presentation/widgets/full_screen_image_viewer.dart';
import '../../../../core/presentation/widgets/app_dialog.dart';
import '../../../wishlist/presentation/screens/wishlist_page.dart';
import '../../share_links.dart';

class MenuDetailPage extends StatefulWidget {
  final String id;
  final String restaurantId;
  final String title;
  final String description;
  final double price;
  final String currency;
  final String imagePath;
  final double rating;
  final int reviewCount;
  final String restaurantName;
  final String? displayPrice;

  const MenuDetailPage({
    super.key,
    required this.id,
    required this.restaurantId,
    required this.title,
    this.description = '',
    required this.price,
    this.currency = '',
    required this.imagePath,
    this.rating = 0.0,
    this.reviewCount = 0,
    this.restaurantName = '',
    this.displayPrice,
    this.initialVariantId,
    this.initialAdditionalVariantIds,
    this.initialOptionIds,
    this.initialInstructions,
    this.cartItemId,
    this.isFavorite,
    this.isFlash = false,
    this.flashEndsAt,
    this.onItemAdded,
  });

  final int? initialVariantId;
  final List<int>? initialAdditionalVariantIds;
  final List<int>? initialOptionIds;
  final String? initialInstructions;
  final String? cartItemId;
  final bool? isFavorite;
  final bool isFlash;
  final DateTime? flashEndsAt;

  /// Invoked after a successful add-to-cart instead of the default
  /// `Navigator.pop`. The search flow uses this to redirect the user to the
  /// restaurant detail page so they can keep adding items, rather than
  /// dropping them back on the search results.
  final void Function(BuildContext context)? onItemAdded;

  @override
  State<MenuDetailPage> createState() => _MenuDetailPageState();
}

class _MenuDetailPageState extends State<MenuDetailPage> {
  // Food Detail state
  FoodDetailDto? _currentFood;
  bool _isLoading = true;

  /// One selection per variant group (groupId → variantId).
  /// Multi-group menus (e.g. Protein + Spicy Level) must not share a single id.
  final Map<int, int> _selectedVariantByGroup = {};
  // Map<optionGroupId, Set<optionId>>
  final Map<int, Set<int>> _selectedOptions = {};

  // Scroll Controller for Icon Colors
  final ScrollController _scrollController = ScrollController();
  bool _isScrolled = false;

  // Quantity state
  int _quantity = 1;

  // Favorite state
  bool _isFavorite = false;
  bool _isTogglingFavorite = false;

  // Special instructions
  final TextEditingController _instructionsController = TextEditingController();
  final FocusNode _instructionsFocusNode = FocusNode();

  // Mock recommended items - To be replaced by API if available
  final List<Map<String, String>> _recommendedItems = [];

  final List<Map<String, dynamic>> _reviews = [];

  bool _isAddingToCart = false;
  Restaurant? _shopContext;
  Timer? _hoursRefreshTimer;
  late final VoidCallback _orderStateListener;

  RestaurantOrderAvailability? get _orderAvailability {
    if (_shopContext != null) {
      return RestaurantOrderAvailability.of(_shopContext!);
    }
    final shopId = int.tryParse(widget.restaurantId);
    if (shopId != null && shopId > 0) {
      return ShopOrderStateCache.instance.availabilityForShopIdOrDefault(shopId);
    }
    return null;
  }

  bool get _orderBlocked => _orderAvailability?.isBlocked ?? false;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    _instructionsController.text = widget.initialInstructions ?? '';
    _instructionsController.addListener(() {
      setState(() {});
    });
    CartManager.instance.addListener(_onCartChanged);
    _initializeSelections();
    _isFavorite = widget.isFavorite ?? false;

    _fetchFoodDetails();
    _loadShopContext();
    FlashItemsCache.instance.addListener(_onFlashCacheChanged);
    FlashItemsCache.instance.ensureLoaded();

    ShopOrderStateCache.instance.ensureListening();
    _orderStateListener = () {
      if (!mounted) return;
      final shopId = int.tryParse(widget.restaurantId);
      if (shopId == null) return;
      if (_shopContext == null) return;
      final cached = ShopOrderStateCache.instance.availabilityForShopIdOrDefault(
        shopId,
        deliveryEnabled: _shopContext!.deliveryEnabled,
        operatingHours: _shopContext!.operatingHours,
        status: _shopContext!.status,
      );
      setState(() {
        _shopContext = _shopContext!.copyWith(
          deliveryEnabled: cached.deliveryEnabled,
          status: cached.statusFallback,
        );
      });
    };
    ShopOrderStateCache.instance.addListener(_orderStateListener);
    _hoursRefreshTimer = Timer.periodic(const Duration(minutes: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  void _onFlashCacheChanged() {
    if (mounted) setState(() {});
  }

  void _onFlashExpired() {
    FlashItemsCache.instance.ensureLoaded(force: true);
    _fetchFoodDetails();
    if (mounted) setState(() {});
  }

  DateTime? get _resolvedFlashEndsAt {
    final food = _currentFood;
    if (food != null && food.flashEndsAt != null) return food.flashEndsAt;
    final menuId = int.tryParse(widget.id) ?? 0;
    final cached = FlashItemsCache.instance.metaForMenuItem(menuId);
    if (cached?.endsAt != null) return cached!.endsAt;
    return widget.flashEndsAt;
  }

  bool get _isLiveFlash {
    final now = DateTime.now();
    final food = _currentFood;
    if (food != null &&
        food.isFlash &&
        (food.flashEndsAt == null || food.flashEndsAt!.isAfter(now))) {
      return true;
    }
    final menuId = int.tryParse(widget.id) ?? 0;
    if (FlashItemsCache.instance.metaForMenuItem(menuId) != null) {
      return true;
    }
    if (widget.isFlash &&
        (widget.flashEndsAt == null || widget.flashEndsAt!.isAfter(now))) {
      return true;
    }
    return false;
  }

  Future<void> _loadShopContext() async {
    final shopId = int.tryParse(widget.restaurantId);
    if (shopId == null || shopId <= 0) return;
    try {
      final coords =
          await UserLocationRepository.instance.resolveActiveCoordinates();
      final restaurant = await RestaurantRepository.instance.getShopById(
        shopId,
        lat: coords.lat,
        lon: coords.lon,
      );
      if (mounted) {
        setState(() => _shopContext = restaurant);
      }
    } catch (e) {
      if (kDebugMode) debugPrint('menu_detail_page.dart: ignored error: $e');
    }
  }

  void _initializeSelections() {
    // Variant/option group mapping needs food detail — applied in _fetchFoodDetails.
  }

  List<MenuItemVariantDto> get _selectedVariantDtos {
    final food = _currentFood;
    if (food == null || _selectedVariantByGroup.isEmpty) return const [];
    final out = <MenuItemVariantDto>[];
    for (final id in _selectedVariantByGroup.values) {
      try {
        out.add(food.variants.firstWhere((v) => v.id == id));
      } catch (e) {
        if (kDebugMode) debugPrint('menu_detail_page.dart: ignored error: $e');
      }
    }
    out.sort((a, b) {
      final g = (a.variantGroupDisplayOrder ?? 0)
          .compareTo(b.variantGroupDisplayOrder ?? 0);
      if (g != 0) return g;
      return (a.displayOrder ?? 0).compareTo(b.displayOrder ?? 0);
    });
    return out;
  }

  /// Cart/API primary variantId — highest-priced pick.
  int? get _primaryVariantId {
    final selected = _selectedVariantDtos;
    if (selected.isEmpty) return null;
    var best = selected.first;
    for (final v in selected.skip(1)) {
      if (v.price > best.price) best = v;
    }
    return best.id;
  }

  /// Other group picks sent as additionalVariantIds.
  List<int> get _additionalVariantIds {
    final primary = _primaryVariantId;
    return _selectedVariantDtos
        .map((v) => v.id)
        .where((id) => primary == null || id != primary)
        .toList()
      ..sort();
  }

  double _baseMenuPrice(FoodDetailDto food) {
    // API `price` is already the discounted selling price when present.
    final currentPrice = food.price;
    final originalPrice = food.originalPrice ?? 0.0;
    if (currentPrice > 0) return currentPrice;
    if (originalPrice > 0) {
      return effectiveMenuItemPrice(
        originalPrice: originalPrice,
        discountAmount: food.discountAmount,
        discountPercentage: food.discountPercentage,
      );
    }
    return 0;
  }

  /// Absolute + surcharge variant pricing (matches backend cart-price.util).
  double _resolvedVariantOrBasePrice(FoodDetailDto food) {
    final selected = _selectedVariantDtos;
    if (selected.isEmpty) return _baseMenuPrice(food);
    final fromVariants = resolveSelectedVariantsListPrice(
      selectedPrices: selected.map((v) => v.price).toList(),
      menuOriginalPrice: food.originalPrice ?? food.price,
      discountAmount: food.discountAmount,
      discountPercentage: food.discountPercentage,
    );
    if (fromVariants == null) return _baseMenuPrice(food);
    if (fromVariants <= 0) return _baseMenuPrice(food);
    return fromVariants;
  }

  ({String? en, String? mm}) _combinedVariantNames() {
    final selected = _selectedVariantDtos;
    if (selected.isEmpty) return (en: null, mm: null);
    final en = selected
        .map((v) => (v.nameEn ?? v.name).trim())
        .where((s) => s.isNotEmpty)
        .join(', ');
    final mmParts = selected
        .map((v) => (v.nameMm ?? '').trim())
        .where((s) => s.isNotEmpty)
        .toList();
    return (
      en: en.isEmpty ? null : en,
      mm: mmParts.isEmpty ? null : mmParts.join(', '),
    );
  }

  String? _missingRequiredOptionGroupName() {
    final food = _currentFood;
    if (food == null) return null;
    for (final group in food.optionGroups) {
      final min = group.minSelection;
      if (min <= 0) continue;
      final count = _selectedOptions[group.id]?.length ?? 0;
      if (count < min) return group.name;
    }
    return null;
  }

  void _onCartChanged() {
    if (mounted) {
      _syncWithCart();
    }
  }

  /// Default navigation after a successful add-to-cart. When [widget.onItemAdded]
  /// is supplied (search flow) it runs instead of popping, so the user is taken
  /// to the restaurant detail page to keep adding items.
  void _afterAddToCart() {
    if (!mounted) return;
    final onAdded = widget.onItemAdded;
    if (onAdded != null) {
      onAdded(context);
    } else {
      Navigator.pop(context);
    }
  }

  double _computeUnitPrice() {
    final food = _currentFood;
    if (food != null) {
      var price = _resolvedVariantOrBasePrice(food);
      for (final group in food.optionGroups) {
        for (final optId in _selectedOptions[group.id] ?? const <int>[]) {
          try {
            price += group.options.firstWhere((o) => o.id == optId).price;
          } catch (e) {
            if (kDebugMode) debugPrint('menu_detail_page.dart: ignored error: $e');
          }
        }
      }
      return price;
    }
    return widget.price;
  }

  List<String> _selectedOptionNames() {
    final names = <String>[];
    final food = _currentFood;
    if (food == null) return names;
    for (final group in food.optionGroups) {
      for (final optId in _selectedOptions[group.id] ?? const <int>[]) {
        try {
          names.add(group.options.firstWhere((o) => o.id == optId).name);
        } catch (e) {
          if (kDebugMode) debugPrint('menu_detail_page.dart: ignored error: $e');
        }
      }
    }
    return names;
  }

  Future<void> _shareDish(BuildContext buttonContext) async {
    HapticFeedback.lightImpact();
    final box = buttonContext.findRenderObject() as RenderBox?;
    final origin = box != null && box.hasSize
        ? box.localToGlobal(Offset.zero) & box.size
        : null;
    final food = _currentFood;
    final dishId = food?.id ?? int.tryParse(widget.id);
    if (dishId == null || dishId <= 0) return;
    final dish = food?.name ?? widget.title;
    final shop = food?.shopName ?? widget.restaurantName;
    final intro = shop.trim().isEmpty
        ? context.tr('menu.share_text_plain').replaceAll('{dish}', dish)
        : context
            .tr('menu.share_text')
            .replaceAll('{dish}', dish)
            .replaceAll('{shop}', shop);
    final link = dishShareLink(
      dishId: dishId,
      shopName: food?.shopNameEn ?? widget.restaurantName,
      dishName: food?.nameEn ?? widget.title,
    );
    try {
      await SharePlus.instance.share(
        ShareParams(
          text: '$intro\n$link',
          subject: dish,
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

  void _syncWithCart() {
    if (_currentFood == null) return;

    final allOptionIds = <int>[];
    for (final ids in _selectedOptions.values) {
      allOptionIds.addAll(ids);
    }

    // If we have a specific cartItemId we are editing, we should check its quantity
    // But we also want to know if the CURRENT selection matches ANY item in the cart
    // to show the correct quantity for that specific configuration.
    final cartItem = CartManager.instance.findItemInCarts(
      _currentFood!.id,
      variantId: _primaryVariantId,
      additionalVariantIds: _additionalVariantIds,
      optionIds: allOptionIds.isNotEmpty ? allOptionIds : null,
    );

    if (cartItem != null) {
      setState(() {
        _quantity = cartItem.quantity;
      });
    } else {
      // If we are editing but changed to a configuration that doesn't exist,
      // we might want to reset quantity to 1 or keep current.
      // Keep current is usually safer.
    }
  }

  Future<void> _fetchFoodDetails() async {
    final foodId = int.tryParse(widget.id);
    if (foodId == null) {
      if (mounted) setState(() => _isLoading = false);
      return;
    }

    try {
      final food = await RestaurantRepository.instance.getUserFoodById(foodId);
      if (mounted) {
        setState(() {
          _currentFood = food;
          _isLoading = false;

          if (food != null) {
            if (widget.initialVariantId != null) {
              try {
                final v = food.variants
                    .firstWhere((x) => x.id == widget.initialVariantId);
                _selectedVariantByGroup[v.variantGroupId ?? 0] = v.id;
              } catch (e) {
                if (kDebugMode) debugPrint('menu_detail_page.dart: ignored error: $e');
              }
            }
            final extras = widget.initialAdditionalVariantIds;
            if (extras != null) {
              for (final id in extras) {
                try {
                  final v = food.variants.firstWhere((x) => x.id == id);
                  _selectedVariantByGroup[v.variantGroupId ?? 0] = v.id;
                } catch (e) {
                  if (kDebugMode) debugPrint('menu_detail_page.dart: ignored error: $e');
                }
              }
            }

            // Map initial options to their groups
            if (widget.initialOptionIds != null) {
              for (final group in food.optionGroups) {
                final selectedInGroup = group.options
                    .where((o) => widget.initialOptionIds!.contains(o.id))
                    .map((o) => o.id)
                    .toSet();
                if (selectedInGroup.isNotEmpty) {
                  _selectedOptions[group.id] = selectedInGroup;
                }
              }
            }

            _syncWithCart();
            _isFavorite = food.isFavorite;
          }
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() => _isLoading = false);
      }
    }
  }

  List<String> get _galleryImages {
    if (_currentFood != null && _currentFood!.photoUrls.isNotEmpty) {
      return _currentFood!.photoUrls;
    }

    // If we have an imagePath from the widget, use it
    if (widget.imagePath.isNotEmpty) {
      return [widget.imagePath];
    }

    // Fallback to an empty list, but the builder will handle the "No Image" case
    return [''];
  }

  void _onScroll() {
    // threshold calculation: expandedHeight (270) - toolbarHeight (56) - status bar (~40) = ~170
    if (_scrollController.hasClients && _scrollController.offset > 230) {
      if (!_isScrolled) {
        setState(() {
          _isScrolled = true;
        });
      }
    } else {
      if (_isScrolled) {
        setState(() {
          _isScrolled = false;
        });
      }
    }
  }

  @override
  void dispose() {
    CartManager.instance.removeListener(_onCartChanged);
    FlashItemsCache.instance.removeListener(_onFlashCacheChanged);
    _hoursRefreshTimer?.cancel();
    ShopOrderStateCache.instance.removeListener(_orderStateListener);
    _instructionsController.dispose();
    _instructionsFocusNode.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_isLoading) {
      return _buildSkeleton(context);
    }

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: _isScrolled
          ? SystemUiOverlayStyle.dark
          : SystemUiOverlayStyle.light,
      child: Scaffold(
        backgroundColor: Colors.white,
        body: Stack(
          children: [
            CustomScrollView(
              controller: _scrollController,
              physics: const BouncingScrollPhysics(),
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              slivers: [
                SliverAppBar(
                  expandedHeight: 270.0,
                  pinned: false,
                  stretch: true,
                  backgroundColor: Colors.transparent,
                  elevation: 0,
                  automaticallyImplyLeading: false,
                  flexibleSpace: FlexibleSpaceBar(
                    stretchModes: const [StretchMode.zoomBackground],
                    background: Stack(
                      fit: StackFit.expand,
                      children: [
                        (() {
                          final img = _galleryImages.isNotEmpty
                              ? _galleryImages.first.trim()
                              : '';
                          return GestureDetector(
                            onTap: img.isEmpty ? null : () {
                                Navigator.push(
                                  context,
                                  PageRouteBuilder(
                                    opaque: false,
                                    barrierDismissible: true,
                                    pageBuilder: (context, _, _) =>
                                        FullScreenImageViewer(
                                          imageUrls: [img],
                                          initialIndex: 0,
                                          heroTagPrefix: 'menu_${widget.id}_',
                                        ),
                                  ),
                                );
                            },
                            child: (() {
                              if (img.isEmpty) {
                                return MenuImagePlaceholder(title: widget.title);
                              }
                              return CachedNetworkImage(
                                imageUrl: img,
                                fit: BoxFit.cover,
                                placeholder: (context, url) => const ImageSkeletonLoader(),
                                errorWidget: (context, url, error) =>
                                    MenuImagePlaceholder(title: widget.title),
                              );
                            })(),
                          );
                        })(),
                        // Gradient Overlay for visibility when not scrolled
                        Positioned(
                          top: 0,
                          left: 0,
                          right: 0,
                          height: 120,
                          child: Container(
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                begin: Alignment.topCenter,
                                end: Alignment.bottomCenter,
                                colors: [
                                  Colors.black.withValues(alpha: 0.4),
                                  Colors.transparent,
                                ],
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  bottom: PreferredSize(
                    preferredSize: const Size.fromHeight(20),
                    child: Container(
                      height: 20,
                      decoration: const BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.only(
                          topLeft: Radius.circular(24),
                          topRight: Radius.circular(24),
                        ),
                      ),
                    ),
                  ),
                ),
                SliverToBoxAdapter(
                  child: Container(
                    color: Colors.white,
                    padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (_orderAvailability != null &&
                            _orderAvailability!.isBlocked)
                          MenuItemOrderBanner(
                            message: _orderAvailability!
                                .menuItemBannerText(context),
                            reason: _orderAvailability!.reason,
                          ),
                        if (_isLiveFlash)
                          FlashMenuDetailBanner(
                            endsAt: _resolvedFlashEndsAt,
                            onExpired: _onFlashExpired,
                          ),
                        const SizedBox(height: 0),
                        // Title
                        Text(
                          _currentFood?.name ?? widget.title,
                          style: AppFonts.poppins(
                            fontSize: 20,
                            fontWeight: FontWeight.bold,
                            color: Colors.black,
                          ),
                        ),
                        const SizedBox(height: 12),

                        // Description
                        if ((_currentFood?.description ?? widget.description)
                            .trim()
                            .isNotEmpty) ...[
                          Text(
                            _currentFood?.description ?? widget.description,
                            style: AppFonts.poppins(
                              fontSize: 13,
                              color: Colors.grey[600],
                              height: 1.5,
                            ),
                          ),
                          const SizedBox(height: 16),
                        ],

                        // Price
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.baseline,
                          textBaseline: TextBaseline.alphabetic,
                          children: [
                            GradientText(
                              (() {
                                if (widget.displayPrice != null &&
                                    _selectedVariantByGroup.isEmpty) {
                                  return widget.displayPrice!;
                                }
                                final price = _computeUnitPrice();
                                return price
                                    .toStringAsFixed(0)
                                    .toFormattedPrice(
                                      currency:
                                          _currentFood?.currency ??
                                          widget.currency,
                                    );
                              })(),
                              style: AppFonts.poppins(
                                fontSize: _isLiveFlash ? 18 : 16,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                            if (_isLiveFlash) ...[
                              if (_currentFood?.originalPrice != null &&
                                  _currentFood!.originalPrice! >
                                      _computeUnitPrice()) ...[
                                const SizedBox(width: 8),
                                Text(
                                  _currentFood!.originalPrice!
                                      .toStringAsFixed(0)
                                      .toFormattedPrice(
                                        currency:
                                            _currentFood?.currency ??
                                            widget.currency,
                                      ),
                                  style: AppFonts.poppins(
                                    fontSize: 13,
                                    color: Colors.grey[500],
                                    decoration: TextDecoration.lineThrough,
                                  ),
                                ),
                              ] else ...[
                                const SizedBox(width: 8),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                    vertical: 2,
                                  ),
                                  decoration: BoxDecoration(
                                    gradient: LinearGradient(
                                      colors: [
                                        AppColors.primary.withValues(alpha: 0.12),
                                        AppColors.secondary.withValues(alpha: 0.14),
                                      ],
                                    ),
                                    borderRadius: BorderRadius.circular(5),
                                    border: Border.all(
                                      color: AppColors.secondary
                                          .withValues(alpha: 0.35),
                                      width: 0.8,
                                    ),
                                  ),
                                  child: GradientText(
                                    context.tr('home.flash_price_tag'),
                                    gradient: AppColors.primaryGradient,
                                    style: AppFonts.poppins(
                                      fontSize: 10,
                                      fontWeight: FontWeight.w700,
                                      height: 1.15,
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ],
                        ),
                        const SizedBox(height: 12),

                        // Rating
                        Row(
                          children: [
                            Flexible(
                              child: Text(
                                _currentFood?.shopName ?? widget.restaurantName,
                                style: AppFonts.poppins(
                                  fontSize: 14,
                                  color: Colors.grey[600],
                                ),
                                overflow: TextOverflow.ellipsis,
                                maxLines: 1,
                              ),
                            ),
                            if (widget.rating > 0) ...[
                              const SizedBox(width: 8),
                              const Icon(
                                Icons.circle,
                                size: 4,
                                color: Colors.grey,
                              ),
                              const SizedBox(width: 8),
                              Text(
                                '${widget.rating}',
                                style: AppFonts.poppins(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w600,
                                  color: Colors.black,
                                ),
                              ),
                              const Icon(
                                Icons.star_rounded,
                                color: Colors.amber,
                                size: 18,
                              ),
                              const SizedBox(width: 4),
                              Text(
                                '(${widget.reviewCount} Reviews)',
                                style: AppFonts.poppins(
                                  fontSize: 14,
                                  color: Colors.grey[600],
                                ),
                              ),
                            ],
                          ],
                        ),
                        const SizedBox(height: 24),



                        // Variants
                        if (_currentFood != null &&
                            _currentFood!.variants.isNotEmpty) ...[
                          Text(
                            context.tr('menu.variants'),
                            style: AppFonts.poppins(
                              fontSize: 17,
                              fontWeight: FontWeight.bold,
                              color: Colors.black,
                            ),
                          ),
                          const SizedBox(height: 16),
                          ..._buildVariantSections(_currentFood!.variants),
                          const SizedBox(height: 32),
                        ],

                        // Option Groups
                        if (_currentFood != null &&
                            _currentFood!.optionGroups.isNotEmpty) ...[
                          Text(
                            context.tr('menu.add_on'),
                            style: AppFonts.poppins(
                              fontSize: 17,
                              fontWeight: FontWeight.bold,
                              color: Colors.black,
                            ),
                          ),
                          const SizedBox(height: 16),
                          ..._currentFood!.optionGroups.map((group) {
                            final showGroupTitle = group.name.trim().isNotEmpty;
                            return Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                if (showGroupTitle) ...[
                                  Text(
                                    group.name,
                                    style: AppFonts.poppins(
                                      fontSize: 14,
                                      fontWeight: FontWeight.w600,
                                      color: Colors.grey[800],
                                    ),
                                  ),
                                  const SizedBox(height: 8),
                                ],
                                ...group.options.map((option) {
                                  final isSelected =
                                      _selectedOptions[group.id]?.contains(
                                        option.id,
                                      ) ??
                                      false;
                                  final maxSelection = group.maxSelection;
                                  final atMaxSelection = maxSelection != null &&
                                      !isSelected &&
                                      (_selectedOptions[group.id]?.length ??
                                              0) >=
                                          maxSelection;
                                  return _buildSelectionItem(
                                    title: option.name,
                                    price: option.price == 0
                                        ? context.tr('common.free')
                                        : '+ ${option.price.toStringAsFixed(0)} ${_currentFood?.currency ?? widget.currency}',
                                    isSelected: isSelected,
                                    isRadio: false,
                                    onChanged: atMaxSelection
                                        ? (_) {
                                            ScaffoldMessenger.of(context)
                                                .showSnackBar(
                                              SnackBar(
                                                content: Text(
                                                  context.trArgs(
                                                    'menu.max_addon_reached',
                                                    {
                                                      'max': maxSelection
                                                          .toString(),
                                                      'group': group.name
                                                              .trim()
                                                              .isNotEmpty
                                                          ? group.name
                                                          : context.tr(
                                                              'menu.add_on',
                                                            ),
                                                    },
                                                  ),
                                                ),
                                              ),
                                            );
                                          }
                                        : (value) {
                                            setState(() {
                                              final current = Set<int>.from(
                                                _selectedOptions[group.id] ??
                                                    const {},
                                              );
                                              if (value == true) {
                                                current.add(option.id);
                                              } else {
                                                current.remove(option.id);
                                              }
                                              _selectedOptions[group.id] =
                                                  current;
                                              _syncWithCart();
                                            });
                                          },
                                  );
                                }),
                                const SizedBox(height: 20),
                              ],
                            );
                          }),
                        ],
                        const SizedBox(height: 20),

                        // Special Instructions
                        Text(
                          context.tr('menu.special_instructions'),
                          style: AppFonts.poppins(
                            fontSize: 17,
                            fontWeight: FontWeight.bold,
                            color: Colors.black,
                          ),
                        ),
                        const SizedBox(height: 12),
                        TextField(
                          controller: _instructionsController,
                          focusNode: _instructionsFocusNode,
                          minLines: 2,
                          maxLines: 4,
                          maxLength: 200,
                          maxLengthEnforcement: MaxLengthEnforcement.enforced,
                          textInputAction: TextInputAction.newline,
                          keyboardType: TextInputType.multiline,
                          onTapOutside: (_) => _instructionsFocusNode.unfocus(),
                          scrollPadding: const EdgeInsets.only(bottom: 140),
                          decoration: InputDecoration(
                            filled: true,
                            fillColor: const Color(0xFFEAEFF5),
                            hintText: context.tr('menu.special_instructions_hint'),
                            hintStyle: AppFonts.poppins(
                              color: Colors.grey[500],
                              fontSize: 14,
                            ),
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 16,
                              vertical: 12,
                            ),
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(16),
                              borderSide: BorderSide.none,
                            ),
                            enabledBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(16),
                              borderSide: BorderSide.none,
                            ),
                            focusedBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(16),
                              borderSide: BorderSide.none,
                            ),
                            counterText: '',
                          ),
                          style: AppFonts.poppins(
                            fontSize: 14,
                            height: 1.4,
                          ),
                        ),
                        const SizedBox(height: 8),
                        Align(
                          alignment: Alignment.centerRight,
                          child: Text(
                            '${_instructionsController.text.length}/200',
                            style: AppFonts.poppins(
                              color: Colors.grey[500],
                              fontSize: 12,
                            ),
                          ),
                        ),
                        const SizedBox(height: 32),

                        // Recommended Section
                        if (_recommendedItems.isNotEmpty) ...[
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Text(
                                context.tr('menu.recommended_with'),
                                style: AppFonts.poppins(
                                  fontSize: 17,
                                  fontWeight: FontWeight.bold,
                                  color: Colors.black,
                                ),
                              ),
                              ViewAllIconButton(
                                onPressed: () {
                                  // Action for view all recommended
                                },
                              ),
                            ],
                          ),
                          const SizedBox(height: 12),
                          SizedBox(
                            height: 230,
                            child: ListView.separated(
                              scrollDirection: Axis.horizontal,
                              itemCount: _recommendedItems.length,
                              padding: EdgeInsets.zero,
                              separatorBuilder: (context, index) =>
                                  const SizedBox(width: 16),
                              itemBuilder: (context, index) {
                                final item = _recommendedItems[index];
                                return _buildRecommendedItem(
                                  item['title']!,
                                  double.tryParse(item['price'] ?? '0') ?? 0.0,
                                  item['imageUrl']!,
                                );
                              },
                            ),
                          ),
                          const SizedBox(height: 32),
                        ],

                        // Review Section
                        if (_reviews.isNotEmpty) ...[
                          _buildReviewSection(),
                          const SizedBox(height: 80),
                        ],
                      ],
                    ),
                  ),
                ),
              ],
            ),
            // Custom Toolbar
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 300),
                padding: EdgeInsets.only(
                  top: MediaQuery.of(context).padding.top,
                ),
                height: kToolbarHeight + MediaQuery.of(context).padding.top,
                decoration: BoxDecoration(
                  color: _isScrolled ? Colors.white : Colors.transparent,
                  border: Border(
                    bottom: BorderSide(
                      color: _isScrolled
                          ? Colors.black.withValues(alpha: 0.05)
                          : Colors.transparent,
                      width: 1,
                    ),
                  ),
                ),
                child: Row(
                  children: [
                    const SizedBox(width: 16),
                    _buildCircleIconButton(
                      icon: PhosphorIcons.arrowLeft,
                      onPressed: () => Navigator.pop(context),
                      isScrolled: _isScrolled,
                    ),
                    const SizedBox(width: 16),
                    Expanded(
                      child: AnimatedOpacity(
                        duration: const Duration(milliseconds: 300),
                        opacity: _isScrolled ? 1.0 : 0.0,
                        child: Text(
                          _currentFood?.name ?? widget.title,
                          style: AppFonts.poppins(
                            color: Colors.black,
                            fontSize: 18,
                            fontWeight: FontWeight.w600,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ),
                    Builder(
                      builder: (buttonContext) => _buildCircleIconButton(
                        icon: PhosphorIcons.shareNetwork,
                        onPressed: () => _shareDish(buttonContext),
                        isScrolled: _isScrolled,
                      ),
                    ),
                    const SizedBox(width: 12),
                    _buildCircleIconButton(
                      icon: _isFavorite
                          ? PhosphorIcons.heartFill
                          : PhosphorIcons.heart,
                      onPressed: () async {
                        final messenger = ScaffoldMessenger.of(context);
                        if (!await GuestAuthGuard.requireAccount(context)) {
                          return;
                        }
                        if (!mounted) return;
                        if (_isTogglingFavorite) return;
                        _isTogglingFavorite = true;

                        setState(() {
                          _isFavorite = !_isFavorite;
                        });
                        final savedNow = _isFavorite;
                        try {
                          await RestaurantRepository.instance
                              .toggleMenuFavorite(
                                int.tryParse(widget.id) ?? 0,
                                _isFavorite,
                              );
                          if (context.mounted) {
                            AppDialog.showToast(
                              context,
                              context.tr(savedNow
                                  ? 'wishlist.saved'
                                  : 'wishlist.removed'),
                              actionLabel: savedNow
                                  ? context.tr('wishlist.view_action')
                                  : null,
                              onAction: savedNow
                                  ? () => WishlistPage.open(
                                        context,
                                        initialTab: WishlistPage.tabMenuItems,
                                      )
                                  : null,
                            );
                          }
                        } catch (e) {
                          // Rollback on error
                          if (!context.mounted) return;
                          setState(() => _isFavorite = !_isFavorite);
                          messenger.showSnackBar(
                            SnackBar(
                              content: Text(
                                context.tr('common.favorite_failed'),
                              ),
                              backgroundColor: Colors.red,
                            ),
                          );
                        } finally {
                          _isTogglingFavorite = false;
                        }
                      },
                      isScrolled: _isScrolled,
                      iconColorOverride: _isFavorite ? AppColors.primary : null,
                    ),
                    const SizedBox(width: 16),
                  ],
                ),
              ),
            ),
          ],
        ),
        bottomNavigationBar: Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
          decoration: BoxDecoration(
            color: Colors.white,
            border: Border(
              top: BorderSide(
                color: Colors.black.withValues(alpha: 0.05),
                width: 1,
              ),
            ),
          ),
          child: SafeArea(
            child: Row(
              children: [
                // Quantity Selector
                Container(
                  height: 56, // Fixed height
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  decoration: BoxDecoration(
                    color: const Color(0xFFF1F5F9),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Row(
                    children: [
                      const SizedBox(width: 4),
                      _buildQtyButton(
                        icon: Icons.remove,
                        onPressed: () {
                          if (_quantity > 1) {
                            setState(() => _quantity--);
                          }
                        },
                      ),
                      Container(
                        constraints: const BoxConstraints(
                          minWidth: 40,
                        ), // Increased spacing
                        alignment: Alignment.center,
                        child: Text(
                          '$_quantity',
                          style: AppFonts.poppins(
                            fontSize: 16,
                            fontWeight: FontWeight.bold,
                            color: Colors.black,
                          ),
                        ),
                      ),
                      _buildQtyButton(
                        icon: Icons.add,
                        onPressed: () {
                          setState(() => _quantity++);
                        },
                      ),
                      const SizedBox(width: 4),
                    ],
                  ),
                ),
                const SizedBox(width: 16),
                // Add to Cart / Save Changes Button
                Expanded(
                  child: Container(
                    decoration: BoxDecoration(
                      gradient: _orderBlocked ? null : AppColors.primaryGradient,
                      color: _orderBlocked ? const Color(0xFFB0B8C4) : null,
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Material(
                      color: Colors.transparent,
                      borderRadius: BorderRadius.circular(20),
                      child: InkWell(
                        onTap: (_isAddingToCart || _orderBlocked)
                            ? null
                            : () async {
                                FocusScope.of(context).unfocus();
                                if (_currentFood == null && widget.price == 0) {
                                  return; // Basic validation
                                }

                                final missingGroup =
                                    _missingRequiredOptionGroupName();
                                if (missingGroup != null) {
                                  if (!context.mounted) return;
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(
                                      content: Text(
                                        context.trArgs(
                                          'menu.required_addon',
                                          {'group': missingGroup},
                                        ),
                                        style: AppFonts.poppins(),
                                      ),
                                      backgroundColor: Colors.redAccent,
                                    ),
                                  );
                                  return;
                                }

                                bool operationCompleted = false;

                                // Only show loading if it takes longer than 500ms
                                Future.delayed(
                                  const Duration(milliseconds: 500),
                                  () {
                                    if (!operationCompleted && mounted) {
                                      setState(() => _isAddingToCart = true);
                                    }
                                  },
                                );

                                final menuItemId = int.tryParse(widget.id);
                                final shopIdStr =
                                    (_currentFood?.shopId != null &&
                                        _currentFood!.shopId! > 0)
                                    ? _currentFood!.shopId!.toString()
                                    : (widget.restaurantId.trim().isNotEmpty
                                          ? widget.restaurantId
                                          : '0');
                                final shopId = int.tryParse(shopIdStr);

                                if (menuItemId != null &&
                                    shopId != null &&
                                    shopId > 0) {
                                  final allOptionIds = <int>[];
                                  for (final ids in _selectedOptions.values) {
                                    allOptionIds.addAll(ids);
                                  }

                                  try {
                                    await CartManager.instance.invalidateCache();
                                    await CartManager.instance.syncWithApi();

                                    CartDto? result;
                                    if (widget.cartItemId != null) {
                                      final names = _combinedVariantNames();

                                      // Update existing item
                                      result = await CartManager.instance
                                          .updateItemQuantity(
                                            widget.restaurantName,
                                            widget.cartItemId!,
                                            _quantity,
                                            variantId: _primaryVariantId,
                                            additionalVariantIds:
                                                _additionalVariantIds,
                                            variantName: names.en,
                                            variantNameMm: names.mm,
                                            optionIds: allOptionIds.isNotEmpty
                                                ? allOptionIds
                                                : null,
                                            specialInstructions:
                                                _instructionsController.text
                                                    .trim()
                                                    .isEmpty
                                                ? null
                                                : _instructionsController.text
                                                      .trim(),
                                          );
                                    } else {
                                      final food = _currentFood;
                                      final names = _combinedVariantNames();

                                      result = await CartManager.instance.addMenuItem(
                                        request: AddToCartRequest(
                                          menuItemId: menuItemId,
                                          quantity: _quantity,
                                          shopId: shopId,
                                          variantId: _primaryVariantId,
                                          additionalVariantIds:
                                              _additionalVariantIds.isEmpty
                                                  ? null
                                                  : _additionalVariantIds,
                                          specialInstructions:
                                              _instructionsController.text
                                                  .trim()
                                                  .isEmpty
                                              ? null
                                              : _instructionsController.text
                                                    .trim(),
                                          optionIds: allOptionIds.isNotEmpty
                                              ? allOptionIds
                                              : null,
                                        ),
                                        unitPrice: _computeUnitPrice(),
                                        itemNameEn:
                                            food?.nameEn ?? food?.name ?? widget.title,
                                        itemNameMm: food?.nameMm,
                                        itemNameTh: food?.nameTh,
                                        shopNameEn: food?.shopNameEn ??
                                            food?.shopName ??
                                            widget.restaurantName,
                                        shopNameMm: food?.shopNameMm,
                                        shopNameTh: food?.shopNameTh,
                                        imageUrl: food?.imageUrl,
                                        currency: food?.currency ?? widget.currency,
                                        variantNameEn: names.en,
                                        variantNameMm: names.mm,
                                        optionNames: _selectedOptionNames(),
                                      );
                                    }

                                    if (result != null) {
                                      // Sync local state instantly without another network request
                                      CartManager.instance.updateCartFromDto(
                                        result,
                                      );

                                      // Also trigger a background sync just to be safe, but don't await it
                                      CartManager.instance
                                          .invalidateCache()
                                          .then((_) {
                                            CartManager.instance.syncWithApi();
                                          });

                                      if (mounted) {
                                        operationCompleted = true;
                                        setState(() => _isAddingToCart = false);
                                        if (!context.mounted) return;
                                        // Pop immediately for snappy feel
                                        // (or redirect via onItemAdded).
                                        _afterAddToCart();
                                      }
                                      return;
                                    }

                                    // Fallback if result is null (shouldn't happen on success)
                                    await CartManager.instance
                                        .invalidateCache();
                                    await CartManager.instance.syncWithApi();
                                    if (mounted) {
                                      operationCompleted = true;
                                      setState(() {
                                        _isAddingToCart = false;
                                      });
                                      if (!context.mounted) return;
                                      _afterAddToCart();
                                    }
                                  } on DioException catch (e) {
                                    if (!context.mounted) return;
                                    setState(() => _isAddingToCart = false);

                                    final snackbar = SnackBar(
                                      content: Text(
                                        context.trArgs(
                                          'menu.failed_add_cart',
                                          {'error': dioErrorMessage(e)},
                                        ),
                                      ),
                                      backgroundColor: Colors.red,
                                    );
                                    ScaffoldMessenger.of(context).showSnackBar(snackbar);
                                  } catch (e) {
                                    if (mounted) {
                                      setState(() {
                                        _isAddingToCart = false;
                                      });

                                      if (!context.mounted) return;
                                      ScaffoldMessenger.of(
                                        context,
                                      ).showSnackBar(
                                        SnackBar(
                                          content: Text(
                                            context.trArgs(
                                              'menu.failed_add_cart',
                                              {'error': dioErrorMessage(e)},
                                            ),
                                          ),
                                          backgroundColor: Colors.red,
                                        ),
                                      );
                                    }
                                  }
                                } else {
                                  if (mounted) {
                                    setState(() => _isAddingToCart = false);
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      SnackBar(
                                        content: Text(
                                          context.tr('menu.invalid_item_shop'),
                                        ),
                                        backgroundColor: Colors.red,
                                      ),
                                    );
                                  }
                                }
                              },
                        borderRadius: BorderRadius.circular(20),
                        splashColor: Colors.white.withValues(alpha: 0.2),
                        highlightColor: Colors.transparent,
                        child: Container(
                          height: 56, // Fixed height to match qty selector
                          decoration: const BoxDecoration(
                            color: Colors.transparent,
                          ),
                          child: _isAddingToCart
                              ? const Center(
                                  child: CustomLoadingIndicator(
                                    size: 24,
                                    color: Colors.white,
                                  ),
                                )
                              : _orderBlocked
                              ? Center(
                                  child: Text(
                                    context.tr('order.add_to_cart_unavailable'),
                                    style: AppFonts.poppins(
                                      color: Colors.white,
                                      fontSize: 15,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                )
                              : Row(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    const Icon(
                                      Icons.shopping_cart_outlined,
                                      color: Colors.white,
                                      size: 20,
                                    ),
                                    const SizedBox(width: 12),
                                    Text(
                                      (() {
                                        final total =
                                            _computeUnitPrice() * _quantity;
                                        return total
                                            .toStringAsFixed(0)
                                            .toFormattedPrice(
                                              currency:
                                                  _currentFood?.currency ??
                                                  widget.currency,
                                            );
                                      })(),
                                      style: AppFonts.poppins(
                                        fontSize: 16,
                                        fontWeight: FontWeight.bold,
                                        color: Colors.white,
                                      ),
                                    ),
                                  ],
                                ),
                        ),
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
  }

  Widget _buildCircleIconButton({
    required IconData icon,
    required VoidCallback onPressed,
    required bool isScrolled,
    Color? iconColorOverride,
  }) {
    // When scrolled (white app bar), icon is black, bg is transparent or light grey?
    // User request: "fade to white ... back button color change to opposite" (White on Image -> Black on White Bar)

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

  List<Widget> _buildVariantSections(List<MenuItemVariantDto> variants) {
    final sections = <int, List<MenuItemVariantDto>>{};
    final sectionOrder = <int>[];
    final sectionNames = <int, String>{};

    for (final variant in variants.where((v) => v.isAvailable)) {
      final groupKey = variant.variantGroupId ?? 0;
      sections.putIfAbsent(groupKey, () => []).add(variant);
      if (!sectionOrder.contains(groupKey)) {
        sectionOrder.add(groupKey);
        final groupName = variant.variantGroupName?.trim();
        if (groupName != null && groupName.isNotEmpty) {
          sectionNames[groupKey] = groupName;
        }
      }
    }

    final widgets = <Widget>[];
    for (final groupKey in sectionOrder) {
      final groupVariants = sections[groupKey] ?? [];
      final groupName = sectionNames[groupKey];
      if (groupName != null && groupName.isNotEmpty) {
        widgets.addAll([
          Text(
            groupName,
            style: AppFonts.poppins(
              fontSize: 14,
              fontWeight: FontWeight.w600,
              color: Colors.grey[800],
            ),
          ),
          const SizedBox(height: 8),
        ]);
      }

      for (final variant in groupVariants) {
        widgets.add(
          _buildSelectionItem(
            title: variant.name,
            price: variant.price == 0
                ? context.tr('common.free')
                : variant.price
                    .toStringAsFixed(0)
                    .toFormattedPrice(currency: _currentFood!.currency),
            isSelected: _selectedVariantByGroup[groupKey] == variant.id,
            isRadio: true,
            onChanged: (_) {
              setState(() {
                if (_selectedVariantByGroup[groupKey] == variant.id) {
                  _selectedVariantByGroup.remove(groupKey);
                } else {
                  _selectedVariantByGroup[groupKey] = variant.id;
                }
                _syncWithCart();
              });
            },
          ),
        );
      }
      widgets.add(const SizedBox(height: 12));
    }

    return widgets;
  }

  Widget _buildSelectionItem({
    required String title,
    required String price,
    required bool isSelected,
    required bool isRadio,
    required ValueChanged<bool?> onChanged,
  }) {
    return GestureDetector(
      onTap: () => onChanged(!isSelected),
      behavior: HitTestBehavior.opaque,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: Row(
          children: [
            // Custom Radio/Checkbox
            Container(
              height: 20,
              width: 20,
              decoration: BoxDecoration(
                color: isSelected && !isRadio
                    ? AppColors.primary
                    : Colors.transparent,
                shape: isRadio ? BoxShape.circle : BoxShape.rectangle,
                borderRadius: isRadio ? null : BorderRadius.circular(6),
                border: Border.all(
                  color: isSelected
                      ? AppColors.primary
                      : const Color(0xFF94A3B8),
                  width: 1.5,
                ),
              ),
              child: isSelected
                  ? Center(
                      child: isRadio
                          ? Container(
                              width: 10,
                              height: 10,
                              decoration: BoxDecoration(
                                gradient: AppColors.primaryGradient,
                                shape: BoxShape.circle,
                              ),
                            )
                          : const Icon(
                              Icons.check,
                              color: Colors.white,
                              size: 16,
                            ),
                    )
                  : null,
            ),
            const SizedBox(width: 13),
            Expanded(
              child: Text(
                title,
                style: AppFonts.poppins(
                  fontSize: 15,
                  color: Colors.grey[600],
                  height: 1.0,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            const SizedBox(width: 8),
            GradientText(
              price,
              style: AppFonts.poppins(
                fontSize: 15,
                fontWeight: FontWeight.w600,
                height: 1.0,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildRecommendedItem(String title, double price, String imageUrl) {
    return GestureDetector(
      onTap: () {
        Navigator.push(
          context,
          MaterialPageRoute(
            builder: (context) => MenuDetailPage(
              id: '0', // Fallback for recommended items as they are mock
              restaurantId: widget.restaurantId,
              title: title,
              price: price,
              imagePath: imageUrl,
              description:
                  context.tr('menu.default_description'),
            ),
          ),
        );
      },
      child: SizedBox(
        width: 150,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Stack(
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(20),
                  child: CachedNetworkImage(memCacheWidth: 450, 
                    imageUrl: imageUrl,
                    height: 150,
                    width: 150,
                    fit: BoxFit.cover,
                    placeholder: (context, url) => const ImageSkeletonLoader(width: 150, height: 150),
                    errorWidget: (context, url, error) =>
                        MenuImagePlaceholder(title: title),
                  ),
                ),
                Positioned(
                  bottom: 8,
                  right: 8,
                  child: Container(
                    width: 32,
                    height: 32,
                    decoration: BoxDecoration(
                      gradient: AppColors.primaryGradient,
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(Icons.add, color: Colors.white, size: 20),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              title,
              style: AppFonts.poppins(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: Colors.black87,
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            GradientText(
              price.toStringAsFixed(0),
              style: AppFonts.poppins(
                fontSize: 13,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildQtyButton({
    required IconData icon,
    required VoidCallback onPressed,
  }) {
    return Container(
      width: 32,
      height: 32,
      margin: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(8),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.02),
            blurRadius: 2,
            offset: const Offset(0, 1),
          ),
        ],
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: onPressed,
          child: Icon(icon, size: 16, color: Colors.black),
        ),
      ),
    );
  }

  Widget _buildReviewSection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Expanded(
              child: Text(
                context.trArgs('menu.customer_reviews', {'count': '11.4K'}),
                style: AppFonts.poppins(
                  fontSize: 17,
                  fontWeight: FontWeight.bold,
                  color: Colors.black,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            ViewAllIconButton(
              onPressed: () {
                // Action for view all reviews
              },
            ),
          ],
        ),
        const SizedBox(height: 16),
        ListView.separated(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          padding: EdgeInsets.zero,
          itemCount: _reviews.length,
          separatorBuilder: (context, index) => const SizedBox(height: 16),
          itemBuilder: (context, index) {
            final review = _reviews[index];
            return ReviewCard(
              userName: review['userName'],
              userAvatar: review['userAvatar'],
              rating: review['rating'] as int,
              comment: review['comment'],
              tags: (review['tags'] as List).map((t) => t.toString()).toList(),
              date: review['date'],
              image: review['image'],
            );
          },
        ),
      ],
    );
  }


  // --- Skeleton Loading View ---
  Widget _buildSkeleton(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.white,
      body: Stack(
        children: [
          CustomScrollView(
            physics: const NeverScrollableScrollPhysics(),
            slivers: [
              SliverAppBar(
                expandedHeight: 270.0,
                pinned: false,
                backgroundColor: Colors.transparent,
                flexibleSpace: FlexibleSpaceBar(
                  background: const ImageSkeletonLoader(),
                ),
                bottom: PreferredSize(
                  preferredSize: const Size.fromHeight(20),
                  child: Container(
                    height: 20,
                    decoration: const BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.only(
                        topLeft: Radius.circular(24),
                        topRight: Radius.circular(24),
                      ),
                    ),
                  ),
                ),
              ),
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // Title skeleton
                      _shimmerBox(width: 200, height: 24, radius: 8),
                      const SizedBox(height: 12),
                      // Description skeleton
                      _shimmerBox(
                        width: double.infinity,
                        height: 14,
                        radius: 4,
                      ),
                      const SizedBox(height: 8),
                      _shimmerBox(
                        width: double.infinity,
                        height: 14,
                        radius: 4,
                      ),
                      const SizedBox(height: 8),
                      _shimmerBox(width: 150, height: 14, radius: 4),
                      const SizedBox(height: 16),
                      // Price skeleton
                      _shimmerBox(width: 80, height: 20, radius: 6),
                      const SizedBox(height: 12),
                      // Rating skeleton
                      Row(
                        children: [
                          _shimmerBox(width: 60, height: 14, radius: 4),
                          const SizedBox(width: 8),
                          const Icon(
                            Icons.circle,
                            size: 4,
                            color: Color(0xFFF1F5F9),
                          ),
                          const SizedBox(width: 8),
                          _shimmerBox(width: 30, height: 14, radius: 4),
                          const SizedBox(width: 4),
                          const Icon(
                            Icons.star_rounded,
                            color: Color(0xFFF1F5F9),
                            size: 18,
                          ),
                          const SizedBox(width: 4),
                          _shimmerBox(width: 100, height: 14, radius: 4),
                        ],
                      ),
                      const SizedBox(height: 24),
                      // Tags skeleton
                      Row(
                        children: [
                          _shimmerBox(width: 100, height: 32, radius: 20),
                          const SizedBox(width: 12),
                          _shimmerBox(width: 80, height: 32, radius: 20),
                        ],
                      ),
                      const SizedBox(height: 32),
                      // Add-ons header skeleton
                      _shimmerBox(width: 100, height: 18, radius: 6),
                      const SizedBox(height: 16),
                      // Add-on item skeletons
                      for (int i = 0; i < 3; i++) ...[
                        Row(
                          children: [
                            _shimmerBox(width: 20, height: 20, radius: 6),
                            const SizedBox(width: 13),
                            _shimmerBox(width: 120, height: 14, radius: 4),
                            const Spacer(),
                            _shimmerBox(width: 60, height: 14, radius: 4),
                          ],
                        ),
                        const SizedBox(height: 16),
                      ],
                    ],
                  ),
                ),
              ),
            ],
          ),
          // App bar buttons skeleton
          Positioned(
            top: MediaQuery.of(context).padding.top,
            left: 0,
            right: 0,
            height: kToolbarHeight,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Row(
                children: [
                  _shimmerBox(width: 38, height: 38, radius: 19),
                  const Spacer(),
                  _shimmerBox(width: 38, height: 38, radius: 19),
                  const SizedBox(width: 12),
                  _shimmerBox(width: 38, height: 38, radius: 19),
                ],
              ),
            ),
          ),
        ],
      ),
      bottomNavigationBar: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
        decoration: BoxDecoration(
          color: Colors.white,
          border: Border(
            top: BorderSide(
              color: Colors.black.withValues(alpha: 0.05),
              width: 1,
            ),
          ),
        ),
        child: SafeArea(
          child: Row(
            children: [
              _shimmerBox(width: 120, height: 56, radius: 20),
              const SizedBox(width: 16),
              Expanded(
                child: _shimmerBox(
                  width: double.infinity,
                  height: 56,
                  radius: 20,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _shimmerBox({
    required double width,
    required double height,
    double radius = 8,
  }) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: ImageSkeletonLoader(width: width, height: height),
    );
  }
}
