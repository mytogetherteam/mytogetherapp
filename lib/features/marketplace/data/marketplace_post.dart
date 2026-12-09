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
  final String? authorAvatarUrl;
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
    this.authorAvatarUrl,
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
      authorAvatarUrl: _extractAvatar(json, user),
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
      authorAvatarUrl: authorAvatarUrl,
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
  final int? parentId;
  final String content;
  final int? authorId;
  final String authorName;
  final String? authorAvatarUrl;
  final DateTime createdAt;
  final int likeCount;
  final bool likedByMe;
  final int replyCount;
  final List<MarketplaceComment> replies;

  const MarketplaceComment({
    required this.id,
    this.parentId,
    required this.content,
    this.authorId,
    required this.authorName,
    this.authorAvatarUrl,
    required this.createdAt,
    this.likeCount = 0,
    this.likedByMe = false,
    this.replyCount = 0,
    this.replies = const [],
  });

  bool isMine(int? currentUserId) =>
      currentUserId != null && authorId != null && authorId == currentUserId;

  MarketplaceComment copyWith({
    String? content,
    int? likeCount,
    bool? likedByMe,
    int? replyCount,
    List<MarketplaceComment>? replies,
  }) {
    return MarketplaceComment(
      id: id,
      parentId: parentId,
      content: content ?? this.content,
      authorId: authorId,
      authorName: authorName,
      authorAvatarUrl: authorAvatarUrl,
      createdAt: createdAt,
      likeCount: likeCount ?? this.likeCount,
      likedByMe: likedByMe ?? this.likedByMe,
      replyCount: replyCount ?? this.replyCount,
      replies: replies ?? this.replies,
    );
  }

  factory MarketplaceComment.fromJson(Map<String, dynamic> json) {
    final user = json['user'];
    String name = '';
    int? authorId;
    if (user is Map) {
      authorId = (user['id'] as num?)?.toInt();
      name = user['name']?.toString().trim() ?? '';
      if (name.isEmpty) name = user['username']?.toString().trim() ?? '';
    }
    authorId ??= (json['userId'] as num?)?.toInt();
    final createdRaw = json['createdAt'];
    final repliesRaw = json['replies'];
    final replies = repliesRaw is List
        ? repliesRaw
              .whereType<Map>()
              .map(
                (item) => MarketplaceComment.fromJson(
                  Map<String, dynamic>.from(item),
                ),
              )
              .toList(growable: false)
        : const <MarketplaceComment>[];
    return MarketplaceComment(
      id: (json['id'] as num).toInt(),
      parentId: (json['parentId'] as num?)?.toInt(),
      content: json['content']?.toString() ?? '',
      authorId: authorId,
      authorName: name.isEmpty ? 'MyTogether' : name,
      authorAvatarUrl: _extractAvatar(json, user),
      createdAt: createdRaw != null
          ? DateTime.tryParse(createdRaw.toString()) ?? DateTime.now()
          : DateTime.now(),
      likeCount: (json['likeCount'] as num?)?.toInt() ?? 0,
      likedByMe: json['likedByMe'] == true,
      replyCount: (json['replyCount'] as num?)?.toInt() ?? replies.length,
      replies: replies,
    );
  }
}

String? _extractAvatar(Map<String, dynamic> json, dynamic user) {
  final candidates = <dynamic>[
    if (user is Map) ...[
      user['profileUrl'],
      user['avatarUrl'],
      user['avatar'],
      user['profileImage'],
      user['logoUrl'],
    ],
    json['authorAvatarUrl'],
    json['userProfileUrl'],
    json['profileUrl'],
  ];
  for (final candidate in candidates) {
    final resolved = FileUrlUtil.resolve(candidate);
    if (resolved.isNotEmpty) return resolved;
  }
  return null;
}
