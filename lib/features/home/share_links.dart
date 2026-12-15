/// Shared links for dishes, shops, and places. Phones with the app open the
/// screen; others go to their app store. Only the trailing id is read back —
/// the names are for people.
library;

const String _shareHost = 'mytogether.org';

/// First path words that already mean something on mytogether.org. A dish
/// link whose shop name turns into one of these gets `-shop` added.
const Set<String> _takenFirstSegments = {
  'p',
  'shop',
  'place',
  'about-us',
  'api',
  'contact-us',
  'exchange',
  'images',
  'lost-found',
  'places',
  'pricing',
  'privacy-policy',
  'refund-policy',
  'restaurants',
  'shop-owners',
  'store',
  'terms-of-use',
  'uploads',
  'visa',
  'webhooks',
  'ws',
};

final RegExp _dishSegment = RegExp(r'^[A-Za-z0-9-]*-(\d{1,9})$');
final RegExp _nameIdSegment = RegExp(r'^(?:[A-Za-z0-9-]*-)?(\d{1,9})$');

/// `https://mytogether.org/hispaw-house/fried-rice-12`
Uri dishShareLink({
  required int dishId,
  String? shopName,
  String? dishName,
}) {
  var shop = shareSlug(shopName, 'menu');
  if (_takenFirstSegments.contains(shop)) shop = '$shop-shop';
  return Uri.https(
      _shareHost, '/$shop/${shareSlug(dishName, 'dish')}-$dishId');
}

/// `https://mytogether.org/shop/hispaw-house-12`
Uri shopShareLink({required int shopId, String? shopName}) =>
    Uri.https(_shareHost, '/shop/${shareSlug(shopName, 'shop')}-$shopId');

/// `https://mytogether.org/place/wat-arun-34`
Uri placeShareLink({required int placeId, String? title}) =>
    Uri.https(_shareHost, '/place/${shareSlug(title, 'place')}-$placeId');

/// `Fried Rice!` → `fried-rice`. Names with no Latin letters use [fallback].
String shareSlug(String? value, String fallback) {
  var slug = (value ?? '')
      .toLowerCase()
      .replaceAll(RegExp(r'[^a-z0-9]+'), '-')
      .replaceAll(RegExp(r'^-+|-+$'), '');
  if (slug.length > 60) {
    slug = slug.substring(0, 60).replaceAll(RegExp(r'-+$'), '');
  }
  return slug.isEmpty ? fallback : slug;
}

/// `/hispaw-house/fried-rice-12` or `mytogether://dish/12`.
int? dishIdFromShareLink(Uri uri) {
  final segments = _websiteSegments(uri);
  if (segments == null) return _appSchemeId(uri, 'dish');
  if (segments.length != 2) return null;
  if (const {'p', 'shop', 'place'}.contains(segments[0])) return null;
  return _id(_dishSegment.firstMatch(segments[1])?.group(1));
}

/// `/shop/hispaw-house-12` or `mytogether://shop/12`.
int? shopIdFromShareLink(Uri uri) => _sectionId(uri, 'shop');

/// `/place/wat-arun-34` or `mytogether://place/34`.
int? placeIdFromShareLink(Uri uri) => _sectionId(uri, 'place');

/// A `mytogether.org` page. The phone may hand the app ones that are not
/// shared links.
bool isWebsiteLink(Uri uri) => _websiteSegments(uri) != null;

int? _sectionId(Uri uri, String section) {
  final segments = _websiteSegments(uri);
  if (segments == null) return _appSchemeId(uri, section);
  if (segments.length != 2 || segments[0] != section) return null;
  return _id(_nameIdSegment.firstMatch(segments[1])?.group(1));
}

List<String>? _websiteSegments(Uri uri) {
  if (uri.scheme != 'https' && uri.scheme != 'http') return null;
  final host = uri.host.toLowerCase();
  if (host != _shareHost && host != 'www.$_shareHost') return null;
  return uri.pathSegments.where((s) => s.isNotEmpty).toList();
}

int? _appSchemeId(Uri uri, String host) {
  if (uri.scheme != 'mytogether' || uri.host != host) return null;
  return _id(uri.pathSegments.isEmpty ? null : uri.pathSegments.first);
}

int? _id(String? value) {
  final id = int.tryParse(value ?? '');
  if (id == null || id <= 0) return null;
  return id;
}
