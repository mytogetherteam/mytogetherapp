import '../../../../core/location/geo_distance.dart';
import '../../../../core/utils/api_response_utils.dart';
import '../../../../core/utils/image_utils.dart';
import '../../../../core/localization/locale_controller.dart';
import '../shop_order_state_parser.dart';
import '../shop_order_state_cache.dart';
import '../flash_items_cache.dart';
import 'shop_dto.dart' show OperatingHourDto;
import 'trending_item_dto.dart';

/// A single food item returned by any of the 5 shop feed endpoints
/// (right-now, for-you, hot-deals, trending, popular-dishes).
class ShopFeedItemDto {
  final int id;
  final String _name;
  final String? nameEn;
  final String? nameMm;
  final String? nameTh;
  final String? imageUrl;
  final double price;
  final double? originalPrice;
  final double rating;
  final int reviewCount;
  final int shopId;
  final String _shopName;
  final String? shopNameEn;
  final String? shopNameMm;
  final String? shopNameTh;
  final String? shopLogoUrl;
  final bool isFavorite;
  final String currency;
  final String? displayPrice;
  final double? distanceKm;
  final String? _estimatedTime;
  final String? deliveryFee;
  final String? originalDeliveryFee;
  // Real-time status fields (from API, updated by WebSocket)
  final bool isAvailable;
  final String publishStatus;
  // Menu category this item belongs to (used to group a shop's menu into
  // sections on the restaurant detail page). Null for feeds that don't carry it.
  final int? categoryId;
  final String? categoryName;
  final bool deliveryEnabled;
  final bool shopIsOpen;
  final List<OperatingHourDto> operatingHours;
  final bool isFlash;
  final DateTime? flashEndsAt;

  String get restaurantStatus => shopIsOpen ? 'Open' : 'Closed';

  /// Resolved live against the active language so a language switch updates
  /// already-loaded items without a refetch.
  String get name => LocaleController.instance
      .localizedOr(_name, en: nameEn, mm: nameMm, th: nameTh);

  String get shopName => LocaleController.instance
      .localizedOr(_shopName, en: shopNameEn, mm: shopNameMm, th: shopNameTh);

  String? get estimatedTime {
    if (distanceKm != null && distanceKm! > 0) {
      int minTime = (distanceKm! * 2.0).round();
      if (minTime < 1) minTime = 1;
      final int maxTime = minTime + 5;
      return '$minTime-$maxTime min';
    }
    if (_estimatedTime != null && _estimatedTime.isNotEmpty) {
      return _estimatedTime;
    }
    return GeoDistance.defaultDeliveryEta;
  }

  ShopFeedItemDto({
    required this.id,
    required String name,
    this.nameEn,
    this.nameMm,
    this.nameTh,
    this.imageUrl,
    required this.price,
    this.originalPrice,
    required this.rating,
    required this.reviewCount,
    required this.shopId,
    required String shopName,
    this.shopNameEn,
    this.shopNameMm,
    this.shopNameTh,
    this.shopLogoUrl,
    required this.isFavorite,
    this.currency = '฿',
    this.displayPrice,
    this.distanceKm,
    String? estimatedTime,
    this.deliveryFee,
    this.originalDeliveryFee,
    this.isAvailable = true,
    this.publishStatus = 'PUBLISHED',
    this.categoryId,
    this.categoryName,
    this.deliveryEnabled = true,
    this.shopIsOpen = true,
    this.operatingHours = const [],
    this.isFlash = false,
    this.flashEndsAt,
  })  : _name = name,
        _shopName = shopName,
        _estimatedTime = estimatedTime;

