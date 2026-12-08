import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:mytogetherapp/core/localization/app_translations.dart';
import 'package:mytogetherapp/core/theme/app_colors.dart';
import 'package:mytogetherapp/core/theme/app_fonts.dart';

import '../data/marketplace_post.dart';
import '../data/marketplace_repository.dart';
import 'marketplace_create_page.dart';
import 'marketplace_detail_page.dart';

class MarketplacePage extends StatefulWidget {
  const MarketplacePage({super.key});

  @override
  State<MarketplacePage> createState() => _MarketplacePageState();
}

class _MarketplacePageState extends State<MarketplacePage> {
  final _repository = MarketplaceRepository();
  final _scroll = ScrollController();
  final List<MarketplacePost> _posts = [];
  int _page = 1;
  int _generation = 0;
  bool _loading = true;
  bool _loadingMore = false;
  bool _hasMore = true;
  String? _error;
  final Set<int> _pendingLikes = {};
  final Map<int, int> _likeToken = {};

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
    _load(reset: true);
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_hasMore || _loadingMore || _loading) return;
    if (_scroll.position.pixels > _scroll.position.maxScrollExtent - 280) {
      _load(reset: false);
    }
  }

  Future<void> _load({required bool reset}) async {
    final generation = reset ? ++_generation : _generation;
    if (reset) {
      setState(() {
        _loading = true;
        _loadingMore = false;
        _error = null;
        _page = 1;
        _hasMore = true;
      });
    } else {
      setState(() => _loadingMore = true);
    }
    try {
      final page = reset ? 1 : _page;
      final items = await _repository.feed(page: page, size: 12);
      if (!mounted || generation != _generation) return;
      setState(() {
        if (reset) {
          _posts
            ..clear()
            ..addAll(items);
        } else {
          final seen = _posts.map((p) => p.id).toSet();
          _posts.addAll(items.where((p) => seen.add(p.id)));
        }
        _hasMore = items.length >= 12;
        _page = page + 1;
        _loading = false;
        _loadingMore = false;
        _error = null;
      });
    } catch (e) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _loading = false;
        _loadingMore = false;
        _error = e.toString();
      });
    }
  }

  Future<void> _openCreate() async {
    final created = await Navigator.push<bool>(
      context,
      MaterialPageRoute(builder: (_) => const MarketplaceCreatePage()),
    );
    if (created == true) _load(reset: true);
  }

  Future<void> _like(MarketplacePost post) async {
    if (!_pendingLikes.add(post.id)) return;
    final index = _posts.indexWhere((item) => item.id == post.id);
    if (index < 0) {
      _pendingLikes.remove(post.id);
      return;
    }
    final token = _likeToken[post.id] ?? 0;
    final nextLiked = !post.likedByMe;
    final previousLiked = post.likedByMe;
    final previousCount = post.likeCount;
    setState(() {
      _posts[index] = _posts[index].copyWith(
        likedByMe: nextLiked,
        likeCount: (previousCount + (nextLiked ? 1 : -1)).clamp(0, 999999),
      );
    });
    try {
      final result = await _repository.toggleLike(post.id);
      if (!mounted || (_likeToken[post.id] ?? 0) != token) return;
      setState(() {
        final current = _posts.indexWhere((item) => item.id == post.id);
        if (current < 0) return;
        _posts[current] = _posts[current].copyWith(
          likedByMe: result.liked,
          likeCount: result.likeCount,
        );
      });
    } catch (_) {
      if (!mounted || (_likeToken[post.id] ?? 0) != token) return;
      setState(() {
        final current = _posts.indexWhere((item) => item.id == post.id);
        if (current < 0) return;
        _posts[current] = _posts[current].copyWith(
          likedByMe: previousLiked,
          likeCount: previousCount,
        );
      });
    } finally {
      _pendingLikes.remove(post.id);
    }
  }

  Future<void> _open(MarketplacePost post) async {
    _likeToken[post.id] = (_likeToken[post.id] ?? 0) + 1;
    final updated = await Navigator.push<MarketplacePost>(
      context,
      MaterialPageRoute(
        builder: (_) => MarketplaceDetailPage(postId: post.id, initial: post),
      ),
    );
    if (!mounted || updated == null) return;
    setState(() {
      final index = _posts.indexWhere((item) => item.id == updated.id);
      if (index >= 0) _posts[index] = updated;
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.white,
      appBar: AppBar(
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.white,
        elevation: 0,
        title: Text(
          context.tr('marketplace.title'),
          style: AppFonts.poppins(fontWeight: FontWeight.w700, fontSize: 18),
        ),
      ),
      floatingActionButton: Material(
        color: Colors.transparent,
        child: Ink(
          decoration: BoxDecoration(
            gradient: AppColors.primaryGradient,
            borderRadius: BorderRadius.circular(18),
            boxShadow: [
              BoxShadow(
                color: AppColors.primary.withValues(alpha: 0.32),
                blurRadius: 14,
                offset: const Offset(0, 6),
              ),
            ],
          ),
          child: InkWell(
            onTap: _openCreate,
            borderRadius: BorderRadius.circular(18),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(
                    Icons.add_a_photo_outlined,
                    color: Colors.white,
                    size: 20,
                  ),
                  const SizedBox(width: 8),
                  Text(
                    context.tr('marketplace.sell'),
                    style: AppFonts.poppins(
                      fontWeight: FontWeight.w600,
                      color: Colors.white,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
      body: RefreshIndicator(
        color: AppColors.primary,
        onRefresh: () => _load(reset: true),
        child: _buildBody(),
      ),
    );
  }

  Widget _buildBody() {
    if (_loading && _posts.isEmpty) {
      return const Center(
        child: CircularProgressIndicator(color: AppColors.primary),
      );
    }
    if (_error != null && _posts.isEmpty) {
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: [
          const SizedBox(height: 120),
          Icon(
            Icons.wifi_off_rounded,
            size: 48,
            color: AppColors.primary.withValues(alpha: 0.45),
          ),
          const SizedBox(height: 12),
          Center(
            child: TextButton(
              onPressed: () => _load(reset: true),
              child: Text(context.tr('common.retry')),
            ),
          ),
        ],
      );
    }
    if (_posts.isEmpty) {
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(32, 96, 32, 32),
        children: [
          Icon(Icons.storefront_rounded, size: 64, color: AppColors.primary),
          const SizedBox(height: 16),
          Text(
            context.tr('marketplace.empty_title'),
            textAlign: TextAlign.center,
            style: AppFonts.poppins(fontSize: 18, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 8),
          Text(
            context.tr('marketplace.empty_sub'),
            textAlign: TextAlign.center,
            style: AppFonts.poppins(
              fontSize: 14,
              color: Colors.grey.shade600,
              height: 1.4,
            ),
          ),
        ],
      );
    }
    return CustomScrollView(
      controller: _scroll,
      physics: const AlwaysScrollableScrollPhysics(),
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
          sliver: SliverGrid(
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 2,
              mainAxisSpacing: 14,
              crossAxisSpacing: 12,
              childAspectRatio: 0.56,
            ),
            delegate: SliverChildBuilderDelegate(
              (context, index) => _PostCard(
                post: _posts[index],
                onTap: () => _open(_posts[index]),
                onLike: () => _like(_posts[index]),
              ),
              childCount: _posts.length,
            ),
          ),
        ),
        if (_loadingMore)
          const SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.only(bottom: 96),
              child: Center(
                child: CircularProgressIndicator(color: AppColors.primary),
              ),
            ),
          )
        else
          const SliverToBoxAdapter(child: SizedBox(height: 88)),
      ],
    );
  }
}

