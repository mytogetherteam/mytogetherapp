class NotificationModel {
  final int id;
  final String title;
  final String body;
  final String type;
  final int? referenceId;
  final int? itemPostId;
  final String? imageUrl;
  final DateTime sentAt;
  final DateTime? readAt;
  final bool read;

  NotificationModel({
    required this.id,
    required this.title,
    required this.body,
    required this.type,
    this.referenceId,
    this.itemPostId,
    this.imageUrl,
    required this.sentAt,
    this.readAt,
    required this.read,
  });

  factory NotificationModel.fromJson(Map<String, dynamic> json) {
    final mainType = json['mainType']?.toString();
    final subType = json['subType']?.toString();

    // Map NestJS notification enums to legacy UI type strings.
    final String type;
    if (mainType == 'ORDER') {
      type = 'ORDER_STATUS';
    } else if (mainType == 'CHAT') {
      type = 'CHAT';
    } else if (mainType == 'ESCALATION') {
      type = 'SYSTEM';
    } else if (mainType == 'SOCIAL') {
      type = subType ?? 'SOCIAL';
    } else if (mainType == 'FLASH') {
      type = subType ?? 'FLASH';
    } else {
      type = json['type']?.toString() ?? subType ?? 'GENERAL';
    }

    final dynamic dataField = json['data'];
    final dataMap = dataField is Map
        ? Map<String, dynamic>.from(dataField)
        : null;
    int? referenceId = _parseReferenceId(
      json['orderId'] ?? json['referenceId'] ??
          dataMap?['orderId'] ??
          dataMap?['referenceId'],
    );
    final itemPostId = _parseReferenceId(dataMap?['itemPostId']);
    if (mainType == 'SOCIAL') {
      referenceId =
          itemPostId ?? _parseReferenceId(dataMap?['postId']) ?? referenceId;
      if (subType == 'COUPON_PUBLISHED') {
        referenceId = _parseReferenceId(dataMap?['shopId']) ?? referenceId;
      }
    }
    if (mainType == 'FLASH') {
      referenceId = _parseReferenceId(dataMap?['flashEventId']) ?? referenceId;
    }

    final sentAtRaw = json['createdAt'] ?? json['sentAt'];
    final readAtRaw = json['readAt'];

    return NotificationModel(
      id: json['id'] as int,
      title: json['title']?.toString() ?? json['titleEn']?.toString() ?? '',
      body: json['message']?.toString() ??
          json['body']?.toString() ??
          json['bodyEn']?.toString() ??
          '',
      type: type,
      referenceId: referenceId,
      itemPostId: itemPostId,
      imageUrl: json['imageUrl']?.toString(),
      sentAt: sentAtRaw != null
          ? DateTime.parse(sentAtRaw.toString())
          : DateTime.now(),
      readAt:
          readAtRaw != null ? DateTime.parse(readAtRaw.toString()) : null,
      read: json['isRead'] == true || json['read'] == true,
    );
  }

  static int? _parseReferenceId(dynamic value) {
    if (value == null) return null;
    if (value is int) return value;
    if (value is num) return value.toInt();
    return int.tryParse(value.toString());
  }

  bool get isOrderNotification =>
      type == 'ORDER_STATUS' && referenceId != null;

  bool get isMarketplaceNotification =>
      (type == 'MARKETPLACE_POST' || itemPostId != null) && referenceId != null;

  bool get isSocialNotification =>
      !isMarketplaceNotification &&
      (type == 'POST_LIKED' || type == 'POST_COMMENTED') &&
      referenceId != null;

  /// A public coupon was published for people near the shop.
  bool get isCouponNotification =>
      type == 'COUPON_PUBLISHED' && referenceId != null;
  /// A flash drop or sale just started, or a sale is in its last hour.
  bool get isFlashNotification =>
      type == 'FLASH_SALE_ENDING' || type == 'FLASH_EVENT_STARTED';

  /// Shop chat messages (`mainType: CHAT`, `subType: NEW_MESSAGE`).
  bool get isChatNotification =>
      (type == 'NEW_MESSAGE' ||
          type == 'CHAT' ||
          type == 'CHAT_MESSAGE') &&
      referenceId != null;

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'title': title,
      'body': body,
      'type': type,
      'referenceId': referenceId,
      'imageUrl': imageUrl,
      'sentAt': sentAt.toIso8601String(),
      'readAt': readAt?.toIso8601String(),
      'read': read,
    };
  }
}
