import 'package:mytogetherapp/core/utils/file_url_util.dart';

class MarketplacePhoto {
  final int id;
  final String url;

  const MarketplacePhoto({required this.id, required this.url});
}

class MarketplacePost {
  final int id;
  final String description;
  final double? price;
  final int? authorId;
  final String authorName;
  final List<MarketplacePhoto> photoItems;
  final int likeCount;
  final int commentCount;
  final bool likedByMe;
  final DateTime createdAt;

  const MarketplacePost({
    required this.id,
    required this.description,
    required this.price,
    required this.authorId,
    required this.authorName,
    required this.photoItems,
    required this.likeCount,
    required this.commentCount,
    required this.likedByMe,
    required this.createdAt,
  });

  List<String> get photos => [for (final photo in photoItems) photo.url];

  String? get priceLabel {
    final value = price;
    if (value == null || value <= 0) return null;
    final whole = value == value.roundToDouble();
    final text = whole ? value.toStringAsFixed(0) : value.toStringAsFixed(2);
    return '฿$text';
  }

  factory MarketplacePost.fromJson(Map<String, dynamic> json) {
    final user = json['user'];
    String name = '';
    int? authorId;
    if (user is Map) {
      authorId = (user['id'] as num?)?.toInt();
      name = user['name']?.toString().trim() ?? '';
      if (name.isEmpty) name = user['username']?.toString().trim() ?? '';
    }
    authorId ??= (json['userId'] as num?)?.toInt();
    final photos = <MarketplacePhoto>[];
    final rawPhotos = json['photos'];
    if (rawPhotos is List) {
      for (final photo in rawPhotos) {
        if (photo is Map) {
          final url = FileUrlUtil.resolve(photo['url']);
          if (url.isEmpty) continue;
          photos.add(
            MarketplacePhoto(
              id: (photo['id'] as num?)?.toInt() ?? 0,
              url: url,
            ),
          );
        }
      }
    }
    final priceRaw = json['price'];
    final price = priceRaw == null ? null : double.tryParse(priceRaw.toString());
    final createdRaw = json['createdAt'];
    return MarketplacePost(
      id: (json['id'] as num).toInt(),
      description: json['description']?.toString() ?? '',
      price: price,
      authorId: authorId,
      authorName: name.isEmpty ? 'MyTogether' : name,
      photoItems: photos,
      likeCount: (json['likeCount'] as num?)?.toInt() ?? 0,
      commentCount: (json['commentCount'] as num?)?.toInt() ?? 0,
      likedByMe: json['likedByMe'] == true,
      createdAt: createdRaw != null
          ? DateTime.tryParse(createdRaw.toString()) ?? DateTime.now()
          : DateTime.now(),
    );
  }

  MarketplacePost copyWith({
    int? likeCount,
    bool? likedByMe,
    int? commentCount,
  }) {
    return MarketplacePost(
      id: id,
      description: description,
      price: price,
      authorId: authorId,
      authorName: authorName,
      photoItems: photoItems,
      likeCount: likeCount ?? this.likeCount,
      commentCount: commentCount ?? this.commentCount,
      likedByMe: likedByMe ?? this.likedByMe,
      createdAt: createdAt,
    );
  }
}

class MarketplaceComment {
  final int id;
  final String content;
  final String authorName;

  const MarketplaceComment({
    required this.id,
    required this.content,
    required this.authorName,
  });

  factory MarketplaceComment.fromJson(Map<String, dynamic> json) {
    final user = json['user'];
    String name = '';
    if (user is Map) {
      name = user['name']?.toString().trim() ?? '';
      if (name.isEmpty) name = user['username']?.toString().trim() ?? '';
    }
    return MarketplaceComment(
      id: (json['id'] as num).toInt(),
      content: json['content']?.toString() ?? '',
      authorName: name.isEmpty ? 'MyTogether' : name,
    );
  }
}
