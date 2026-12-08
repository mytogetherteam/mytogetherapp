import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:mytogetherapp/core/localization/app_translations.dart';
import 'package:mytogetherapp/core/presentation/widgets/gradient_text.dart';
import 'package:mytogetherapp/core/theme/app_colors.dart';
import 'package:mytogetherapp/core/theme/app_fonts.dart';

import '../data/marketplace_post.dart';
import '../data/marketplace_repository.dart';

class MarketplaceDetailPage extends StatefulWidget {
  const MarketplaceDetailPage({super.key, required this.postId, this.initial});

  final int postId;
  final MarketplacePost? initial;

  @override
  State<MarketplaceDetailPage> createState() => _MarketplaceDetailPageState();
}

class _MarketplaceDetailPageState extends State<MarketplaceDetailPage> {
  final _repository = MarketplaceRepository();
  final _comment = TextEditingController();
  final _gallery = PageController();
  int _photoIndex = 0;
  MarketplacePost? _post;
  List<MarketplaceComment> _comments = [];
  bool _loading = true;
  bool _sending = false;

  @override
  void initState() {
    super.initState();
    _post = widget.initial;
    _load();
  }

  @override
  void dispose() {
    _comment.dispose();
    _gallery.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final results = await Future.wait([
        _repository.one(widget.postId),
        _repository.comments(widget.postId),
      ]);
      if (!mounted) return;
      setState(() {
        _post = results[0] as MarketplacePost;
        _comments = results[1] as List<MarketplaceComment>;
        if (_photoIndex >= (_post?.photos.length ?? 0)) _photoIndex = 0;
        _loading = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _like() async {
    final post = _post;
    if (post == null) return;
    final nextLiked = !post.likedByMe;
    setState(() {
      _post = post.copyWith(
        likedByMe: nextLiked,
        likeCount: post.likeCount + (nextLiked ? 1 : -1),
      );
    });
    try {
      final result = await _repository.toggleLike(post.id);
      if (!mounted) return;
      setState(() {
        _post = (_post ?? post).copyWith(
          likedByMe: result.liked,
          likeCount: result.likeCount,
        );
      });
    } catch (_) {
      if (mounted) setState(() => _post = post);
    }
  }

  Future<void> _sendComment() async {
    final text = _comment.text.trim();
    if (text.isEmpty || _sending) return;
    setState(() => _sending = true);
    try {
      await _repository.addComment(widget.postId, text);
      _comment.clear();
      final comments = await _repository.comments(widget.postId);
      if (!mounted) return;
      setState(() {
        _comments = comments;
        _sending = false;
        final post = _post;
        if (post != null) {
          _post = post.copyWith(commentCount: comments.length);
        }
      });
    } catch (_) {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final post = _post;
    return Scaffold(
      backgroundColor: Colors.white,
      appBar: AppBar(
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.white,
        elevation: 0,
        title: Text(
          post?.authorName ?? context.tr('marketplace.title'),
          style: AppFonts.poppins(fontWeight: FontWeight.w700, fontSize: 16),
        ),
      ),
      body: post == null
          ? Center(
              child: _loading
                  ? const CircularProgressIndicator()
                  : TextButton(
                      onPressed: () {
                        setState(() => _loading = true);
                        _load();
                      },
                      child: const Text('Retry'),
                    ),
            )
          : Column(
              children: [
                Expanded(
                  child: ListView(
                    children: [
                      if (post.photos.isEmpty)
                        const SizedBox(height: 24)
                      else ...[
                        SizedBox(
                          height: 360,
                          child: PageView.builder(
                            controller: _gallery,
                            itemCount: post.photos.length,
                            onPageChanged: (index) => setState(() => _photoIndex = index),
                            itemBuilder: (context, index) {
                              return ColoredBox(
                                color: AppColors.primary.withValues(alpha: 0.04),
                                child: CachedNetworkImage(
                                  imageUrl: post.photos[index],
                                  fit: BoxFit.contain,
                                  width: double.infinity,
                                  height: 360,
                                ),
                              );
                            },
                          ),
                        ),
                        if (post.photos.length > 1) ...[
                          const SizedBox(height: 10),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              for (var i = 0; i < post.photos.length; i++)
                                AnimatedContainer(
                                  duration: const Duration(milliseconds: 180),
                                  margin: const EdgeInsets.symmetric(horizontal: 3),
                                  width: i == _photoIndex ? 16 : 6,
                                  height: 6,
                                  decoration: BoxDecoration(
                                    color: i == _photoIndex
                                        ? AppColors.primary
                                        : AppColors.primary.withValues(alpha: 0.25),
                                    borderRadius: BorderRadius.circular(6),
                                  ),
                                ),
                            ],
                          ),
                          const SizedBox(height: 10),
                          SizedBox(
                            height: 64,
                            child: ListView.separated(
                              scrollDirection: Axis.horizontal,
                              padding: const EdgeInsets.symmetric(horizontal: 20),
                              itemCount: post.photos.length,
                              separatorBuilder: (_, _) => const SizedBox(width: 8),
                              itemBuilder: (context, index) {
                                final selected = index == _photoIndex;
                                return GestureDetector(
                                  onTap: () {
                                    _gallery.animateToPage(
                                      index,
                                      duration: const Duration(milliseconds: 220),
                                      curve: Curves.easeOut,
                                    );
                                  },
                                  child: Container(
                                    width: 64,
                                    decoration: BoxDecoration(
                                      borderRadius: BorderRadius.circular(12),
                                      border: Border.all(
                                        color: selected
                                            ? AppColors.primary
                                            : AppColors.primary.withValues(alpha: 0.15),
                                        width: selected ? 2 : 1,
                                      ),
                                    ),
                                    clipBehavior: Clip.antiAlias,
                                    child: CachedNetworkImage(
                                      imageUrl: post.photos[index],
                                      fit: BoxFit.cover,
                                    ),
                                  ),
                                );
                              },
                            ),
                          ),
                        ],
                      ],
                      Padding(
                        padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if (post.priceLabel != null)
                              GradientText(
                                post.priceLabel!,
                                style: AppFonts.poppins(
                                  fontSize: 24,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            const SizedBox(height: 8),
                            Text(
                              post.description,
                              style: AppFonts.poppins(fontSize: 16, height: 1.45),
                            ),
                            const SizedBox(height: 14),
                            InkWell(
                              onTap: _like,
                              borderRadius: BorderRadius.circular(20),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(vertical: 4),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      post.likedByMe ? Icons.favorite : Icons.favorite_border,
                                      color: post.likedByMe ? AppColors.primary : Colors.black87,
                                    ),
                                    const SizedBox(width: 6),
                                    Text(
                                      '${post.likeCount}',
                                      style: AppFonts.poppins(fontWeight: FontWeight.w600),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                            const SizedBox(height: 18),
                            Text(
                              context.tr('marketplace.comments'),
                              style: AppFonts.poppins(fontWeight: FontWeight.w700, fontSize: 15),
                            ),
                            const SizedBox(height: 8),
                            if (_loading && _comments.isEmpty)
                              const Padding(
                                padding: EdgeInsets.all(12),
                                child: Center(child: CircularProgressIndicator()),
                              )
                            else if (_comments.isEmpty)
                              Text(
                                context.tr('marketplace.no_comments'),
                                style: AppFonts.poppins(color: Colors.grey.shade600, height: 1.35),
                              )
                            else
                              for (final comment in _comments)
                                Padding(
                                  padding: const EdgeInsets.only(bottom: 12),
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        comment.authorName,
                                        style: AppFonts.poppins(
                                          fontWeight: FontWeight.w600,
                                          fontSize: 13,
                                        ),
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        comment.content,
                                        style: AppFonts.poppins(fontSize: 14, height: 1.35),
                                      ),
                                    ],
                                  ),
                                ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                SafeArea(
                  top: false,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
                    child: Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: _comment,
                            textInputAction: TextInputAction.send,
                            onSubmitted: (_) => _sendComment(),
                            decoration: InputDecoration(
                              hintText: context.tr('marketplace.comment_hint'),
                              filled: true,
                              fillColor: AppColors.primary.withValues(alpha: 0.05),
                              contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(24),
                                borderSide: BorderSide(
                                  color: AppColors.primary.withValues(alpha: 0.16),
                                ),
                              ),
                              enabledBorder: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(24),
                                borderSide: BorderSide(
                                  color: AppColors.primary.withValues(alpha: 0.16),
                                ),
                              ),
                              focusedBorder: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(24),
                                borderSide: const BorderSide(color: AppColors.primary, width: 1.4),
                              ),
                            ),
                          ),
                        ),
                        IconButton(
                          onPressed: _sending ? null : _sendComment,
                          icon: Icon(Icons.send_rounded, color: AppColors.primary),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
    );
  }
}
