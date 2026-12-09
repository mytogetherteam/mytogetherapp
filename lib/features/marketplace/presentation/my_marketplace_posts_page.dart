import 'package:cached_network_image/cached_network_image.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:mytogetherapp/core/localization/app_translations.dart';
import 'package:mytogetherapp/core/presentation/widgets/gradient_text.dart';
import 'package:mytogetherapp/core/presentation/widgets/primary_gradient_button.dart';
import 'package:mytogetherapp/core/theme/app_colors.dart';
import 'package:mytogetherapp/core/theme/app_fonts.dart';
import 'package:phosphoricons_flutter/phosphoricons_flutter.dart';

import '../data/marketplace_post.dart';
import '../data/marketplace_repository.dart';
import 'marketplace_create_page.dart';
import 'marketplace_detail_page.dart';

class MyMarketplacePostsPage extends StatefulWidget {
  const MyMarketplacePostsPage({super.key});

  @override
  State<MyMarketplacePostsPage> createState() => _MyMarketplacePostsPageState();
}

class _MyMarketplacePostsPageState extends State<MyMarketplacePostsPage> {
  static const int _pageSize = 12;
  static const double _prefetchThreshold = 360.0;

  final _repository = MarketplaceRepository();
  final _scroll = ScrollController();
  final List<MarketplacePost> _posts = [];
  final Set<int> _seenIds = {};
  final Set<int> _deletingIds = {};