class _PostCard extends StatefulWidget {
  const _PostCard({
    required this.post,
    required this.onTap,
    required this.onLike,
  });

  final MarketplacePost post;
  final VoidCallback onTap;
  final VoidCallback onLike;

  @override
  State<_PostCard> createState() => _PostCardState();
}

class _PostCardState extends State<_PostCard> {
  Timer? _timer;
  int _index = 0;

  MarketplacePost get post => widget.post;

  @override
  void initState() {
    super.initState();
    _schedule();
  }

  @override
  void didUpdateWidget(covariant _PostCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.post.id != post.id ||
        oldWidget.post.photos.length != post.photos.length) {
      _index = 0;
      _schedule();
    }
  }

  @override
  void deactivate() {
    _timer?.cancel();
    super.deactivate();
  }

  @override
  void activate() {
    super.activate();
    _arm(const Duration(milliseconds: 3200));
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _arm(Duration delay) {
    _timer?.cancel();
    if (post.photos.length < 2) return;
    _timer = Timer(delay, _advance);
  }

  void _schedule() {
    _arm(Duration(milliseconds: 2600 + (post.id % 5) * 400));
  }

  void _advance() {
    if (!mounted || post.photos.length < 2) return;
    if (TickerMode.valuesOf(context).enabled) {
      setState(() => _index = (_index + 1) % post.photos.length);
    }
    _arm(const Duration(milliseconds: 3200));
  }

  void _hold(bool down) {
    if (down) {
      _timer?.cancel();
    } else {
      _arm(const Duration(milliseconds: 3200));
    }
  }

  @override
  Widget build(BuildContext context) {
    final photos = post.photos;
    final showIndex = photos.isEmpty ? 0 : _index.clamp(0, photos.length - 1);
    final photo = photos.isEmpty ? null : photos[showIndex];
    final upcoming = photos.length < 2
        ? null
        : photos[(showIndex + 1) % photos.length];
    return Material(
      color: Colors.white,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(color: AppColors.primary.withValues(alpha: 0.12)),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: InkWell(
              onTap: widget.onTap,
              onTapDown: (_) => _hold(true),
              onTapUp: (_) => _hold(false),
              onTapCancel: () => _hold(false),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        photo == null
                            ? ColoredBox(
                                color: AppColors.primary.withValues(
                                  alpha: 0.08,
                                ),
                                child: Icon(
                                  Icons.image_outlined,
                                  color: AppColors.primary.withValues(
                                    alpha: 0.55,
                                  ),
                                  size: 36,
                                ),
                              )
                            : AnimatedSwitcher(
                                duration: const Duration(milliseconds: 420),
                                switchInCurve: Curves.easeOut,
                                switchOutCurve: Curves.easeIn,
                                child: _CoverImage(
                                  key: ValueKey(photo),
                                  url: photo,
                                ),
                              ),
                        if (upcoming != null)
                          Offstage(child: _CoverImage(url: upcoming)),
                        if (post.priceLabel != null)
                          Positioned(
                            left: 8,
                            bottom: 8,
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 4,
                              ),
                              decoration: BoxDecoration(
                                gradient: AppColors.primaryGradient,
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: Text(
                                post.priceLabel!,
                                style: AppFonts.poppins(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w700,
                                  color: Colors.white,
                                  height: 1.1,
                                ),
                              ),
                            ),
                          ),
                        if (photos.length > 1) ...[
                          Positioned(
                            top: 8,
                            right: 8,
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 3,
                              ),
                              decoration: BoxDecoration(
                                color: Colors.black.withValues(alpha: 0.55),
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Text(
                                '${showIndex + 1}/${photos.length}',
                                style: AppFonts.poppins(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w700,
                                  color: Colors.white,
                                  height: 1.1,
                                ),
                              ),
                            ),
                          ),
                          Positioned(
                            left: 0,
                            right: 0,
                            bottom: post.priceLabel == null ? 8 : 34,
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                    vertical: 4,
                                  ),
                                  decoration: BoxDecoration(
                                    color: Colors.black.withValues(alpha: 0.45),
                                    borderRadius: BorderRadius.circular(10),
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      for (var i = 0; i < photos.length; i++)
                                        AnimatedContainer(
                                          duration: const Duration(
                                            milliseconds: 220,
                                          ),
                                          margin: const EdgeInsets.symmetric(
                                            horizontal: 2,
                                          ),
                                          width: i == showIndex ? 12 : 5,
                                          height: 5,
                                          decoration: BoxDecoration(
                                            color: Colors.white.withValues(
                                              alpha: i == showIndex ? 1 : 0.55,
                                            ),
                                            borderRadius: BorderRadius.circular(
                                              5,
                                            ),
                                          ),
                                        ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(10, 8, 10, 0),
                    child: Text(
                      post.description,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: AppFonts.poppins(
                        fontSize: 13,
                        height: 1.3,
                        fontWeight: FontWeight.w600,
                        color: Colors.black87,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(10, 8, 10, 10),
            child: Row(
              children: [
                Expanded(
                  child: GestureDetector(
                    onTap: widget.onTap,
                    behavior: HitTestBehavior.opaque,
                    child: Text(
                      post.authorName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppFonts.poppins(
                        fontSize: 11,
                        color: Colors.grey.shade600,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                ),
                Material(
                  color: post.likedByMe
                      ? AppColors.primary.withValues(alpha: 0.12)
                      : const Color(0xFFF4F6F8),
                  borderRadius: BorderRadius.circular(20),
                  child: InkWell(
                    onTap: widget.onLike,
                    borderRadius: BorderRadius.circular(20),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 8,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            post.likedByMe
                                ? Icons.favorite_rounded
                                : Icons.favorite_border_rounded,
                            size: 16,
                            color: post.likedByMe
                                ? AppColors.primary
                                : Colors.grey.shade700,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            '${post.likeCount}',
                            style: AppFonts.poppins(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              color: post.likedByMe
                                  ? AppColors.primary
                                  : Colors.grey.shade700,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _CoverImage extends StatelessWidget {
  const _CoverImage({super.key, required this.url});

  final String url;

  @override
  Widget build(BuildContext context) {
    return SizedBox.expand(
      child: CachedNetworkImage(
        imageUrl: url,
        fit: BoxFit.cover,
        fadeInDuration: const Duration(milliseconds: 180),
        placeholder: (_, _) =>
            ColoredBox(color: AppColors.primary.withValues(alpha: 0.06)),
        errorWidget: (_, _, _) => ColoredBox(
          color: AppColors.primary.withValues(alpha: 0.08),
          child: Icon(
            Icons.image_not_supported_outlined,
            color: AppColors.primary.withValues(alpha: 0.55),
          ),
        ),
      ),
    );
  }
}
