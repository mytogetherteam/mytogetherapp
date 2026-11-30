import 'package:dio/dio.dart';
import 'package:dio_cache_interceptor/dio_cache_interceptor.dart';
import 'package:flutter/material.dart';
import 'package:mytogetherapp/core/localization/app_translations.dart';
import 'package:mytogetherapp/core/localization/locale_controller.dart';
import 'package:mytogetherapp/core/location/geo_distance.dart';
import 'package:mytogetherapp/core/location/location_refresh_mixin.dart';
import 'package:mytogetherapp/core/network/api_client.dart';
import 'package:mytogetherapp/core/theme/app_fonts.dart';
import 'package:mytogetherapp/features/auth/data/repositories/user_location_repository.dart';

import 'food_menu_item_card.dart';

/// Live flash drops and flash deals near the current address.
/// Hidden when nothing is live.
class FlashEventsSection extends StatefulWidget {
  final double radiusKm;

  const FlashEventsSection({super.key, this.radiusKm = 5});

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
  final String currency;
  final double? distanceKm;
  final bool isFavorite;

  const _FlashDish({
    required this.id,
    required this.shopId,
    required this.name,
    required this.shopName,
    required this.imageUrl,
    required this.price,
    required this.currency,
    this.originalPrice,
    this.distanceKm,
    this.isFavorite = false,
  });
}

class _FlashEventsSectionState extends State<FlashEventsSection>
    with LocationRefreshMixin {
  Future<List<_FlashDish>>? _future;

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

  Future<List<_FlashDish>> _load() async {
    try {
      final coords =
          await UserLocationRepository.instance.resolveActiveCoordinates();
      final response = await ApiClient().dio.get(
        '${ApiClient.apiPrefix}/user/flash-events',
        queryParameters: {
          'page': 1,
          'size': 10,
          'latitude': coords.lat,
          'longitude': coords.lon,
          'radiusKm': widget.radiusKm,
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
      return _parse(response.data, coords.lat, coords.lon);
    } catch (_) {
      return [];
    }
  }

  List<_FlashDish> _parse(dynamic body, double originLat, double originLon) {
    final raw = body is Map ? body['data'] : null;
    if (raw is! List) return const [];
    final dishes = <_FlashDish>[];
    final seen = <int>{};
    for (final event in raw) {
      if (event is! Map) continue;
      if (event['phase']?.toString() != 'LIVE') continue;
      final items = event['items'];
      if (items is! List) continue;
      for (final item in items) {
        if (item is! Map) continue;
        final id = _asInt(item['id']);
        if (id == null || !seen.add(id)) continue;
        if (item['deliveryEnabled'] == false) continue;
        final shop = item['shop'];
        final shopMap = shop is Map ? shop : null;
        if (shopMap?['deliveryEnabled'] == false) continue;
        final shopId = _asInt(item['shopId']) ?? _asInt(shopMap?['id']);
        if (shopId == null) continue;
        final price = _asDouble(item['price']);
        if (price == null) continue;
        final original = _asDouble(item['originalPrice']);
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
          ),
        );
      }
    }
    return dishes;
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<List<_FlashDish>>(
      future: _future,
      builder: (context, snapshot) {
        final dishes = snapshot.data ?? const <_FlashDish>[];
        if (dishes.isEmpty) return const SizedBox.shrink();
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 24, 16, 12),
              child: Text(
                context.tr('home.flash_now'),
                style: AppFonts.poppins(
                  fontWeight: FontWeight.w600,
                  fontSize: 18,
                  color: Colors.black,
                ),
              ),
            ),
            SizedBox(
              height: 250,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                itemCount: dishes.length,
                separatorBuilder: (_, _) => const SizedBox(width: 12),
                itemBuilder: (context, index) {
                  final dish = dishes[index];
                  return SizedBox(
                    width: 160,
                    child: FoodMenuItemCard(
                      id: dish.id.toString(),
                      restaurantId: dish.shopId.toString(),
                      title: dish.name,
                      price: dish.price,
                      currency: dish.currency,
                      imagePath: dish.imageUrl,
                      restaurantName: dish.shopName,
                      originalPrice: dish.originalPrice,
                      distanceKm: dish.distanceKm,
                      isFavorite: dish.isFavorite,
                      deliveryEnabled: true,
                      forceRestaurantNavigation: true,
                    ),
                  );
                },
              ),
            ),
          ],
        );
      },
    );
  }
}

int? _asInt(dynamic value) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  return int.tryParse(value?.toString() ?? '');
}

double? _asDouble(dynamic value) {
  if (value is num) return value.toDouble();
  return double.tryParse(value?.toString() ?? '');
}
