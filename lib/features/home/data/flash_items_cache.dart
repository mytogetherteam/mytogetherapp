import 'package:dio/dio.dart';
import 'package:dio_cache_interceptor/dio_cache_interceptor.dart';
import 'package:flutter/foundation.dart';
import 'package:mytogetherapp/core/auth/auth_service.dart';
import 'package:mytogetherapp/core/network/api_client.dart';
import 'package:mytogetherapp/features/auth/data/repositories/user_location_repository.dart';
import 'package:mytogetherapp/features/home/data/nearby_radius.dart';

/// Lightweight metadata for a live Flash Sale menu item.
class FlashItemMeta {
  final int menuItemId;
  final int shopId;
  final DateTime? endsAt;

  const FlashItemMeta({
    required this.menuItemId,
    required this.shopId,
    this.endsAt,
  });

  bool get isLive {
    final end = endsAt;
    if (end == null) return true;
    return end.isAfter(DateTime.now());
  }
}

/// Shared O(1) in-memory cache of currently live Flash menu items.
///
/// Populated for free whenever:
/// 1. `FlashEventsSection` loads `GET /api/user/flash-events`, OR
/// 2. Backend returns `isFlash` / `flashEndsAt` directly on `ShopFeedItemDto`
///    or `FoodDetailDto`.
///
/// If a signed-in user opens `RestaurantDetailPage` or `MenuDetailPage`
/// directly (e.g. from Search / Favorites / Deep Link) before `FlashEventsSection`
/// has run, `ensureLoaded()` fetches `/user/flash-events` once (TTL 90s,
/// deduplicated in-flight) so Flash highlights & countdowns still appear.
class FlashItemsCache extends ChangeNotifier {
  FlashItemsCache._();
  static final FlashItemsCache instance = FlashItemsCache._();

  static const Duration _ttl = Duration(seconds: 90);

  final Map<int, FlashItemMeta> _byMenuItemId = {};
  DateTime? _lastFetchedAt;
  Future<void>? _inFlight;

  /// O(1) lookup for a menu item's active flash metadata (null if not flash or expired).
  FlashItemMeta? metaForMenuItem(int menuItemId) {
    if (menuItemId <= 0) return null;
    final meta = _byMenuItemId[menuItemId];
    if (meta == null) return null;
    if (!meta.isLive) return null;
    return meta;
  }

  /// O(1) check whether [menuItemId] is currently a live flash item.
  bool isMenuItemFlash(int menuItemId) => metaForMenuItem(menuItemId) != null;

  /// Records live flash items parsed from `/user/flash-events`.
  /// When [replaceAll] is true (default for full `/user/flash-events` snapshot),
  /// stale entries no longer in the live response are cleared.
  void recordItems(
    Iterable<FlashItemMeta> items, {
    bool replaceAll = true,
  }) {
    final next = <int, FlashItemMeta>{
      if (!replaceAll) ..._byMenuItemId,
    };
    for (final item in items) {
      if (item.menuItemId <= 0 || !item.isLive) continue;
      final existing = next[item.menuItemId];
      if (existing != null) {
        final sooner = _sooner(existing.endsAt, item.endsAt);
        next[item.menuItemId] = FlashItemMeta(
          menuItemId: item.menuItemId,
          shopId: item.shopId > 0 ? item.shopId : existing.shopId,
          endsAt: sooner,
        );
      } else {
        next[item.menuItemId] = item;
      }
    }

    final changed = !_mapsEqual(_byMenuItemId, next);
    _byMenuItemId
      ..clear()
      ..addAll(next);
    if (replaceAll) {
      _lastFetchedAt = DateTime.now();
    }
    if (changed) notifyListeners();
  }

