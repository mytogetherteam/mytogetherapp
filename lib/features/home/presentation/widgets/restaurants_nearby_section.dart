import 'package:flutter/material.dart';
import 'package:mytogetherapp/core/localization/app_translations.dart';
import 'package:mytogetherapp/core/theme/app_fonts.dart';
import 'restaurant_card.dart';
import 'image_skeleton_loader.dart';
import 'view_all_icon_button.dart';
import 'restaurant_ordering_filter_chips.dart';
import '../screens/restaurant_detail_page.dart';
import '../screens/restaurant_nearby_list_page.dart';
import '../../data/repositories/restaurant_repository.dart';
import '../../data/shop_order_state_cache.dart';
import '../../data/restaurant_data.dart' show Restaurant;
import '../../../../features/auth/data/repositories/user_location_repository.dart';
import '../../../../core/location/location_refresh_mixin.dart';

class RestaurantsNearbySection extends StatefulWidget {
  const RestaurantsNearbySection({super.key});

  @override
  State<RestaurantsNearbySection> createState() =>
      _RestaurantsNearbySectionState();
}

class _RestaurantsNearbySectionState extends State<RestaurantsNearbySection>
    with LocationRefreshMixin {
  Future<List<Restaurant>>? _restaurantsFuture;
  final Map<String, bool> _localFavorites = {};
  RestaurantOrderingFilter _filter = RestaurantOrderingFilter.delivery;

  @override
  void initState() {
    super.initState();
    ShopOrderStateCache.instance.addListener(_onShopOrderState);
    _reloadRestaurants();
  }

  void _onShopOrderState() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    ShopOrderStateCache.instance.removeListener(_onShopOrderState);
    super.dispose();
  }

  @override
  void onActiveLocationChanged() {
    _reloadRestaurants();
  }

  void _reloadRestaurants() {
    setState(() {
      _restaurantsFuture = _loadNearbyRestaurants();
    });
  }

  void _selectFilter(RestaurantOrderingFilter value) {
    if (value == _filter) return;
    setState(() => _filter = value);
    _reloadRestaurants();
  }

  Future<List<Restaurant>> _loadNearbyRestaurants() async {
    final deliveryOnly = _filter == RestaurantOrderingFilter.delivery;
    // Shared resolver keeps this in sync with the nearby map page and food
    // search (saved active location → device GPS → default).
    final coords =
        await UserLocationRepository.instance.resolveActiveCoordinates();

    // The server filters Delivery vs Go & Eat before it cuts the page,
    // so the closest restaurant of that kind is in this list.
    return RestaurantRepository.instance
        .getNearbyShops(
          lat: coords.lat,
          lon: coords.lon,
          radius: 5.0,
          size: 30,
          deliveryOnly: deliveryOnly,
          visitOnly: !deliveryOnly,
        )
        .timeout(const Duration(seconds: 10));
  }

  Future<void> _toggleFavorite(Restaurant restaurant) async {
    final newStatus =
        !(_localFavorites[restaurant.id] ?? restaurant.isFavorite);
    final messenger = ScaffoldMessenger.of(context);

    setState(() {
      _localFavorites[restaurant.id] = newStatus;
    });

    try {
      await RestaurantRepository.instance.toggleShopFavorite(
        int.tryParse(restaurant.id) ?? 0,
        newStatus,
      );
    } catch (e) {
      if (mounted) {
        setState(() {
          _localFavorites[restaurant.id] = !newStatus;
        });
        messenger.showSnackBar(
          SnackBar(
            content: Text(context.tr('common.favorite_failed')),
            backgroundColor: Colors.red,
          ),
        );
      }
    }
  }

  List<Restaurant> _filtered(List<Restaurant> all) {
    final filtered = _filter == RestaurantOrderingFilter.delivery
        ? RestaurantRepository.filterDeliveryEnabled(all)
        : RestaurantRepository.filterVisitOnly(all);
    return filtered.take(10).toList();
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<List<Restaurant>>(
      future: _restaurantsFuture,
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return _buildSkeleton(context);
        }
        if (snapshot.hasError) {
          return Padding(
            padding: const EdgeInsets.fromLTRB(16, 24, 16, 8),
            child: Text(
              context.tr('home.nearby_load_failed'),
              style: AppFonts.poppins(fontSize: 14, color: Colors.black54),
            ),
          );
        }

        final List<Restaurant> allRestaurants = snapshot.data ?? [];
        final restaurants = _filtered(allRestaurants);

        return Column(
          children: [
            const SizedBox(height: 48),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16.0),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    context.tr('home.restaurants_nearby'),
                    style: AppFonts.poppins(
                      fontWeight: FontWeight.w600,
                      fontSize: 18,
                      color: Colors.black,
                    ),
                  ),
                  ViewAllIconButton(
                    onPressed: () {
                      Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (context) => RestaurantNearbyListPage(
                            visitOnly:
                                _filter == RestaurantOrderingFilter.visitOnly,
                          ),
                        ),
                      );
                    },
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            RestaurantOrderingFilterChips(
              selected: _filter,
              onChanged: _selectFilter,
            ),
            const SizedBox(height: 12),
            if (restaurants.isEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    context.tr(
                      _filter == RestaurantOrderingFilter.delivery
                          ? 'restaurants.empty_delivery'
                          : 'restaurants.empty_visit_only',
                    ),
                    style: AppFonts.poppins(
                      fontSize: 13,
                      color: Colors.grey[600],
                    ),
                  ),
                ),
              )
            else
              SizedBox(
                height: 244,
                child: ListView.builder(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 16.0),
                  itemCount: restaurants.length,
                  itemBuilder: (context, index) {
                    final data = restaurants[index];

                    return RestaurantCard(
                      name: data.name,
                      category: data.category,
                      rating: data.rating,
                      reviewCount: data.reviewCount,
                      distance: data.distance,
                      imagePath: data.imagePath,
                      logoPath: data.logoPath,
                      deliveryTime: data.deliveryTime,
                      deliveryFee: data.deliveryFee,
                      originalDeliveryFee: data.originalDeliveryFee,
                      deliveryEnabled: data.deliveryEnabled,
                      operatingHours: data.operatingHours,
                      status: data.status,
                      shopId: data.id,
                      isVerified: data.isVerified,
                      isFavorite: _localFavorites[data.id] ?? data.isFavorite,
                      onFavoriteToggle: () => _toggleFavorite(data),
                      onTap: () {
                        Navigator.push(
                          context,
                          MaterialPageRoute(
                            builder: (context) => RestaurantDetailPage(
                              id: data.id,
                              name: data.name,
                              category: data.category,
                              rating: data.rating,
                              distance: data.distance,
                              imagePath: data.imagePath,
                              logoPath: data.logoPath,
                              deliveryTime: data.deliveryTime,
                              status: data.status,
                              isFavorite:
                                  _localFavorites[data.id] ?? data.isFavorite,
                            ),
                          ),
                        );
                      },
                    );
                  },
                ),
              ),
            const SizedBox(height: 4),
          ],
        );
      },
    );
  }

  // --- Skeleton: horizontal row of shimmer restaurant cards ---
  Widget _buildSkeleton(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 32),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                context.tr('home.restaurants_nearby'),
                style: AppFonts.poppins(
                  fontWeight: FontWeight.w600,
                  fontSize: 18,
                  color: Colors.black,
                ),
              ),
              ViewAllIconButton(onPressed: () {}),
            ],
          ),
        ),
        const SizedBox(height: 12),
        RestaurantOrderingFilterChips(
          selected: _filter,
          onChanged: _selectFilter,
        ),
        const SizedBox(height: 12),
        SizedBox(
          height: 244,
          child: ListView.builder(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            itemCount: 3,
            itemBuilder: (_, index) => Container(
              width: 190,
              margin: const EdgeInsets.only(right: 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(20),
                    child: const ImageSkeletonLoader(height: 155),
                  ),
                  const SizedBox(height: 10),
                  _shimmerBox(width: 130, height: 14, radius: 6),
                  const SizedBox(height: 6),
                  _shimmerBox(width: 90, height: 12, radius: 6),
                  const SizedBox(height: 6),
                  _shimmerBox(width: 70, height: 12, radius: 6),
                ],
              ),
            ),
          ),
        ),
      ],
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
