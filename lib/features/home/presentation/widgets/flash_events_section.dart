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
import 'package:mytogetherapp/core/theme/app_fonts.dart';
import 'package:mytogetherapp/features/auth/data/repositories/user_location_repository.dart';

import 'food_menu_item_card.dart';
import 'image_skeleton_loader.dart';

/// Live flash drops and live flash deals in one horizontal row.
///
/// Guests see nothing. A signed-in user always sees the row: the dishes, or a
/// retry when the load failed or came back empty.
class FlashEventsSection extends StatefulWidget {
  final double radiusKm;

  /// Space under the row, outside the card box. Same 48 the home page already
  /// leaves above "Restaurants Nearby". Home passes a smaller value because
  /// that section still adds its own 48.
  final double gapBelow;

  const FlashEventsSection({
    super.key,
    this.radiusKm = 20,
    this.gapBelow = 48,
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

  /// True after a build that hid the row because the user was signed out.
  /// The next signed-in build must fetch; the old future is an empty guest skip.
  bool _skippedAsGuest = false;

  double _rowHeight(BuildContext context) {
    final scale = MediaQuery.textScalerOf(context).scale(1);
    // 250 fits the default text size. Larger system text grows the row,
    // otherwise the last line is clipped and the next title covers it.
    final extra = scale <= 1 ? 0.0 : 120 * (scale - 1);
    return 250 + extra;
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

  Future<List<_FlashDish>> _load() async {
    if (!AuthService().isLoggedIn) return const [];
    try {
      final coords =
          await UserLocationRepository.instance.resolveActiveCoordinates();
      final response = await ApiClient().dio.get(
        '${ApiClient.apiPrefix}/user/flash-events',
        queryParameters: {
          'page': 1,
          'size': 40,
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
    } catch (error, stack) {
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
    if (!AuthService().isLoggedIn) {
      _skippedAsGuest = true;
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
        final Widget body;
        if (waiting) {
          // Same height as the dish row, so Near Restaurant For you does not
          // sit under Flash now and then jump down when the cards arrive.
          final rowHeight = _rowHeight(context);
          body = SizedBox(
            height: rowHeight,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              physics: const NeverScrollableScrollPhysics(),
              padding: const EdgeInsets.symmetric(horizontal: 16),
              itemCount: 2,
              separatorBuilder: (_, _) => const SizedBox(width: 12),
              itemBuilder: (_, _) => ImageSkeletonLoader(
                width: 160,
                height: rowHeight,
              ),
            ),
          );
        } else if (snapshot.hasError || dishes.isEmpty) {
          body = Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 8, 0),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    snapshot.hasError
                        ? userFacingError(snapshot.error!)
                        : context.tr('home.flash_empty'),
                    style: AppFonts.poppins(
                      fontSize: 13,
                      color: Colors.black54,
                    ),
                  ),
                ),
                TextButton(
                  onPressed: _reload,
                  child: Text(context.tr('common.retry')),
                ),
              ],
            ),
          );
        } else {
          body = SizedBox(
            height: _rowHeight(context),
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              clipBehavior: Clip.hardEdge,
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
          );
        }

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
            body,
            SizedBox(height: widget.gapBelow),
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