  factory ShopFeedItemDto.fromJson(
    Map<String, dynamic> json, {
    double? originLat,
    double? originLon,
  }) {
    final shopMap =
        json['shop'] is Map<String, dynamic> ? json['shop'] as Map<String, dynamic> : null;
    final orderState = ShopOrderStateFields.fromJson(json, shop: shopMap);
    final shopId = int.tryParse(json['shopId'].toString()) ?? 0;

    if (shopId > 0 &&
        ShopOrderStateFields.jsonContainsOrderState(json, shop: shopMap)) {
      ShopOrderStateCache.instance.ensureListening();
      ShopOrderStateCache.instance.rememberParts(
        shopId,
        deliveryEnabled: orderState.knownDeliveryEnabled,
        operatingHours: orderState.operatingHours,
        status: orderState.status,
      );
    }

    final distanceKm = originLat != null && originLon != null
        ? GeoDistance.shopDistanceFromJson(
            json,
            originLat: originLat,
            originLon: originLon,
          )
        : _parseDistanceKm(json, shopMap);

    final id = int.tryParse(json['id'].toString()) ?? 0;
    final flashEventMap = json['flashEvent'] is Map
        ? Map<String, dynamic>.from(json['flashEvent'] as Map)
        : null;
    final rawFlashEnds = json['flashEndsAt'] ??
        json['flash_ends_at'] ??
        json['flashEndTime'] ??
        flashEventMap?['endTime'] ??
        flashEventMap?['endsAt'];
    final flashEndsAt = rawFlashEnds != null
        ? DateTime.tryParse(rawFlashEnds.toString())?.toLocal()
        : null;
    final isFlash = json['isFlash'] == true ||
        json['is_flash'] == true ||
        json['isFlashSale'] == true ||
        (flashEventMap != null &&
            (flashEventMap['phase'] == null ||
                flashEventMap['phase']?.toString() == 'LIVE'));
    if (isFlash && id > 0) {
      FlashItemsCache.instance.recordFromItem(
        menuItemId: id,
        shopId: shopId,
        isFlash: true,
        endsAt: flashEndsAt,
      );
    }

    return ShopFeedItemDto(
      id: id,
      name: (json['nameEn'] as String? ?? json['name'] as String?) ?? '',
      nameEn: json['nameEn'] as String? ?? json['name'] as String?,
      nameMm: json['nameMm'] as String?,
      nameTh: json['nameTh'] as String?,
      imageUrl: ImageUtils.cleanImageUrl(json['imageUrl']),
      price: _parsePrice(json['price']),
      originalPrice: json['originalPrice'] != null ? _parsePrice(json['originalPrice']) : null,
      rating: _parsePrice(json['rating']),
      reviewCount: (json['reviewCount'] ?? json['ratingCount']) as int? ?? 0,
      shopId: int.tryParse(json['shopId'].toString()) ?? 0,
      shopName: (json['shopNameEn'] as String? ?? json['shopName'] as String?) ?? '',
      shopNameEn: json['shopNameEn'] as String? ?? json['shopName'] as String?,
      shopNameMm: json['shopNameMm'] as String?,
      shopNameTh: json['shopNameTh'] as String?,
      shopLogoUrl: ImageUtils.cleanImageUrl(json['shopLogoUrl'] ?? shopMap?['logoUrl'] ?? shopMap?['primaryPhotoUrl']),
      isFavorite: json['isFavorite'] ?? false,
      currency: json['currency'] as String? ?? '฿',
      displayPrice: json['displayPrice'] as String?,
      distanceKm: distanceKm,
      estimatedTime: json['estimatedTime']?.toString() ?? json['shopEstimatedTime']?.toString(),
      deliveryFee:
          orderState.deliveryEnabled ? _parseDeliveryFee(json) : null,
      originalDeliveryFee: _parseOriginalDeliveryFee(json),
      isAvailable: json['isAvailable'] as bool? ?? true,
      publishStatus: json['publishStatus'] as String? ?? 'PUBLISHED',
      categoryId: (json['menuCategoryId'] ?? json['categoryId']) != null
          ? int.tryParse((json['menuCategoryId'] ?? json['categoryId']).toString())
          : null,
      categoryName: (json['menuCategoryName'] ?? json['categoryName']) as String?,
      deliveryEnabled: orderState.deliveryEnabled,
      shopIsOpen: orderState.isOpen,
      operatingHours: orderState.operatingHours,
      isFlash: isFlash,
      flashEndsAt: flashEndsAt,
    );
  }

