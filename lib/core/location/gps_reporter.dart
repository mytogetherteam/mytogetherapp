import 'package:flutter/foundation.dart';
import 'package:mytogetherapp/core/auth/auth_service.dart';
import 'package:mytogetherapp/core/auth/guest_auth_guard.dart';
import 'package:mytogetherapp/core/network/api_client.dart';

/// Sends the phone's GPS fix to the API so a shop-radius broadcast can match
/// people who are actually nearby. Saved delivery addresses are left alone.
class GpsReporter {
  GpsReporter._();

  static DateTime? _lastSentAt;
  static double? _lastLat;
  static double? _lastLng;
  static int? _lastUserId;
  static int _generation = 0;
  static Future<void> _queue = Future<void>.value();

  static void report(double latitude, double longitude) {
    if (GuestAuthGuard.isGuest) return;
    final userId = AuthService().currentUser?.id;
    if (userId == null || userId <= 0) return;
    final now = DateTime.now();
    final sameAccount = _lastUserId == userId;
    final recent = sameAccount &&
        _lastSentAt != null &&
        now.difference(_lastSentAt!) < const Duration(minutes: 2);
    final moved = !sameAccount ||
        _lastLat == null ||
        (latitude - _lastLat!).abs() > 0.002 ||
        (longitude - _lastLng!).abs() > 0.002;
    if (recent && !moved) return;
    _lastSentAt = now;
    _lastLat = latitude;
    _lastLng = longitude;
    _lastUserId = userId;
    final generation = ++_generation;
    // One upload at a time, newest fix last, so an older request cannot
    // overwrite the location a later fix already reported.
    _queue = _queue
        .catchError((_) {})
        .then((_) => _send(latitude, longitude, userId, generation));
  }

  static Future<void> _send(
    double latitude,
    double longitude,
    int userId,
    int generation,
  ) async {
    if (generation != _generation) return;
    try {
      await ApiClient().dio.put(
        '${ApiClient.apiPrefix}/user/gps',
        data: {'latitude': latitude, 'longitude': longitude},
      );
    } catch (e) {
      // A failed upload must not count as sent, or this phone stays
      // outside the next shop-radius broadcast until the person moves.
      if (generation == _generation && _lastUserId == userId) {
        _lastSentAt = null;
      }
      if (kDebugMode) debugPrint('gps_reporter.dart: ignored error: $e');
    }
  }
}