  /// Records flash metadata returned directly on a menu item DTO by the backend.
  void recordFromItem({
    required int menuItemId,
    required int shopId,
    required bool isFlash,
    DateTime? endsAt,
  }) {
    if (menuItemId <= 0) return;
    if (!isFlash) return;
    final incoming = FlashItemMeta(
      menuItemId: menuItemId,
      shopId: shopId,
      endsAt: endsAt,
    );
    if (!incoming.isLive) return;
    final existing = _byMenuItemId[menuItemId];
    if (existing != null &&
        existing.endsAt == incoming.endsAt &&
        existing.shopId == incoming.shopId) {
      return;
    }
    _byMenuItemId[menuItemId] = FlashItemMeta(
      menuItemId: menuItemId,
      shopId: shopId > 0 ? shopId : (existing?.shopId ?? 0),
      endsAt: _sooner(existing?.endsAt, incoming.endsAt),
    );
    notifyListeners();
  }

  /// Ensures the cache has been populated recently without redundant API calls.
  Future<void> ensureLoaded({
    bool force = false,
    double? radiusKm,
  }) {
    if (!AuthService().isLoggedIn) return Future.value();
    if (!force &&
        _lastFetchedAt != null &&
        DateTime.now().difference(_lastFetchedAt!) < _ttl) {
      return Future.value();
    }
    final pending = _inFlight;
    if (pending != null) return pending;

    final future = _fetch(radiusKm: radiusKm);
    _inFlight = future;
    future.whenComplete(() {
      if (identical(_inFlight, future)) _inFlight = null;
    });
    return future;
  }

  Future<void> _fetch({double? radiusKm}) async {
    try {
      final coords =
          await UserLocationRepository.instance.resolveActiveCoordinates();
      final km = radiusKm ?? await NearbyRadius.currentKm();
      final response = await ApiClient().dio.get(
        '${ApiClient.apiPrefix}/user/flash-events',
        queryParameters: {
          'page': 1,
          'size': 40,
          'latitude': coords.lat,
          'longitude': coords.lon,
          'radiusKm': km,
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
      final parsed = _parseRawEvents(response.data);
      recordItems(parsed, replaceAll: true);
    } catch (e) {
      if (kDebugMode) {
        debugPrint('FlashItemsCache: failed to refresh: $e');
      }
    }
  }

  void clear() {
    _lastFetchedAt = null;
    if (_byMenuItemId.isNotEmpty) {
      _byMenuItemId.clear();
      notifyListeners();
    }
  }

  static List<FlashItemMeta> _parseRawEvents(dynamic body) {
    final raw = body is Map ? body['data'] : null;
    if (raw is! List) return const [];
    final out = <FlashItemMeta>[];
    for (final event in raw) {
      if (event is! Map) continue;
      if (event['phase']?.toString() != 'LIVE') continue;
      final endsAt = _parseDate(event['endTime']);
      final items = event['items'];
      if (items is! List) continue;
      for (final item in items) {
        if (item is! Map) continue;
        final id = _parseInt(item['id']);
        if (id == null || id <= 0) continue;
        final shopMap = item['shop'] is Map ? item['shop'] as Map : null;
        final shopId = _parseInt(item['shopId']) ?? _parseInt(shopMap?['id']) ?? 0;
        out.add(
          FlashItemMeta(
            menuItemId: id,
            shopId: shopId,
            endsAt: endsAt,
          ),
        );
      }
    }
    return out;
  }

  static DateTime? _sooner(DateTime? a, DateTime? b) {
    if (a == null) return b;
    if (b == null) return a;
    return a.isBefore(b) ? a : b;
  }

  static bool _mapsEqual(
    Map<int, FlashItemMeta> a,
    Map<int, FlashItemMeta> b,
  ) {
    if (a.length != b.length) return false;
    for (final entry in a.entries) {
      final other = b[entry.key];
      if (other == null) return false;
      if (other.shopId != entry.value.shopId ||
          other.endsAt != entry.value.endsAt) {
        return false;
      }
    }
    return true;
  }

  static int? _parseInt(dynamic value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    return int.tryParse(value?.toString() ?? '');
  }

  static DateTime? _parseDate(dynamic value) {
    if (value is DateTime) return value.toLocal();
    final parsed = DateTime.tryParse(value?.toString() ?? '');
    return parsed?.toLocal();
  }
}
