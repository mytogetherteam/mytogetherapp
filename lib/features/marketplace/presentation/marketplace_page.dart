import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mytogetherapp/core/auth/auth_service.dart';
import 'package:mytogetherapp/core/localization/app_translations.dart';
import 'package:mytogetherapp/core/presentation/widgets/primary_gradient_button.dart';
import 'package:mytogetherapp/core/theme/app_colors.dart';
import 'package:mytogetherapp/core/theme/app_fonts.dart';
import 'package:mytogetherapp/core/utils/file_url_util.dart';
import 'package:phosphoricons_flutter/phosphoricons_flutter.dart';

import '../data/marketplace_post.dart';
import '../data/marketplace_repository.dart';
import 'marketplace_create_page.dart';
import 'marketplace_detail_page.dart';
import 'my_marketplace_posts_page.dart';
import 'widgets/marketplace_avatar.dart';

class MarketplacePage extends StatefulWidget {
  const MarketplacePage({super.key});

  @override
  State<MarketplacePage> createState() => _MarketplacePageState();
}

class _MasonryChunk {
  _MasonryChunk({required this.left, required this.right});

  final List<MarketplacePost> left;
  final List<MarketplacePost> right;

  factory _MasonryChunk.fromItems(
    List<MarketplacePost> items,
    double Function(MarketplacePost) aspectFor,
  ) {
    final left = <MarketplacePost>[];
    final right = <MarketplacePost>[];
    var leftWeight = 0.0;
    var rightWeight = 0.0;
    for (final post in items) {
      final weight = (1 / aspectFor(post)) + 0.35;
      if (leftWeight <= rightWeight) {
        left.add(post);
        leftWeight += weight;
      } else {
        right.add(post);
        rightWeight += weight;
      }
    }
    return _MasonryChunk(left: left, right: right);
  }

  bool replace(MarketplacePost updated) {
    for (var i = 0; i < left.length; i++) {
      if (left[i].id == updated.id) {
        left[i] = updated;
        return true;
      }
    }
    for (var i = 0; i < right.length; i++) {
      if (right[i].id == updated.id) {
        right[i] = updated;
        return true;
      }
    }
    return false;
  }
}

class _MarketplacePageState extends State<MarketplacePage> {
  static const int _pageSize = 12;
  static const double _prefetchThreshold = 420.0;
  static const List<double> _pinRatios = <double>[
    0.70,
    0.92,
    0.66,
    0.84,
    0.76,
    1.0,
  ];

  final _repository = MarketplaceRepository();
  final _scroll = ScrollController();
  final List<MarketplacePost> _posts = [];
  final List<_MasonryChunk> _chunks = [];
  final Set<int> _seenIds = {};
  final Set<int> _pendingLikes = {};
  final Map<int, int> _likeToken = {};

  CancelToken? _feedCancel;
  int _page = 1;
  int _generation = 0;
  bool _loading = true;
  bool _loadingMore = false;
  bool _loadMoreError = false;
  bool _hasMore = true;
  bool _isScrolled = false;
  String? _error;

