import 'package:flutter/foundation.dart';
import 'dart:async';

import 'package:app_links/app_links.dart';
import 'package:flutter/material.dart';
import 'package:mytogetherapp/app.dart';
import 'package:url_launcher/url_launcher.dart';

import '../home/presentation/screens/restaurant_detail_page.dart';
import '../home/presentation/screens/shared_dish_page.dart';
import '../home/presentation/screens/shared_place_page.dart';
import '../home/share_links.dart';
import 'post_share_link.dart';
import 'presentation/screens/shared_post_page.dart';

/// Opens a shared post, dish, shop, or place when the phone hands the app its link.
class PostLinkListener {
  PostLinkListener._();

  static final PostLinkListener instance = PostLinkListener._();

  StreamSubscription<Uri>? _subscription;
  String? _lastLink;
  DateTime? _lastAt;
  bool _started = false;

  Future<void> start() async {
    if (_started) return;
    _started = true;
    final appLinks = AppLinks();
    try {
      final initial = await appLinks.getInitialLink();
      if (initial != null) unawaited(_open(initial));
    } catch (e) {
      if (kDebugMode) debugPrint('post_link_listener.dart: ignored error: $e');
    }
    _subscription = appLinks.uriLinkStream.listen(
      (uri) => unawaited(_open(uri)),
      onError: (_) {},
    );
  }

  Future<void> _open(Uri uri) async {
    final target = _targetFor(uri);
    if (target == null) {
      // The phone can hand over mytogether.org pages that are not shared links.
      if (isWebsiteLink(uri)) {
        unawaited(launchUrl(uri, mode: LaunchMode.inAppWebView));
      }
      return;
    }

    final (key, page) = target;
    final now = DateTime.now();
    if (_lastLink == key &&
        _lastAt != null &&
        now.difference(_lastAt!) < const Duration(seconds: 2)) {
      return;
    }
    _lastLink = key;
    _lastAt = now;
    _navigateWhenReady((nav) {
      nav.push(MaterialPageRoute(builder: (_) => page()));
    });
  }

  (String, Widget Function())? _targetFor(Uri uri) {
    final postId = postIdFromShareLink(uri);
    if (postId != null) {
      return ('p/$postId', () => SharedPostPage(postId: postId));
    }
    final shopId = shopIdFromShareLink(uri);
    if (shopId != null) {
      return ('shop/$shopId', () => RestaurantDetailPage(id: '$shopId'));
    }
    final placeId = placeIdFromShareLink(uri);
    if (placeId != null) {
      return ('place/$placeId', () => SharedPlacePage(placeId: placeId));
    }
    final dishId = dishIdFromShareLink(uri);
    if (dishId != null) {
      return ('dish/$dishId', () => SharedDishPage(dishId: dishId));
    }
    return null;
  }

  void _navigateWhenReady(
    void Function(NavigatorState nav) action, {
    int attempts = 0,
  }) {
    final nav = App.navigatorKey.currentState;
    if (nav != null && nav.mounted) {
      Future.delayed(const Duration(milliseconds: 400), () {
        final ready = App.navigatorKey.currentState;
        if (ready != null) action(ready);
      });
      return;
    }
    if (attempts >= 60) return;
    Future.delayed(const Duration(milliseconds: 500), () {
      _navigateWhenReady(action, attempts: attempts + 1);
    });
  }

  Future<void> dispose() async {
    await _subscription?.cancel();
    _subscription = null;
    _started = false;
  }
}