  CancelToken? _cancelToken;
  int _page = 1;
  int _generation = 0;
  bool _loading = true;
  bool _loadingMore = false;
  bool _loadMoreError = false;
  bool _hasMore = true;
  bool _changed = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
    _load(reset: true);
  }

  @override
  void dispose() {
    _cancelToken?.cancel();
    _scroll.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_scroll.hasClients) return;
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
      _cancelToken?.cancel();
      _cancelToken = CancelToken();
      setState(() {
        _loading = true;
        _loadingMore = false;
        _loadMoreError = false;
        _error = null;
        _page = 1;
        _hasMore = true;
      });
    } else {
      _cancelToken ??= CancelToken();
      setState(() {
        _loadingMore = true;
        _loadMoreError = false;
      });
    }

    try {
      final page = reset ? 1 : _page;
      final result = await _repository.mine(
        page: page,
        size: _pageSize,
        cancelToken: _cancelToken,
      );
      if (!mounted || generation != _generation) return;

      setState(() {
        if (reset) {
          _posts.clear();
          _seenIds.clear();
        }
        final fresh = result.items
            .where((post) => _seenIds.add(post.id))
            .toList(growable: false);
        if (fresh.isNotEmpty) {
          _posts.addAll(fresh);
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

  Future<void> _openCreate() async {
    final created = await Navigator.push<bool>(
      context,
      MaterialPageRoute(builder: (_) => const MarketplaceCreatePage()),
    );
    if (created == true && mounted) {
      _changed = true;
      _load(reset: true);
    }
  }

  Future<void> _openDetail(MarketplacePost post) async {
    final updated = await Navigator.push<MarketplacePost>(
      context,
      MaterialPageRoute(
        builder: (_) => MarketplaceDetailPage(postId: post.id, initial: post),
      ),
    );
    if (!mounted || updated == null) return;
    final idx = _posts.indexWhere((item) => item.id == updated.id);
    if (idx >= 0) {
      setState(() {
        _posts[idx] = updated;
        _changed = true;
      });
    }
  }

  Future<void> _openEdit(MarketplacePost post) async {
    final updated = await Navigator.push<MarketplacePost>(
      context,
      MaterialPageRoute(builder: (_) => MarketplaceCreatePage(post: post)),
    );
    if (!mounted || updated == null) return;
    final idx = _posts.indexWhere((item) => item.id == updated.id);
    if (idx >= 0) {
      setState(() {
        _posts[idx] = updated;
        _changed = true;
      });
    }
  }

  Future<void> _confirmDelete(MarketplacePost post) async {
    if (_deletingIds.contains(post.id)) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: Colors.white,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Text(
          context.tr('marketplace.delete_title'),
          style: AppFonts.poppins(
            fontSize: 16.5,
            fontWeight: FontWeight.w700,
            color: const Color(0xFF111827),
          ),
        ),
        content: Text(
          context.tr('marketplace.delete_confirm'),
          style: AppFonts.poppins(
            fontSize: 13.5,
            height: 1.45,
            color: const Color(0xFF4B5563),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(
              context.tr('common.cancel'),
              style: AppFonts.poppins(
                fontWeight: FontWeight.w600,
                color: const Color(0xFF6B7280),
              ),
            ),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(
              context.tr('common.delete'),
              style: AppFonts.poppins(
                fontWeight: FontWeight.w700,
                color: const Color(0xFFEF4444),
              ),
            ),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _deletingIds.add(post.id));
    try {
      await _repository.delete(post.id);
      if (!mounted) return;
      setState(() {
        _deletingIds.remove(post.id);
        _posts.removeWhere((item) => item.id == post.id);
        _seenIds.remove(post.id);
        _changed = true;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(context.tr('marketplace.deleted')),
          behavior: SnackBarBehavior.floating,
        ),
      );
      if (_hasMore && _posts.length < _pageSize) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _maybePrefetchMore();
        });
      }
    } catch (_) {
      if (!mounted) return;
      setState(() => _deletingIds.remove(post.id));
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(context.tr('marketplace.delete_failed')),
          behavior: SnackBarBehavior.floating,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) Navigator.of(context).pop(_changed);
      },
      child: Scaffold(
        backgroundColor: const Color(0xFFFAFAFC),
        appBar: AppBar(
          backgroundColor: Colors.white,
          surfaceTintColor: Colors.white,
          elevation: 0,
          leading: IconButton(
            icon: const Icon(
              PhosphorIconsRegular.arrowLeft,
              color: Color(0xFF111827),
              size: 22,
            ),
            onPressed: () => Navigator.of(context).pop(_changed),
          ),
          title: Text(
            context.tr('marketplace.my_posts'),
            style: AppFonts.poppins(
              fontSize: 17,
              fontWeight: FontWeight.w700,
              color: const Color(0xFF111827),
            ),
          ),
          bottom: PreferredSize(
            preferredSize: const Size.fromHeight(1),
            child: Container(height: 1, color: const Color(0xFFEAECEF)),
          ),
          actions: [
            Padding(
              padding: const EdgeInsets.only(right: 14),
              child: Center(
                child: GestureDetector(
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
              ),
            ),
          ],
        ),
        body: RefreshIndicator(
          color: AppColors.primary,
          onRefresh: () => _load(reset: true),
          child: _buildBody(),
        ),
      ),
    );
  }

  Widget _buildBody() {
    if (_loading && _posts.isEmpty) {
      return ListView(
        controller: _scroll,
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 24),
        children: const [_MyPostsSkeleton(itemCount: 6)],
      );
    }

    if (_error != null && _posts.isEmpty) {
      return ListView(
        controller: _scroll,
        physics: const AlwaysScrollableScrollPhysics(),
        children: [
          SizedBox(
            height: MediaQuery.of(context).size.height * 0.65,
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
                  child: Text(
                    context.tr('common.retry'),
                    style: AppFonts.poppins(
                      color: AppColors.primary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      );
    }

    if (_posts.isEmpty) {
      return ListView(
        controller: _scroll,
        physics: const AlwaysScrollableScrollPhysics(),
        children: [
          SizedBox(
            height: MediaQuery.of(context).size.height * 0.68,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 32),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Container(
                    width: 78,
                    height: 78,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: AppColors.primary.withValues(alpha: 0.08),
                    ),
                    child: const Icon(
                      PhosphorIconsRegular.layout,
                      size: 36,
                      color: AppColors.primary,
                    ),
                  ),
                  const SizedBox(height: 18),
                  Text(
                    context.tr('marketplace.my_posts_empty_title'),
                    textAlign: TextAlign.center,
                    style: AppFonts.poppins(
                      fontSize: 17.5,
                      fontWeight: FontWeight.w700,
                      color: const Color(0xFF111827),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    context.tr('marketplace.my_posts_empty_sub'),
                    textAlign: TextAlign.center,
                    style: AppFonts.poppins(
                      fontSize: 13.5,
                      height: 1.5,
                      color: const Color(0xFF6B7280),
                    ),
                  ),
                  const SizedBox(height: 22),
                  PrimaryGradientButton(
                    width: 200,
                    height: 44,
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

    final footerCount = (_loadingMore || _loadMoreError) ? 1 : 0;

    return ListView.builder(
      controller: _scroll,
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 28),
      itemCount: _posts.length + footerCount,
      itemBuilder: (context, index) {
        if (index == _posts.length) {
          if (_loadingMore) {
            return const Padding(
              padding: EdgeInsets.only(top: 2),
              child: _MyPostsSkeleton(itemCount: 2),
            );
          }
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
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
          );
        }

        final post = _posts[index];
        final deleting = _deletingIds.contains(post.id);
        return Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: _MyPostListCard(
            key: ValueKey(post.id),
            post: post,
            deleting: deleting,
            onTap: () => _openDetail(post),
            onEdit: () => _openEdit(post),
            onDelete: () => _confirmDelete(post),
          ),
        );
      },
    );
  }
}

class _MyPostListCard extends StatelessWidget {
  const _MyPostListCard({
    super.key,
    required this.post,
    required this.deleting,
    required this.onTap,
    required this.onEdit,
    required this.onDelete,
  });

  final MarketplacePost post;
  final bool deleting;
  final VoidCallback onTap;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final cover = post.photos.isEmpty ? null : post.photos.first;

    return RepaintBoundary(
      child: Opacity(
        opacity: deleting ? 0.5 : 1,
        child: Material(
          color: Colors.white,
          borderRadius: BorderRadius.circular(16),
          child: InkWell(
            onTap: deleting ? null : onTap,
            borderRadius: BorderRadius.circular(16),
            child: Container(
              padding: const EdgeInsets.all(11),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: const Color(0xFFECEEF3)),
                boxShadow: [
                  BoxShadow(
                    color: const Color(0xFF0F172A).withValues(alpha: 0.03),
                    blurRadius: 10,
                    offset: const Offset(0, 3),
                  ),
                ],
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(12),
                    child: SizedBox(
                      width: 88,
                      height: 88,
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          cover == null
                              ? const ColoredBox(
                                  color: Color(0xFFF3F4F6),
                                  child: Icon(
                                    Icons.image_outlined,
                                    color: Color(0xFF9CA3AF),
                                    size: 28,
                                  ),
                                )
                              : CachedNetworkImage(
                                  imageUrl: cover,
                                  fit: BoxFit.cover,
                                  memCacheWidth: 264,
                                  fadeInDuration: const Duration(
                                    milliseconds: 160,
                                  ),
                                  placeholder: (_, _) =>
                                      const ColoredBox(color: Color(0xFFF1F5F9)),
                                  errorWidget: (_, _, _) => ColoredBox(
                                    color: AppColors.primary.withValues(
                                      alpha: 0.08,
                                    ),
                                    child: Icon(
                                      Icons.image_not_supported_outlined,
                                      size: 24,
                                      color: AppColors.primary.withValues(
                                        alpha: 0.55,
                                      ),
                                    ),
                                  ),
                                ),
                          if (post.photos.length > 1)
                            Positioned(
                              right: 5,
                              bottom: 5,
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 6,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  color: Colors.black.withValues(alpha: 0.62),
                                  borderRadius: BorderRadius.circular(999),
                                ),
                                child: Text(
                                  '${post.photos.length}',
                                  style: AppFonts.poppins(
                                    fontSize: 10,
                                    fontWeight: FontWeight.w700,
                                    color: Colors.white,
                                    height: 1.1,
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: 88),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            post.description,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: GoogleFonts.notoSansMyanmar(
                              fontSize: 13,
                              height: 1.42,
                              color: Colors.black87,
                              fontWeight: FontWeight.w400,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  if (post.priceLabel != null) ...[
                                    GradientText(
                                      post.priceLabel!,
                                      gradient: AppColors.primaryGradient,
                                      style: AppFonts.poppins(
                                        fontSize: 14,
                                        fontWeight: FontWeight.w800,
                                        height: 1.1,
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                  ],
                                  Expanded(
                                    child: Text(
                                      context.relativeTime(post.createdAt),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: AppFonts.poppins(
                                        fontSize: 11,
                                        color: const Color(0xFF9CA3AF),
                                        fontWeight: FontWeight.w500,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 4),
                              Row(
                                children: [
                                  Icon(
                                    post.likedByMe
                                        ? Icons.favorite_rounded
                                        : Icons.favorite_border_rounded,
                                    size: 14,
                                    color: post.likedByMe
                                        ? AppColors.primary
                                        : const Color(0xFF9CA3AF),
                                  ),
                                  const SizedBox(width: 3),
                                  Text(
                                    '${post.likeCount}',
                                    style: AppFonts.poppins(
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w600,
                                      color: const Color(0xFF6B7280),
                                    ),
                                  ),
                                  const SizedBox(width: 12),
                                  const Icon(
                                    Icons.chat_bubble_outline_rounded,
                                    size: 13,
                                    color: Color(0xFF9CA3AF),
                                  ),
                                  const SizedBox(width: 3),
                                  Text(
                                    '${post.commentCount}',
                                    style: AppFonts.poppins(
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w600,
                                      color: const Color(0xFF6B7280),
                                    ),
                                  ),
                                  const Spacer(),
                                  _CardMiniAction(
                                    icon: Icons.edit_outlined,
                                    color: const Color(0xFF4B5563),
                                    onTap: deleting ? null : onEdit,
                                  ),
                                  const SizedBox(width: 6),
                                  _CardMiniAction(
                                    icon: Icons.delete_outline_rounded,
                                    color: const Color(0xFFEF4444),
                                    onTap: deleting ? null : onDelete,
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _CardMiniAction extends StatelessWidget {
  const _CardMiniAction({
    required this.icon,
    required this.color,
    required this.onTap,
  });

  final IconData icon;
  final Color color;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: Container(
        width: 28,
        height: 28,
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.08),
          shape: BoxShape.circle,
        ),
        child: Icon(icon, size: 15, color: color),
      ),
    );
  }
}

class _MyPostsSkeleton extends StatefulWidget {
  const _MyPostsSkeleton({required this.itemCount});

  final int itemCount;

  @override
  State<_MyPostsSkeleton> createState() => _MyPostsSkeletonState();
}

class _MyPostsSkeletonState extends State<_MyPostsSkeleton>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1250),
    )..repeat(reverse: true);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, _) {
        final tone = Color.lerp(
          const Color(0xFFEAEEF3),
          const Color(0xFFF6F8FA),
          _controller.value,
        )!;
        return Column(
          children: [
            for (var i = 0; i < widget.itemCount; i++)
              Container(
                margin: const EdgeInsets.only(bottom: 12),
                padding: const EdgeInsets.all(11),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: const Color(0xFFECEEF3)),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      width: 88,
                      height: 88,
                      decoration: BoxDecoration(
                        color: tone,
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: SizedBox(
                        height: 88,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Container(
                              height: 12,
                              width: double.infinity,
                              decoration: BoxDecoration(
                                color: tone,
                                borderRadius: BorderRadius.circular(6),
                              ),
                            ),
                            const SizedBox(height: 7),
                            Container(
                              height: 12,
                              width: 150,
                              decoration: BoxDecoration(
                                color: tone,
                                borderRadius: BorderRadius.circular(6),
                              ),
                            ),
                            const Spacer(),
                            Container(
                              height: 13,
                              width: 72,
                              decoration: BoxDecoration(
                                color: tone,
                                borderRadius: BorderRadius.circular(6),
                              ),
                            ),
                            const SizedBox(height: 8),
                            Row(
                              children: [
                                Container(
                                  height: 10,
                                  width: 44,
                                  decoration: BoxDecoration(
                                    color: tone,
                                    borderRadius: BorderRadius.circular(5),
                                  ),
                                ),
                                const SizedBox(width: 12),
                                Container(
                                  height: 10,
                                  width: 44,
                                  decoration: BoxDecoration(
                                    color: tone,
                                    borderRadius: BorderRadius.circular(5),
                                  ),
                                ),
                                const Spacer(),
                                Container(
                                  width: 26,
                                  height: 26,
                                  decoration: BoxDecoration(
                                    color: tone,
                                    shape: BoxShape.circle,
                                  ),
                                ),
                                const SizedBox(width: 6),
                                Container(
                                  width: 26,
                                  height: 26,
                                  decoration: BoxDecoration(
                                    color: tone,
                                    shape: BoxShape.circle,
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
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