  double _aspectFor(MarketplacePost post) =>
      post.photos.isEmpty ? 1.1 : _pinRatios[post.id % _pinRatios.length];

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
    _load(reset: true);
  }

  @override
  void dispose() {
    _feedCancel?.cancel();
    _scroll.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_scroll.hasClients) return;
    final pos = _scroll.position;
    final scrolled = pos.pixels > 115;
    if (scrolled != _isScrolled) {
      setState(() => _isScrolled = scrolled);
    }
    _maybePrefetchMore();
  }

  void _maybePrefetchMore() {
    if (!_scroll.hasClients) return;
    if (!_hasMore || _loadingMore || _loading || _loadMoreError) return;
    final pos = _scroll.position;
    if (pos.pixels >= pos.maxScrollExtent - _prefetchThreshold) {
      _load(reset: false);
    }
  }

  Future<void> _load({required bool reset}) async {
    if (!reset && (!_hasMore || _loadingMore || _loading)) return;
    final generation = reset ? ++_generation : _generation;
    if (reset) {
      _feedCancel?.cancel();
      _feedCancel = CancelToken();
      setState(() {
        _loading = true;
        _loadingMore = false;
        _loadMoreError = false;
        _error = null;
        _page = 1;
        _hasMore = true;
      });
    } else {
      _feedCancel ??= CancelToken();
      setState(() {
        _loadingMore = true;
        _loadMoreError = false;
      });
    }
    try {
      final page = reset ? 1 : _page;
      final result = await _repository.feed(
        page: page,
        size: _pageSize,
        cancelToken: _feedCancel,
      );
      if (!mounted || generation != _generation) return;
      setState(() {
        if (reset) {
          _posts.clear();
          _chunks.clear();
          _seenIds.clear();
        }
        final fresh = result.items
            .where((post) => _seenIds.add(post.id))
            .toList(growable: false);
        if (fresh.isNotEmpty) {
          _posts.addAll(fresh);
          _chunks.add(_MasonryChunk.fromItems(fresh, _aspectFor));
        }
        _hasMore = result.hasMore && (reset || fresh.isNotEmpty);
        _page = page + 1;
        _loading = false;
        _loadingMore = false;
        _loadMoreError = false;
        _error = null;
      });
      if (_hasMore) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && generation == _generation) _maybePrefetchMore();
        });
      }
    } catch (e) {
      if (e is DioException && e.type == DioExceptionType.cancel) return;
      if (!mounted || generation != _generation) return;
      setState(() {
        _loading = false;
        _loadingMore = false;
        if (reset && _posts.isEmpty) {
          _error = e.toString();
        } else {
          _loadMoreError = true;
        }
      });
    }
  }

  void _replacePost(MarketplacePost updated) {
    final index = _posts.indexWhere((item) => item.id == updated.id);
    if (index >= 0) _posts[index] = updated;
    for (final chunk in _chunks) {
      if (chunk.replace(updated)) break;
    }
  }

  Future<void> _openCreate() async {
    final created = await Navigator.push<bool>(
      context,
      MaterialPageRoute(builder: (_) => const MarketplaceCreatePage()),
    );
    if (created == true) _load(reset: true);
  }

  Future<void> _openMyPosts() async {
    final changed = await Navigator.push<bool>(
      context,
      MaterialPageRoute(builder: (_) => const MyMarketplacePostsPage()),
    );
    if (changed == true && mounted) _load(reset: true);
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
      _replacePost(
        _posts[index].copyWith(
          likedByMe: nextLiked,
          likeCount: (previousCount + (nextLiked ? 1 : -1)).clamp(0, 999999),
        ),
      );
    });
    try {
      final result = await _repository.toggleLike(post.id);
      if (!mounted || (_likeToken[post.id] ?? 0) != token) return;
      setState(() {
        final current = _posts.indexWhere((item) => item.id == post.id);
        if (current < 0) return;
        _replacePost(
          _posts[current].copyWith(
            likedByMe: result.liked,
            likeCount: result.likeCount,
          ),
        );
      });
    } catch (_) {
      if (!mounted || (_likeToken[post.id] ?? 0) != token) return;
      setState(() {
        final current = _posts.indexWhere((item) => item.id == post.id);
        if (current < 0) return;
        _replacePost(
          _posts[current].copyWith(
            likedByMe: previousLiked,
            likeCount: previousCount,
          ),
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
    setState(() => _replacePost(updated));
  }

  @override
  Widget build(BuildContext context) {
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: (_isScrolled
              ? SystemUiOverlayStyle.dark
              : SystemUiOverlayStyle.light)
          .copyWith(statusBarColor: Colors.transparent),
      child: Scaffold(
        backgroundColor: Colors.white,
        body: Stack(
          children: [
            NotificationListener<ScrollMetricsNotification>(
              onNotification: (notification) {
                final scrolled = notification.metrics.pixels > 115;
                if (scrolled != _isScrolled) {
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    if (mounted && scrolled != _isScrolled) {
                      setState(() => _isScrolled = scrolled);
                    }
                  });
                }
                return false;
              },
              child: RefreshIndicator(
                color: AppColors.primary,
                edgeOffset: MediaQuery.of(context).padding.top + 40,
                onRefresh: () => _load(reset: true),
                child: _buildBody(),
              ),
            ),
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: _buildFloatingTopBar(),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildFloatingTopBar() {
    final top = MediaQuery.of(context).padding.top;
    return AnimatedContainer(
      duration: const Duration(milliseconds: 250),
      padding: EdgeInsets.only(top: top, left: 12, right: 16),
      height: top + 56,
      decoration: BoxDecoration(
        color: _isScrolled ? Colors.white : Colors.transparent,
        border: _isScrolled
            ? Border(
                bottom: BorderSide(
                  color: Colors.black.withValues(alpha: 0.06),
                  width: 1,
                ),
              )
            : null,
      ),
      child: Row(
        children: [
          GestureDetector(
            onTap: () => Navigator.pop(context),
            child: Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: _isScrolled
                    ? Colors.transparent
                    : Colors.black.withValues(alpha: 0.3),
                shape: BoxShape.circle,
              ),
              child: Icon(
                PhosphorIconsRegular.arrowLeft,
                color: _isScrolled ? Colors.black : Colors.white,
                size: 22,
              ),
            ),
          ),
          Expanded(
            child: AnimatedOpacity(
              duration: const Duration(milliseconds: 200),
              opacity: _isScrolled ? 1.0 : 0.0,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Text(
                  context.tr('marketplace.title'),
                  style: AppFonts.poppins(
                    fontSize: 17,
                    fontWeight: FontWeight.w700,
                    color: Colors.black,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
          ),
          if (_isScrolled)
            GestureDetector(
              onTap: _openCreate,
              child: Container(
                width: 36,
                height: 36,
                decoration: const BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: AppColors.primaryGradient,
                ),
                child: const Icon(
                  Icons.add_rounded,
                  color: Colors.white,
                  size: 20,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildHeader() {
    final top = MediaQuery.of(context).padding.top;
    final isIOS = Theme.of(context).platform == TargetPlatform.iOS;
    final headerHeight = (isIOS ? 192.0 : 184.0) + top;

    return SizedBox(
      width: double.infinity,
      height: headerHeight,
      child: Stack(
        fit: StackFit.expand,
        children: [
          Image.asset(
            'assets/images/marketplace_header_bg.jpg',
            width: double.infinity,
            height: headerHeight,
            fit: BoxFit.cover,
            alignment: const Alignment(0, -0.2),
          ),
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                stops: const [0.0, 0.55, 1.0],
                colors: [
                  Colors.black.withValues(alpha: 0.34),
                  Colors.black.withValues(alpha: 0.14),
                  Colors.transparent,
                ],
              ),
            ),
          ),
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            height: 92,
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  stops: const [0.0, 0.58, 1.0],
                  colors: [
                    Colors.white.withValues(alpha: 0.0),
                    Colors.white.withValues(alpha: 0.8),
                    Colors.white,
                  ],
                ),
              ),
            ),
          ),
          Padding(
            padding: EdgeInsets.fromLTRB(16, top + 48, 16, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Spacer(),
                Text(
                  context.tr('marketplace.title'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppFonts.poppins(
                    color: Colors.white,
                    fontSize: 20,
                    fontWeight: FontWeight.w800,
                  ).copyWith(
                    shadows: [
                      Shadow(
                        offset: const Offset(0, 2),
                        blurRadius: 8,
                        color: Colors.black.withValues(alpha: 0.55),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  context.tr('marketplace.hero_sub'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppFonts.poppins(
                    color: Colors.white,
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                    height: 1.3,
                  ).copyWith(
                    shadows: [
                      Shadow(
                        offset: const Offset(0, 1.5),
                        blurRadius: 6,
                        color: Colors.black.withValues(alpha: 0.55),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 10),
                _SellStatusBar(
                  onTap: _openCreate,
                  onProfileTap: _openMyPosts,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBody() {
    if (_loading && _posts.isEmpty) {
      return CustomScrollView(
        controller: _scroll,
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          SliverToBoxAdapter(child: _buildHeader()),
          const SliverPadding(
            padding: EdgeInsets.fromLTRB(12, 8, 12, 24),
            sliver: SliverToBoxAdapter(
              child: _MasonrySkeleton(rowsPerColumn: 3),
            ),
          ),
        ],
      );
    }
    if (_error != null && _posts.isEmpty) {
      return CustomScrollView(
        controller: _scroll,
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          SliverToBoxAdapter(child: _buildHeader()),
          SliverFillRemaining(
            hasScrollBody: false,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(
                  Icons.wifi_off_rounded,
                  size: 48,
                  color: AppColors.primary.withValues(alpha: 0.45),
                ),
                const SizedBox(height: 12),
                TextButton(
                  onPressed: () => _load(reset: true),
                  child: Text(context.tr('common.retry')),
                ),
              ],
            ),
          ),
        ],
      );
    }
    if (_posts.isEmpty) {
      return CustomScrollView(
        controller: _scroll,
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          SliverToBoxAdapter(child: _buildHeader()),
          SliverFillRemaining(
            hasScrollBody: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(28, 36, 28, 32),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Container(
                    width: 80,
                    height: 80,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: AppColors.primary.withValues(alpha: 0.08),
                    ),
                    child: const Icon(
                      Icons.auto_awesome_rounded,
                      size: 40,
                      color: AppColors.primary,
                    ),
                  ),
                  const SizedBox(height: 18),
                  Text(
                    context.tr('marketplace.empty_title'),
                    textAlign: TextAlign.center,
                    style: AppFonts.poppins(
                      fontSize: 18.5,
                      fontWeight: FontWeight.w800,
                      color: const Color(0xFF111827),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    context.tr('marketplace.empty_sub'),
                    textAlign: TextAlign.center,
                    style: AppFonts.poppins(
                      fontSize: 13.5,
                      color: const Color(0xFF6B7280),
                      height: 1.5,
                    ),
                  ),
                  const SizedBox(height: 22),
                  PrimaryGradientButton(
                    width: 210,
                    height: 46,
                    borderRadius: BorderRadius.circular(999),
                    onPressed: _openCreate,
                    child: Text(
                      context.tr('marketplace.sell'),
                      style: AppFonts.poppins(
                        fontWeight: FontWeight.w700,
                        fontSize: 14,
                        color: Colors.white,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      );
    }

    return CustomScrollView(
      controller: _scroll,
      physics: const AlwaysScrollableScrollPhysics(),
      slivers: [
        SliverToBoxAdapter(child: _buildHeader()),
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
          sliver: SliverList.builder(
            itemCount: _chunks.length,
            itemBuilder: (context, chunkIndex) {
              final chunk = _chunks[chunkIndex];
              final isLastChunk = chunkIndex == _chunks.length - 1;
              return Padding(
                padding: EdgeInsets.only(bottom: isLastChunk ? 16 : 18),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Column(
                        children: [
                          for (var i = 0; i < chunk.left.length; i++)
                            Padding(
                              padding: EdgeInsets.only(
                                bottom: i < chunk.left.length - 1 ? 18 : 0,
                              ),
                              child: _PinterestPin(
                                key: ValueKey(chunk.left[i].id),
                                post: chunk.left[i],
                                aspectRatio: _aspectFor(chunk.left[i]),
                                onTap: () => _open(chunk.left[i]),
                                onLike: () => _like(chunk.left[i]),
                              ),
                            ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        children: [
                          for (var i = 0; i < chunk.right.length; i++)
                            Padding(
                              padding: EdgeInsets.only(
                                bottom: i < chunk.right.length - 1 ? 18 : 0,
                              ),
                              child: _PinterestPin(
                                key: ValueKey(chunk.right[i].id),
                                post: chunk.right[i],
                                aspectRatio: _aspectFor(chunk.right[i]),
                                onTap: () => _open(chunk.right[i]),
                                onLike: () => _like(chunk.right[i]),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
        ),
        if (_loadingMore)
          const SliverPadding(
            padding: EdgeInsets.fromLTRB(12, 2, 12, 32),
            sliver: SliverToBoxAdapter(
              child: _MasonrySkeleton(rowsPerColumn: 1),
            ),
          )
        else if (_loadMoreError)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.only(bottom: 32),
              child: Center(
                child: TextButton.icon(
                  onPressed: () => _load(reset: false),
                  icon: const Icon(
                    Icons.refresh_rounded,
                    size: 18,
                    color: AppColors.primary,
                  ),
                  label: Text(
                    context.tr('common.retry'),
                    style: AppFonts.poppins(
                      color: AppColors.primary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ),
          )
        else
          const SliverToBoxAdapter(child: SizedBox(height: 24)),
      ],
    );
  }
}

class _SellStatusBar extends StatelessWidget {
  const _SellStatusBar({required this.onTap, required this.onProfileTap});

  final VoidCallback onTap;
  final VoidCallback onProfileTap;

  @override
  Widget build(BuildContext context) {
    final avatarResolved = FileUrlUtil.resolve(AuthService().currentUser?.avatarUrl);

    return Container(
      height: 44,
      padding: const EdgeInsets.only(left: 6, right: 10),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.94),
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: Colors.white),
        boxShadow: [
          BoxShadow(
            color: const Color(0xFF0F172A).withValues(alpha: 0.08),
            blurRadius: 12,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Row(
        children: [
          GestureDetector(
            onTap: onProfileTap,
            behavior: HitTestBehavior.opaque,
            child: Padding(
              padding: const EdgeInsets.all(4),
              child: Container(
                width: 32,
                height: 32,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: const Color(0xFFF3F4F6),
                  border: Border.all(
                    color: AppColors.primary.withValues(alpha: 0.35),
                    width: 1.3,
                  ),
                ),
                clipBehavior: Clip.antiAlias,
                child: avatarResolved.isNotEmpty
                    ? CachedNetworkImage(
                        imageUrl: avatarResolved,
                        fit: BoxFit.cover,
                        errorWidget: (_, _, _) => const Icon(
                          PhosphorIcons.userFill,
                          size: 16,
                          color: Color(0xFF6B7280),
                        ),
                      )
                    : const Icon(
                        PhosphorIcons.userFill,
                        size: 16,
                        color: Color(0xFF6B7280),
                      ),
              ),
            ),
          ),
          Expanded(
            child: GestureDetector(
              onTap: onTap,
              behavior: HitTestBehavior.opaque,
              child: SizedBox(
                height: 44,
                child: Row(
                  children: [
                    const SizedBox(width: 6),
                    const Icon(
                      PhosphorIcons.notePencil,
                      size: 17,
                      color: AppColors.primary,
                    ),
                    const SizedBox(width: 7),
                    Expanded(
                      child: Text(
                        context.tr('marketplace.sell'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppFonts.poppins(
                          color: const Color(0xFF475569),
                          fontSize: 13.5,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                    const Padding(
                      padding: EdgeInsets.only(right: 4),
                      child: Icon(
                        PhosphorIcons.images,
                        size: 19,
                        color: Color(0xFF64748B),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _PinterestPin extends StatefulWidget {
  const _PinterestPin({
    super.key,
    required this.post,
    required this.aspectRatio,
    required this.onTap,
    required this.onLike,
  });

  final MarketplacePost post;
  final double aspectRatio;
  final VoidCallback onTap;
  final VoidCallback onLike;

  @override
  State<_PinterestPin> createState() => _PinterestPinState();
}

class _PinterestPinState extends State<_PinterestPin> {
  Timer? _timer;
  int _index = 0;

  MarketplacePost get post => widget.post;

  @override
  void initState() {
    super.initState();
    _schedule();
  }

  @override
  void didUpdateWidget(covariant _PinterestPin oldWidget) {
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

    return RepaintBoundary(
      child: GestureDetector(
        onTap: widget.onTap,
        onTapDown: (_) => _hold(true),
        onTapUp: (_) => _hold(false),
        onTapCancel: () => _hold(false),
        behavior: HitTestBehavior.opaque,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            AspectRatio(
              aspectRatio: widget.aspectRatio,
              child: Container(
                decoration: BoxDecoration(
                  color: const Color(0xFFF3F4F6),
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(
                    color: Colors.black.withValues(alpha: 0.05),
                    width: 0.8,
                  ),
                ),
                clipBehavior: Clip.antiAlias,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    photo == null
                        ? const ColoredBox(
                            color: Color(0xFFF3F4F6),
                            child: Icon(
                              Icons.image_outlined,
                              color: Color(0xFF9CA3AF),
                              size: 32,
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
                    if (post.priceLabel != null || photos.length > 1)
                      const IgnorePointer(
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              colors: [
                                Color(0x00000000),
                                Color(0x00000000),
                                Color(0x52000000),
                              ],
                              stops: [0.0, 0.68, 1.0],
                            ),
                          ),
                        ),
                      ),
                    if (photos.length > 1)
                      Positioned(
                        top: 8,
                        left: 8,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.black.withValues(alpha: 0.56),
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            '${showIndex + 1}/${photos.length}',
                            style: AppFonts.poppins(
                              fontSize: 10,
                              fontWeight: FontWeight.w700,
                              color: Colors.white,
                              height: 1.1,
                            ),
                          ),
                        ),
                      ),
                    Positioned(
                      top: 8,
                      right: 8,
                      child: GestureDetector(
                        onTap: widget.onLike,
                        behavior: HitTestBehavior.opaque,
                        child: Container(
                          padding: EdgeInsets.symmetric(
                            horizontal: post.likeCount > 0 ? 8 : 6.5,
                            vertical: 6,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.white.withValues(alpha: 0.92),
                            borderRadius: BorderRadius.circular(999),
                            boxShadow: [
                              BoxShadow(
                                color: Colors.black.withValues(alpha: 0.12),
                                blurRadius: 8,
                                offset: const Offset(0, 2),
                              ),
                            ],
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                post.likedByMe
                                    ? Icons.favorite_rounded
                                    : Icons.favorite_border_rounded,
                                size: 14.5,
                                color: post.likedByMe
                                    ? AppColors.primary
                                    : const Color(0xFF374151),
                              ),
                              if (post.likeCount > 0) ...[
                                const SizedBox(width: 3.5),
                                Text(
                                  '${post.likeCount}',
                                  style: AppFonts.poppins(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w700,
                                    color: post.likedByMe
                                        ? AppColors.primary
                                        : const Color(0xFF374151),
                                    height: 1.0,
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                    ),
                    if (post.priceLabel != null)
                      Positioned(
                        left: 8,
                        bottom: 8,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 9,
                            vertical: 4.5,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.black.withValues(alpha: 0.68),
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            post.priceLabel!,
                            style: AppFonts.poppins(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              color: Colors.white,
                              height: 1.1,
                            ),
                          ),
                        ),
                      ),
                    if (photos.length > 1)
                      Positioned(
                        right: 8,
                        bottom: 11,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            for (var i = 0; i < photos.length; i++)
                              AnimatedContainer(
                                duration: const Duration(milliseconds: 220),
                                margin: const EdgeInsets.only(left: 3),
                                width: i == showIndex ? 10 : 4.5,
                                height: 4.5,
                                decoration: BoxDecoration(
                                  color: Colors.white.withValues(
                                    alpha: i == showIndex ? 1 : 0.52,
                                  ),
                                  borderRadius: BorderRadius.circular(4),
                                ),
                              ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 7, 4, 0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    post.description,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: AppFonts.poppins(
                      fontSize: 12.5,
                      height: 1.32,
                      fontWeight: FontWeight.w600,
                      color: const Color(0xFF111827),
                    ),
                  ),
                  const SizedBox(height: 5),
                  Row(
                    children: [
                      MarketplaceAvatar(
                        name: post.authorName,
                        avatarUrl: post.authorAvatarUrl,
                        userId: post.authorId,
                        size: 18,
                      ),
                      const SizedBox(width: 5),
                      Expanded(
                        child: Text(
                          post.authorName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppFonts.poppins(
                            fontSize: 11,
                            color: const Color(0xFF6B7280),
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                      if (post.commentCount > 0) ...[
                        const SizedBox(width: 4),
                        const Icon(
                          Icons.chat_bubble_outline_rounded,
                          size: 11,
                          color: Color(0xFF9CA3AF),
                        ),
                        const SizedBox(width: 2),
                        Text(
                          '${post.commentCount}',
                          style: AppFonts.poppins(
                            fontSize: 10.5,
                            fontWeight: FontWeight.w600,
                            color: const Color(0xFF6B7280),
                          ),
                        ),
                      ],
                      const SizedBox(width: 5),
                      Text(
                        context.relativeTime(post.createdAt),
                        style: AppFonts.poppins(
                          fontSize: 10,
                          color: const Color(0xFF9CA3AF),
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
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
        memCacheWidth: 480,
        fadeInDuration: const Duration(milliseconds: 180),
        placeholder: (_, _) => const ColoredBox(color: Color(0xFFF1F5F9)),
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

class _MasonrySkeleton extends StatefulWidget {
  const _MasonrySkeleton({required this.rowsPerColumn});

  final int rowsPerColumn;

  @override
  State<_MasonrySkeleton> createState() => _MasonrySkeletonState();
}

class _MasonrySkeletonState extends State<_MasonrySkeleton>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1300),
    )..repeat(reverse: true);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    const leftRatios = <double>[0.72, 0.92, 0.68];
    const rightRatios = <double>[0.86, 0.68, 0.94];

    return AnimatedBuilder(
      animation: _controller,
      builder: (context, _) {
        final tone = Color.lerp(
          const Color(0xFFEAEEF3),
          const Color(0xFFF6F8FA),
          _controller.value,
        )!;
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Column(
                children: [
                  for (var i = 0; i < widget.rowsPerColumn; i++)
                    Padding(
                      padding: EdgeInsets.only(
                        bottom: i < widget.rowsPerColumn - 1 ? 18 : 0,
                      ),
                      child: _SkeletonPin(
                        aspectRatio: leftRatios[i % leftRatios.length],
                        color: tone,
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                children: [
                  for (var i = 0; i < widget.rowsPerColumn; i++)
                    Padding(
                      padding: EdgeInsets.only(
                        bottom: i < widget.rowsPerColumn - 1 ? 18 : 0,
                      ),
                      child: _SkeletonPin(
                        aspectRatio: rightRatios[i % rightRatios.length],
                        color: tone,
                      ),
                    ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}

class _SkeletonPin extends StatelessWidget {
  const _SkeletonPin({required this.aspectRatio, required this.color});

  final double aspectRatio;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        AspectRatio(
          aspectRatio: aspectRatio,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: color,
              borderRadius: BorderRadius.circular(18),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 8, 4, 0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                height: 12,
                width: double.infinity,
                decoration: BoxDecoration(
                  color: color,
                  borderRadius: BorderRadius.circular(6),
                ),
              ),
              const SizedBox(height: 6),
              Container(
                height: 12,
                width: 96,
                decoration: BoxDecoration(
                  color: color,
                  borderRadius: BorderRadius.circular(6),
                ),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Container(
                    width: 18,
                    height: 18,
                    decoration: BoxDecoration(
                      color: color,
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Container(
                    height: 10,
                    width: 64,
                    decoration: BoxDecoration(
                      color: color,
                      borderRadius: BorderRadius.circular(5),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }
}
