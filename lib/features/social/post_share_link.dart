const Set<String> _postLinkHosts = {
  'mytogether.org',
  'www.mytogether.org',
  // Links shared before posts moved to mytogether.org.
  'api.mytogether.org',
  'localhost',
};

/// Phones with the app open the post; others go to their app store.
Uri postShareLink(int postId) => Uri.https('mytogether.org', '/p/$postId');

/// Pulls a post id out of a share link.
///
/// `https://mytogether.org/p/12`, the older `https://api.mytogether.org/p/12`,
/// and `mytogether://p/12` all count.
int? postIdFromShareLink(Uri uri) {
  if (uri.scheme == 'mytogether') {
    if (uri.host == 'p') {
      return _id(uri.pathSegments.isEmpty ? '' : uri.pathSegments.first);
    }
    if (uri.pathSegments.length >= 2 && uri.pathSegments.first == 'p') {
      return _id(uri.pathSegments[1]);
    }
    return null;
  }

  if (uri.scheme != 'https' && uri.scheme != 'http') return null;
  if (!_postLinkHosts.contains(uri.host.toLowerCase())) return null;
  if (uri.pathSegments.length < 2 || uri.pathSegments.first != 'p') return null;
  return _id(uri.pathSegments[1]);
}

int? _id(String value) {
  final id = int.tryParse(value);
  if (id == null || id <= 0) return null;
  return id;
}
