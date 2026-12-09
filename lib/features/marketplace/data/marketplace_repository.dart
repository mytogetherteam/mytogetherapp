import 'package:dio/dio.dart';
import 'package:mytogetherapp/core/media/picked_image.dart';
import 'package:mytogetherapp/core/network/api_client.dart';
import 'package:mytogetherapp/core/utils/api_response_utils.dart';

import 'marketplace_post.dart';

class MarketplaceRepository {
  MarketplaceRepository({Dio? dio}) : _dio = dio ?? ApiClient().dio;

  final Dio _dio;

  Future<PagedApiResult<MarketplacePost>> feed({
    int page = 1,
    int size = 12,
    CancelToken? cancelToken,
  }) async {
    final response = await _dio.get(
      '${ApiClient.apiPrefix}/user/item-posts',
      queryParameters: {'page': page, 'size': size, 'type': 'MARKET'},
      cancelToken: cancelToken,
    );
    final items = ApiResponseUtils.parseContentPage(
      response.data,
      MarketplacePost.fromJson,
    );
    return PagedApiResult.fromBody(
      body: response.data,
      page: page,
      pageSize: size,
      items: items,
    );
  }

  Future<PagedApiResult<MarketplacePost>> mine({
    int page = 1,
    int size = 12,
    CancelToken? cancelToken,
  }) async {
    final response = await _dio.get(
      '${ApiClient.apiPrefix}/user/item-posts/mine',
      queryParameters: {'page': page, 'size': size, 'type': 'MARKET'},
      cancelToken: cancelToken,
    );
    final items = ApiResponseUtils.parseContentPage(
      response.data,
      MarketplacePost.fromJson,
    );
    return PagedApiResult.fromBody(
      body: response.data,
      page: page,
      pageSize: size,
      items: items,
    );
  }

  Future<void> delete(int id) async {
    await _dio.delete('${ApiClient.apiPrefix}/user/item-posts/$id');
  }

  Future<MarketplacePost> one(int id) async {
    final response = await _dio.get(
      '${ApiClient.apiPrefix}/user/item-posts/$id',
    );
    final post = ApiResponseUtils.parseDataObject(
      response.data,
      MarketplacePost.fromJson,
    );
    if (post == null) {
      throw Exception('Post not found');
    }
    return post;
  }

  Future<MarketplacePost> create({
    required String description,
    required List<PickedImage> photos,
    double? price,
    double? latitude,
    double? longitude,
  }) async {
    final form = FormData();
    form.fields.add(const MapEntry('type', 'MARKET'));
    form.fields.add(MapEntry('description', description));
    if (price != null && price > 0) {
      form.fields.add(MapEntry('price', price.toString()));
    }
    if (latitude != null && longitude != null) {
      form.fields.add(MapEntry('latitude', latitude.toString()));
      form.fields.add(MapEntry('longitude', longitude.toString()));
    }
    for (final photo in photos) {
      form.files.add(MapEntry('photos', photo.toMultipartFile()));
    }
    final response = await _dio.post(
      '${ApiClient.apiPrefix}/user/item-posts',
      data: form,
    );
    final post = ApiResponseUtils.parseDataObject(
      response.data,
      MarketplacePost.fromJson,
    );
    if (post == null) {
      throw Exception('Could not read the new post');
    }
    return post;
  }

  Future<MarketplacePost> update({
    required int id,
    required String description,
    required List<PickedImage> newPhotos,
    required List<int> removePhotoIds,
    double? price,
  }) async {
    final form = FormData();
    form.fields.add(const MapEntry('type', 'MARKET'));
    form.fields.add(MapEntry('description', description));
    form.fields.add(
      MapEntry('price', price != null && price > 0 ? price.toString() : '0'),
    );
    for (final photoId in removePhotoIds) {
      form.fields.add(MapEntry('removePhotoIds', photoId.toString()));
    }
    for (final photo in newPhotos) {
      form.files.add(MapEntry('photos', photo.toMultipartFile()));
    }
    final response = await _dio.patch(
      '${ApiClient.apiPrefix}/user/item-posts/$id',
      data: form,
    );
    final post = ApiResponseUtils.parseDataObject(
      response.data,
      MarketplacePost.fromJson,
    );
    if (post == null) {
      throw Exception('Could not read the updated post');
    }
    return post;
  }

  Future<({bool liked, int likeCount})> toggleLike(int id) async {
    final response = await _dio.post(
      '${ApiClient.apiPrefix}/user/item-posts/$id/like',
    );
    final raw = ApiResponseUtils.unwrapData(response.data);
    if (raw is Map) {
      return (
        liked: raw['liked'] == true,
        likeCount: (raw['likeCount'] as num?)?.toInt() ?? 0,
      );
    }
    throw Exception('Could not update the like');
  }

  Future<PagedApiResult<MarketplaceComment>> comments(
    int id, {
    int page = 1,
    int size = 30,
    CancelToken? cancelToken,
  }) async {
    final response = await _dio.get(
      '${ApiClient.apiPrefix}/user/item-posts/$id/comments',
      queryParameters: {'page': page, 'size': size},
      cancelToken: cancelToken,
    );
    final items = ApiResponseUtils.parseContentPage(
      response.data,
      MarketplaceComment.fromJson,
    );
    return PagedApiResult.fromBody(
      body: response.data,
      page: page,
      pageSize: size,
      items: items,
    );
  }

  Future<MarketplaceComment?> addComment(
    int id,
    String content, {
    int? parentId,
  }) async {
    final response = await _dio.post(
      '${ApiClient.apiPrefix}/user/item-posts/$id/comments',
      data: {'content': content, 'parentId': ?parentId},
    );
    return ApiResponseUtils.parseDataObject(
      response.data,
      MarketplaceComment.fromJson,
    );
  }

  Future<void> deleteComment(int id, int commentId) async {
    await _dio.delete(
      '${ApiClient.apiPrefix}/user/item-posts/$id/comments/$commentId',
    );
  }

  Future<({bool liked, int likeCount})> toggleCommentLike(
    int id,
    int commentId,
  ) async {
    final response = await _dio.post(
      '${ApiClient.apiPrefix}/user/item-posts/$id/comments/$commentId/like',
    );
    final raw = ApiResponseUtils.unwrapData(response.data);
    if (raw is Map) {
      return (
        liked: raw['liked'] == true,
        likeCount: (raw['likeCount'] as num?)?.toInt() ?? 0,
      );
    }
    throw Exception('Could not update comment like');
  }
}
