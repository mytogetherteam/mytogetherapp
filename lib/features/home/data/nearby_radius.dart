import 'package:mytogetherapp/core/network/api_client.dart';

import 'nearby_radius_parse.dart';

/// The one admin distance for flash dishes around a shop.
class NearbyRadius {
  static const double fallbackKm = 10;
  static double? _cached;
  static DateTime? _cachedAt;
  static const Duration _ttl = Duration(minutes: 5);

  static Future<double> currentKm() async {
    final cached = _cached;
    final cachedAt = _cachedAt;
    if (cached != null &&
        cachedAt != null &&
        DateTime.now().difference(cachedAt) < _ttl) {
      return cached;
    }
    try {
      final response = await ApiClient().dio.get(
        '${ApiClient.apiPrefix}/user/nearby-radius',
      );
      final km = parseNearbyRadiusKm(response.data);
      if (km != null) {
        _cached = km;
        _cachedAt = DateTime.now();
        return km;
      }
    } catch (_) {}
    return cached ?? fallbackKm;
  }
}