  static String? _parseDeliveryFee(Map<String, dynamic> json) {
    final shopMap = json['shop'] is Map
        ? Map<String, dynamic>.from(json['shop'] as Map)
        : null;
    if (json['deliveryEnabled'] == false ||
        shopMap?['deliveryEnabled'] == false) {
      return null;
    }
    if (json['freeDeliveryActive'] == true ||
        shopMap?['freeDeliveryActive'] == true) {
      return 'Free';
    }
    final raw = json['displayBaseDeliveryFee'] ??
        json['displayDeliveryFee'] ??
        json['deliveryFee'] ??
        shopMap?['displayDeliveryFee'];
    if (raw == null) return null;
    final text = raw.toString().trim();
    if (text.toUpperCase() == 'FREE' || text.toLowerCase() == 'free') {
      return 'Free';
    }
    return text;
  }

  static String? _parseOriginalDeliveryFee(Map<String, dynamic> json) {
    // If they add original delivery fee later.
    return null;
  }

  static double _parsePrice(dynamic value) {
    if (value == null) return 0.0;
    if (value is num) return value.toDouble();
    if (value is String) return double.tryParse(value) ?? 0.0;
    return 0.0;
  }

  static double? _parseDistanceKm(
    Map<String, dynamic> json,
    Map<String, dynamic>? shopMap,
  ) {
    final raw =
        json['distanceKm'] ?? shopMap?['distanceKm'] ?? json['shopDistanceKm'];
    if (raw is num) return raw.toDouble();
    if (raw != null) return double.tryParse(raw.toString());
    return null;
  }

  bool get hasDiscount =>
      originalPrice != null && originalPrice! > price && price > 0;

  /// Builds a feed card from `GET /api/user/search/trending-nearby` items.
  factory ShopFeedItemDto.fromTrendingItem(TrendingItemDto item) {
    return ShopFeedItemDto(
      id: item.id,
      name: item.name,
      nameEn: item.nameEn,
      nameMm: item.nameMm,
      nameTh: item.nameTh,
      imageUrl: item.imageUrl.isNotEmpty ? item.imageUrl : null,
      price: item.price,
      originalPrice: item.originalPrice,
      rating: item.rating,
      reviewCount: item.reviewCount,
      shopId: item.shopId,
      shopName: item.shopName,
      shopNameEn: item.shopNameEn,
      shopNameMm: item.shopNameMm,
      shopNameTh: item.shopNameTh,
      shopLogoUrl: null, // TrendingItemDto doesn't have it yet, we can fallback gracefully
      isFavorite: item.isFavorite,
      currency: item.currency,
      displayPrice: item.displayPrice,
      distanceKm: item.distanceKm,
      estimatedTime: item.estimatedTime,
      deliveryFee: item.deliveryFee,
      originalDeliveryFee: item.originalDeliveryFee,
      isAvailable: item.isAvailable,
      publishStatus: item.publishStatus,
      deliveryEnabled: item.deliveryEnabled,
      shopIsOpen: item.shopIsOpen,
      operatingHours: item.operatingHours,
    );
  }
}

/// Wraps the top-level API response for any shop feed endpoint
class ShopFeedSectionDto {
  final List<ShopFeedItemDto> items;
  final int page;
  final int lastPage;
  final int pageSize;

  const ShopFeedSectionDto({
    required this.items,
    this.page = 1,
    this.lastPage = 0,
    this.pageSize = 20,
  });

  bool get hasMore => ApiResponseUtils.hasMorePages(
        page: page,
        lastPage: lastPage,
        itemCount: items.length,
        pageSize: pageSize,
      );

  factory ShopFeedSectionDto.fromJson(Map<String, dynamic> json) {
    // Safely extract data -> items, handling missing or null keys
    final data = json['data'];
    List<dynamic> rawItems = [];
    if (data is Map<String, dynamic>) {
      final it = data['items'];
      if (it is List) rawItems = it;
    }
    return ShopFeedSectionDto(
      items: rawItems
          .whereType<Map<String, dynamic>>()
          .map((e) => ShopFeedItemDto.fromJson(e))
          .toList(),
      page: ApiResponseUtils.parseCurrentPage(json, requestedPage: 1),
      lastPage: ApiResponseUtils.parseLastPage(json),
    );
  }
}

