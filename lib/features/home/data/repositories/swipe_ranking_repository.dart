import 'package:dio/dio.dart';
import 'package:dio_cache_interceptor/dio_cache_interceptor.dart';
import 'package:flutter/foundation.dart';
import '../../../../core/network/api_client.dart';
import '../models/shop_feed_item_dto.dart';

class SwipeRankingRepository {
  static final SwipeRankingRepository instance = SwipeRankingRepository._();
  SwipeRankingRepository._();

  static final Options _livePriceOptions = Options(
    extra: {
      '@dio_cache_interceptor@': CacheOptions(
        store: MemCacheStore(),
        policy: CachePolicy.refresh,
      ),
    },
  );

  Future<List<ShopFeedItemDto>> getSwipeCandidates({int limit = 20}) async {
    try {
      final response = await ApiClient().dio.get(
        '${ApiClient.apiPrefix}/user/menu-items/swipe-candidates',
        queryParameters: {'limit': limit},
        options: _livePriceOptions,
      );
      if (response.statusCode == 200) {
        final data = response.data['data'] as List;
        return data.map((json) => ShopFeedItemDto.fromJson(json)).toList();
      }
    } catch (e) {
      if (kDebugMode) debugPrint('swipe_ranking_repository.dart: ignored error: $e');
    }
    return [];
  }

  Future<List<ShopFeedItemDto>> getLeaderboard({int limit = 20}) async {
    try {
      final response = await ApiClient().dio.get(
        '${ApiClient.apiPrefix}/user/menu-items/leaderboard',
        queryParameters: {'limit': limit},
        options: _livePriceOptions,
      );
      if (response.statusCode == 200) {
        final data = response.data['data'] as List;
        return data.map((json) => ShopFeedItemDto.fromJson(json)).toList();
      }
    } catch (e) {
      if (kDebugMode) debugPrint('swipe_ranking_repository.dart: ignored error: $e');
    }
    return [];
  }

  Future<void> submitSwipe(int menuItemId, bool isLike) async {
    try {
      await ApiClient().dio.post(
        '${ApiClient.apiPrefix}/user/menu-items/$menuItemId/swipe',
        data: {'isLike': isLike},
      );
    } catch (e) {
      if (kDebugMode) debugPrint('swipe_ranking_repository.dart: ignored error: $e');
    }
  }

  Future<List<ShopFeedItemDto>> getTodayLikedItems() async {
    try {
      final response = await ApiClient().dio.get(
        '${ApiClient.apiPrefix}/user/menu-items/swipe-history/today',
        options: _livePriceOptions,
      );
      final List<dynamic> data = response.data['data'] ?? [];
      return data.map((json) => ShopFeedItemDto.fromJson(json)).toList();
    } catch (e) {
      return [];
    }
  }
}
