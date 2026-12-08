/// Mirrors the recipient-facing broadcast returned by `GET /api/user/announcements`.
/// Backend: myshop_demo_api/src/modules/broadcast/user/broadcast-user.service.ts
class AnnouncementModel {
  final int id;
  final String title;
  final String message;
  final String? imageUrl;
  /// CARD crops the banner. FULL shows the whole picture with text above it.
  final String imageLayout;
  final String? audience;
  final Map<String, dynamic>? data;
  final DateTime createdAt;
  final DateTime? sentAt;
  final DateTime? scheduledAt;
  final bool isRead;
  final DateTime? readAt;

  AnnouncementModel({
    required this.id,
    required this.title,
    required this.message,
    this.imageUrl,
    this.imageLayout = 'CARD',
    this.audience,
    this.data,
    required this.createdAt,
    this.sentAt,
    this.scheduledAt,
    required this.isRead,
    this.readAt,
  });

  /// When the person received it. A scheduled announcement uses the send
  /// time, not the time the admin wrote it.
  DateTime get shownAt => sentAt ?? scheduledAt ?? createdAt;

  factory AnnouncementModel.fromJson(Map<String, dynamic> json) {
    final createdRaw = json['createdAt'];
    final readRaw = json['readAt'];
    return AnnouncementModel(
      id: (json['id'] as num).toInt(),
      title: json['title']?.toString() ?? '',
      message: json['message']?.toString() ?? json['body']?.toString() ?? '',
      imageUrl: (json['imageUrl'] ?? json['image_url'])?.toString(),
      imageLayout: json['imageLayout']?.toString() ?? 'CARD',
      audience: json['audience']?.toString(),
      data: json['data'] is Map<String, dynamic>
          ? json['data'] as Map<String, dynamic>
          : null,
      createdAt: createdRaw != null
          ? DateTime.parse(createdRaw.toString())
          : DateTime.now(),
      sentAt: _parseDate(json['sentAt']),
      scheduledAt: _parseDate(json['scheduledAt']),
      isRead: json['isRead'] == true || json['read'] == true,
      readAt: readRaw != null ? DateTime.parse(readRaw.toString()) : null,
    );
  }

  static DateTime? _parseDate(dynamic value) {
    if (value == null) return null;
    return DateTime.tryParse(value.toString());
  }

  bool get showsFullImage =>
      imageLayout == 'FULL' && imageUrl != null && imageUrl!.isNotEmpty;

  AnnouncementModel copyWith({bool? isRead, DateTime? readAt}) {
    return AnnouncementModel(
      id: id,
      title: title,
      message: message,
      imageUrl: imageUrl,
      imageLayout: imageLayout,
      audience: audience,
      data: data,
      createdAt: createdAt,
      sentAt: sentAt,
      scheduledAt: scheduledAt,
      isRead: isRead ?? this.isRead,
      readAt: readAt ?? this.readAt,
    );
  }
}