/// Response of the home discount carousel
/// (`GET /api/user/menu-items/discount`). Backs the
/// "Together — Up to X% Off" strip on the home page.
///
/// Shape: `{ data: { sectionTitle, maxDiscountPercentage, items: [...] } }`.
/// Items are already flattened (shopId/shopName at the top level), so they
/// parse directly via [ShopFeedItemDto.fromJson].
class DiscountDealsDto {
  /// Server-built title, e.g. "MyTogether 50% Off" (uses the requested
  /// percentage). The UI usually renders its own styled header instead.
  final String sectionTitle;

  /// The largest discount percentage among the returned items. Use this for a
  /// dynamic "Up to X% Off" headline.
  final int maxDiscountPercentage;

  final List<ShopFeedItemDto> items;
  final int totalCount;

  DiscountDealsDto({
    required this.sectionTitle,
    required this.maxDiscountPercentage,
    required this.items,
    this.totalCount = 0,
  });

  bool get isEmpty => items.isEmpty;

  factory DiscountDealsDto.fromJson(
    Map<String, dynamic> json, {
    double? originLat,
    double? originLon,
  }) {
    final data = json['data'] is Map<String, dynamic>
        ? json['data'] as Map<String, dynamic>
        : json;
    final rawItems = data['items'];
    final items = rawItems is List
        ? rawItems
            .whereType<Map<String, dynamic>>()
            .map(
              (e) => ShopFeedItemDto.fromJson(
                e,
                originLat: originLat,
                originLon: originLon,
              ),
            )
            .toList()
        : <ShopFeedItemDto>[];
    final totalCount = (data['totalCount'] as num?)?.toInt();
    return DiscountDealsDto(
      sectionTitle: data['sectionTitle']?.toString() ?? '',
      maxDiscountPercentage:
          (data['maxDiscountPercentage'] as num?)?.toInt() ?? 0,
      items: items,
      totalCount: totalCount ?? items.length,
    );
  }
}

class ApiResponseSliceShopFeedItemDto {
  final bool success;
  final String message;
  final SliceShopFeedItemDto data;

  ApiResponseSliceShopFeedItemDto({
    required this.success,
    required this.message,
    required this.data,
  });

  factory ApiResponseSliceShopFeedItemDto.fromJson(Map<String, dynamic> json) {
    return ApiResponseSliceShopFeedItemDto(
      success: json['success'] ?? false,
      message: json['message'] ?? '',
      data: SliceShopFeedItemDto.fromJson(json['data'] ?? {}),
    );
  }
}

class SliceShopFeedItemDto {
  final List<ShopFeedItemDto> content;
  final bool first;
  final bool last;
  final int number;
  final int size;
  final int totalElements;
  final int totalPages;

  SliceShopFeedItemDto({
    required this.content,
    required this.first,
    required this.last,
    required this.number,
    required this.size,
    required this.totalElements,
    required this.totalPages,
  });

  factory SliceShopFeedItemDto.fromJson(Map<String, dynamic> json) {
    final content = (json['content'] as List? ?? [])
        .map((e) => ShopFeedItemDto.fromJson(e))
        .toList();
    final size = (json['size'] as num?)?.toInt() ?? content.length;
    final totalPages = (json['totalPages'] as num?)?.toInt() ?? 0;
    final totalElements =
        (json['totalElements'] as num?)?.toInt() ?? content.length;
    // Backend uses 1-based `page`; Spring slice uses 0-based `number`.
    final apiPage = (json['page'] as num?)?.toInt() ??
        ((json['number'] as num?)?.toInt() ?? 0) + 1;

    final bool last;
    if (json.containsKey('last')) {
      last = json['last'] == true;
    } else if (totalPages > 0) {
      last = apiPage >= totalPages;
    } else {
      last = content.isEmpty || content.length < size;
    }

    return SliceShopFeedItemDto(
      content: content,
      first: json['first'] ?? (apiPage <= 1),
      last: last,
      number: apiPage - 1,
      size: size,
      totalElements: totalElements,
      totalPages: totalPages,
    );
  }
}
