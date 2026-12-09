import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:mytogetherapp/core/auth/auth_service.dart';
import 'package:mytogetherapp/core/localization/app_translations.dart';
import 'package:mytogetherapp/core/presentation/widgets/full_screen_image_viewer.dart';
import 'package:mytogetherapp/core/presentation/widgets/gradient_text.dart';
import 'package:mytogetherapp/core/theme/app_colors.dart';
import 'package:mytogetherapp/core/theme/app_fonts.dart';

import '../data/marketplace_post.dart';
import '../data/marketplace_repository.dart';
import 'marketplace_create_page.dart';
import 'widgets/marketplace_avatar.dart';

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
  final _commentFocus = FocusNode();
  final _gallery = PageController();
  final _scroll = ScrollController();
  final _commentsAnchor = GlobalKey();
  int _photoIndex = 0;
  MarketplacePost? _post;
  List<MarketplaceComment> _comments = [];
  bool _loading = true;
  bool _sending = false;
  bool _liking = false;
  bool _commentsFailed = false;
  int _likeEpoch = 0;
  int _commentEpoch = 0;
  int _postEpoch = 0;

  @override
  void initState() {
    super.initState();
    _post = widget.initial;
    _load();
  }

  @override
  void dispose() {
    _comment.dispose();
    _commentFocus.dispose();
    _gallery.dispose();
    _scroll.dispose();
    super.dispose();
  }

  bool get _mine {
    final authorId = _post?.authorId;
    final mine = AuthService().currentUser?.id;
    return authorId != null && mine != null && authorId == mine;
  }

  Future<void> _load() async {
    final likeEpoch = _likeEpoch;
    final commentEpoch = _commentEpoch;
    final postEpoch = _postEpoch;
    MarketplacePost? loaded;
    List<MarketplaceComment>? comments;
    var commentsFailed = false;
    try {
      loaded = await _repository.one(widget.postId);
    } catch (_) {}
    try {
      comments = await _repository.comments(widget.postId);
    } catch (_) {
      commentsFailed = true;
    }
    if (!mounted) return;
    if (loaded == null && _post == null) {
      setState(() {
        _loading = false;
        if (commentsFailed) _commentsFailed = true;
      });
      return;
    }
    final displayed = postEpoch == _postEpoch ? (loaded ?? _post) : _post;
    final photoCount = displayed?.photos.length ?? 0;
    final resetGallery = photoCount == 0 || _photoIndex >= photoCount;
    setState(() {
      if (loaded != null && postEpoch == _postEpoch) {
        var next = loaded;
        final current = _post;
        if (current != null && likeEpoch != _likeEpoch) {
          next = next.copyWith(
            likedByMe: current.likedByMe,
            likeCount: current.likeCount,
          );
        }
        if (current != null && commentEpoch != _commentEpoch) {
          next = next.copyWith(commentCount: current.commentCount);
        }
        _post = next;
      }
      if (commentEpoch == _commentEpoch) {
        if (comments != null) {
          _comments = comments;
          _commentsFailed = false;
        } else if (commentsFailed) {
          _commentsFailed = true;
        }
      }
      if (resetGallery) _photoIndex = 0;
      _loading = false;
    });
    if (resetGallery && photoCount > 0 && _gallery.hasClients) {
      _gallery.jumpToPage(0);
    }
  }

  Future<void> _like() async {
    final post = _post;
    if (post == null || _liking) return;
    _liking = true;
    _likeEpoch++;
    final nextLiked = !post.likedByMe;
    final previousLiked = post.likedByMe;
    final previousCount = post.likeCount;
    setState(() {
      _post = post.copyWith(
        likedByMe: nextLiked,
        likeCount: (previousCount + (nextLiked ? 1 : -1)).clamp(0, 999999),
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
      if (!mounted) return;
      setState(() {
        _post = (_post ?? post).copyWith(
          likedByMe: previousLiked,
          likeCount: previousCount,
        );
      });
    } finally {
      _liking = false;
    }
  }

  Future<void> _edit() async {
    final post = _post;
    if (post == null) return;
    final changed = await Navigator.push<Object>(
      context,
      MaterialPageRoute(builder: (_) => MarketplaceCreatePage(post: post)),
    );
    if (!mounted || changed == null) return;
    if (changed is MarketplacePost) {
      _postEpoch++;
      final count = changed.photos.length;
      final resetGallery = count == 0 || _photoIndex >= count;
      setState(() {
        _post = changed;
        if (resetGallery) _photoIndex = 0;
      });
      if (resetGallery && count > 0 && _gallery.hasClients) {
        _gallery.jumpToPage(0);
      }
      return;
    }
    if (changed == true) _load();
  }

  Future<void> _sendComment() async {
    final text = _comment.text.trim();
    if (text.isEmpty || _sending) return;
    setState(() => _sending = true);
    try {
      await _repository.addComment(widget.postId, text);
    } catch (_) {
      if (!mounted) return;
      setState(() => _sending = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.tr('marketplace.comment_failed'))),
      );
      return;
    }
    if (!mounted) return;
    _comment.clear();
    List<MarketplaceComment>? comments;
    try {
      comments = await _repository.comments(widget.postId);
    } catch (_) {
      comments = null;
    }
    if (!mounted) return;
    _commentEpoch++;
    setState(() {
      _sending = false;
      if (comments != null) {
        _comments = comments;
      } else {
        final currentUser = AuthService().currentUser;
        final name = currentUser?.fullName.trim() ?? '';
        _comments = [
          MarketplaceComment(
            id: 0,
            content: text,
            authorId: currentUser?.id,
            authorName: name.isEmpty ? 'MyTogether' : name,
            authorAvatarUrl: currentUser?.avatarUrl,
          ),
          ..._comments,
        ];
      }
      final post = _post;
      if (post != null) {
        _post = post.copyWith(commentCount: post.commentCount + 1);
      }
    });
    _commentFocus.unfocus();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final target = _commentsAnchor.currentContext;
      if (!mounted || target == null) return;
      Scrollable.ensureVisible(
        target,
        duration: const Duration(milliseconds: 250),
        curve: Curves.easeOut,
        alignment: 0,
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final post = _post;
    final keyboard = MediaQuery.viewInsetsOf(context).bottom;
    final topPadding = MediaQuery.paddingOf(context).top;
    final hasPhotos = post != null && post.photos.isNotEmpty;

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) {
        if (didPop) return;
        Navigator.of(context).pop(_post);
      },
      child: Scaffold(
        backgroundColor: Colors.white,
        resizeToAvoidBottomInset: false,
        body: Stack(
          children: [
            post == null
                ? Center(
                    child: _loading
                        ? const CircularProgressIndicator(
                            color: AppColors.primary,
                          )
                        : TextButton(
                            onPressed: () {
                              setState(() => _loading = true);
                              _load();
                            },
                            child: Text(context.tr('common.retry')),
                          ),
                  )
                : Column(
                    children: [
                      Expanded(
                        child: Container(
                          color: Colors.white,
                          child: ListView(
                            controller: _scroll,
                            keyboardDismissBehavior:
                                ScrollViewKeyboardDismissBehavior.onDrag,
                            padding: EdgeInsets.only(
                              top: hasPhotos ? 0 : topPadding + 56,
                            ),
                            children: [
                              _Gallery(
                                post: post,
                                controller: _gallery,
                                index: _photoIndex,
                                topInset: topPadding,
                                onChanged: (index) =>
                                    setState(() => _photoIndex = index),
                              ),
                              _ProductInfoSection(post: post),
                              Container(
                                height: 8,
                                color: const Color(0xFFF5F6FA),
                              ),
                              Padding(
                                padding: const EdgeInsets.fromLTRB(
                                  16,
                                  18,
                                  16,
                                  10,
                                ),
                                child: Row(
                                  children: [
                                    Text(
                                      context.tr('marketplace.comments'),
                                      style: AppFonts.poppins(
                                        fontWeight: FontWeight.w700,
                                        fontSize: 15.5,
                                        color: const Color(0xFF111827),
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    Text(
                                      '${post.commentCount}',
                                      style: AppFonts.poppins(
                                        fontWeight: FontWeight.w600,
                                        fontSize: 13.5,
                                        color: const Color(0xFF6B7280),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              if (_loading && _comments.isEmpty)
                                const Padding(
                                  padding: EdgeInsets.all(24),
                                  child: Center(
                                    child: CircularProgressIndicator(
                                      color: AppColors.primary,
                                    ),
                                  ),
                                )
                              else if (_commentsFailed && _comments.isEmpty)
                                Center(
                                  child: TextButton(
                                    onPressed: _load,
                                    child: Text(context.tr('common.retry')),
                                  ),
                                )
                              else if (_comments.isEmpty)
                                InkWell(
                                  onTap: _commentFocus.requestFocus,
                                  child: Padding(
                                    padding: const EdgeInsets.fromLTRB(
                                      16,
                                      16,
                                      16,
                                      28,
                                    ),
                                    child: Text(
                                      context.tr('marketplace.no_comments'),
                                      style: AppFonts.poppins(
                                        color: const Color(0xFF9CA3AF),
                                        height: 1.45,
                                        fontSize: 13.5,
                                      ),
                                    ),
                                  ),
                                )
                              else
                                for (var i = 0; i < _comments.length; i++) ...[
                                  Padding(
                                    key: i == 0 ? _commentsAnchor : null,
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 16,
                                      vertical: 12,
                                    ),
                                    child: _CommentRow(comment: _comments[i]),
                                  ),
                                  if (i < _comments.length - 1)
                                    const Padding(
                                      padding: EdgeInsets.only(
                                        left: 58,
                                        right: 16,
                                      ),
                                      child: Divider(
                                        height: 1,
                                        color: Color(0xFFF3F4F6),
                                      ),
                                    ),
                                ],
                              const SizedBox(height: 20),
                            ],
                          ),
                        ),
                      ),
                      Padding(
                        padding: EdgeInsets.only(bottom: keyboard),
                        child: _Composer(
                          controller: _comment,
                          focusNode: _commentFocus,
                          sending: _sending,
                          includeSafeArea: keyboard == 0,
                          hint: context.tr('marketplace.comment_hint'),
                          onSend: _sendComment,
                        ),
                      ),
                    ],
                  ),
            Positioned(
              top: topPadding + 8,
              left: 12,
              right: 12,
              child: Row(
                children: [
                  GestureDetector(
                    onTap: () => Navigator.of(context).pop(_post),
                    child: Container(
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(
                        color: hasPhotos
                            ? Colors.black.withValues(alpha: 0.36)
                            : const Color(0xFFF3F4F6),
                        shape: BoxShape.circle,
                      ),
                      child: Icon(
                        Icons.arrow_back_rounded,
                        color: hasPhotos
                            ? Colors.white
                            : const Color(0xFF111827),
                        size: 22,
                      ),
                    ),
                  ),
                  const Spacer(),
                  if (_mine) ...[
                    GestureDetector(
                      onTap: _edit,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          color: hasPhotos
                              ? Colors.black.withValues(alpha: 0.36)
                              : AppColors.primary.withValues(alpha: 0.1),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          context.tr('marketplace.edit'),
                          style: AppFonts.poppins(
                            fontWeight: FontWeight.w700,
                            fontSize: 13,
                            color: hasPhotos ? Colors.white : AppColors.primary,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                  ],
                  if (post != null)
                    GestureDetector(
                      onTap: _like,
                      behavior: HitTestBehavior.opaque,
                      child: Container(
                        height: 40,
                        padding: EdgeInsets.symmetric(
                          horizontal: post.likeCount > 0 ? 12 : 10,
                        ),
                        decoration: BoxDecoration(
                          color: hasPhotos
                              ? Colors.white.withValues(alpha: 0.92)
                              : const Color(0xFFF3F4F6),
                          borderRadius: BorderRadius.circular(999),
                          boxShadow: hasPhotos
                              ? [
                                  BoxShadow(
                                    color: Colors.black.withValues(alpha: 0.14),
                                    blurRadius: 10,
                                    offset: const Offset(0, 3),
                                  ),
                                ]
                              : null,
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              post.likedByMe
                                  ? Icons.favorite_rounded
                                  : Icons.favorite_border_rounded,
                              size: 19,
                              color: post.likedByMe
                                  ? AppColors.primary
                                  : const Color(0xFF374151),
                            ),
                            if (post.likeCount > 0) ...[
                              const SizedBox(width: 5),
                              Text(
                                '${post.likeCount}',
                                style: AppFonts.poppins(
                                  fontSize: 12.5,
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
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Gallery extends StatelessWidget {
  const _Gallery({
    required this.post,
    required this.controller,
    required this.index,
    required this.topInset,
    required this.onChanged,
  });

  final MarketplacePost post;
  final PageController controller;
  final int index;
  final double topInset;
  final ValueChanged<int> onChanged;

  void _openViewer(BuildContext context, int initialIndex) {
    if (post.photos.isEmpty) return;
    Navigator.of(context).push(
      PageRouteBuilder(
        opaque: false,
        barrierColor: Colors.black,
        barrierDismissible: true,
        pageBuilder: (context, animation, secondaryAnimation) =>
            FullScreenImageViewer(
              imageUrls: post.photos,
              initialIndex: initialIndex,
              heroTagPrefix: 'marketplace_${post.id}_',
            ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (post.photos.isEmpty) return const SizedBox.shrink();
    final height = 380.0 + topInset;

    return SizedBox(
      height: height,
      width: double.infinity,
      child: Stack(
        fit: StackFit.expand,
        children: [
          ColoredBox(
            color: const Color(0xFFF3F4F6),
            child: PageView.builder(
              controller: controller,
              itemCount: post.photos.length,
              onPageChanged: onChanged,
              itemBuilder: (context, photoIndex) {
                final url = post.photos[photoIndex];
                return GestureDetector(
                  onTap: () => _openViewer(context, photoIndex),
                  child: Hero(
                    tag: 'marketplace_${post.id}_$photoIndex',
                    child: CachedNetworkImage(
                      imageUrl: url,
                      fit: BoxFit.cover,
                      width: double.infinity,
                      height: height,
                    ),
                  ),
                );
              },
            ),
          ),
          const IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Color(0x42000000),
                    Color(0x00000000),
                    Color(0x00000000),
                  ],
                  stops: [0.0, 0.24, 1.0],
                ),
              ),
            ),
          ),
          if (post.photos.length > 1) ...[
            const IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      Color(0x00000000),
                      Color(0x00000000),
                      Color(0x40000000),
                    ],
                    stops: [0.0, 0.72, 1.0],
                  ),
                ),
              ),
            ),
            Positioned(
              right: 14,
              bottom: 12,
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 9,
                  vertical: 4,
                ),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.56),
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  '${index + 1}/${post.photos.length}',
                  style: AppFonts.poppins(
                    color: Colors.white,
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    height: 1.1,
                  ),
                ),
              ),
            ),
            Positioned(
              left: 0,
              right: 0,
              bottom: 12,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 5,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.42),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (var i = 0; i < post.photos.length; i++)
                          AnimatedContainer(
                            duration: const Duration(milliseconds: 220),
                            margin: const EdgeInsets.symmetric(horizontal: 3),
                            width: i == index ? 16 : 6,
                            height: 6,
                            decoration: BoxDecoration(
                              color: Colors.white.withValues(
                                alpha: i == index ? 1.0 : 0.48,
                              ),
                              borderRadius: BorderRadius.circular(6),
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
    );
  }
}

class _ProductInfoSection extends StatelessWidget {
  const _ProductInfoSection({required this.post});

  final MarketplacePost post;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              MarketplaceAvatar(
                name: post.authorName,
                avatarUrl: post.authorAvatarUrl,
                userId: post.authorId,
                size: 40,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      post.authorName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppFonts.poppins(
                        fontWeight: FontWeight.w700,
                        fontSize: 14.5,
                        color: const Color(0xFF111827),
                        height: 1.2,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      context.relativeTime(post.createdAt),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppFonts.poppins(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w500,
                        color: const Color(0xFF9CA3AF),
                        height: 1.2,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 10),
              if (post.priceLabel != null)
                GradientText(
                  post.priceLabel!,
                  style: AppFonts.poppins(
                    fontSize: 22,
                    fontWeight: FontWeight.w800,
                    height: 1.15,
                  ),
                )
              else
                GradientText(
                  context.tr('marketplace.asking_price'),
                  style: AppFonts.poppins(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    height: 1.15,
                  ),
                ),
            ],
          ),
          const SizedBox(height: 14),
          Text(
            post.description,
            style: GoogleFonts.notoSansMyanmar(
              fontSize: 13,
              height: 1.5,
              color: Colors.black87,
              fontWeight: FontWeight.w400,
            ),
          ),
        ],
      ),
    );
  }
}

class _CommentRow extends StatelessWidget {
  const _CommentRow({required this.comment});

  final MarketplaceComment comment;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        MarketplaceAvatar(
          name: comment.authorName,
          avatarUrl: comment.authorAvatarUrl,
          userId: comment.authorId,
          size: 32,
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                comment.authorName,
                style: AppFonts.poppins(
                  fontWeight: FontWeight.w700,
                  fontSize: 12.5,
                  color: const Color(0xFF111827),
                ),
              ),
              const SizedBox(height: 2),
              Text(
                comment.content,
                style: AppFonts.poppins(
                  fontSize: 13.5,
                  height: 1.45,
                  color: const Color(0xFF374151),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _Composer extends StatelessWidget {
  const _Composer({
    required this.controller,
    required this.focusNode,
    required this.sending,
    required this.includeSafeArea,
    required this.hint,
    required this.onSend,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final bool sending;
  final bool includeSafeArea;
  final String hint;
  final VoidCallback onSend;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: const BoxDecoration(
        color: Colors.white,
        border: Border(top: BorderSide(color: Color(0xFFEAECEF))),
      ),
      child: SafeArea(
        top: false,
        bottom: includeSafeArea,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(
                child: TextField(
                  controller: controller,
                  focusNode: focusNode,
                  minLines: 1,
                  maxLines: 4,
                  maxLength: 1000,
                  buildCounter:
                      (
                        context, {
                        required currentLength,
                        required isFocused,
                        maxLength,
                      }) => null,
                  textInputAction: TextInputAction.send,
                  onSubmitted: (_) => onSend(),
                  style: AppFonts.poppins(
                    fontSize: 13.5,
                    color: const Color(0xFF111827),
                  ),
                  decoration: InputDecoration(
                    hintText: hint,
                    hintStyle: AppFonts.poppins(
                      color: const Color(0xFF9CA3AF),
                      fontSize: 13,
                    ),
                    filled: true,
                    fillColor: const Color(0xFFF5F6FA),
                    isDense: true,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 12,
                    ),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(24),
                      borderSide: BorderSide.none,
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(24),
                      borderSide: const BorderSide(color: Color(0xFFE5E7EB)),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(24),
                      borderSide: const BorderSide(
                        color: AppColors.primary,
                        width: 1.4,
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              GestureDetector(
                onTap: sending ? null : onSend,
                child: Container(
                  width: 42,
                  height: 42,
                  decoration: BoxDecoration(
                    gradient: sending
                        ? AppColors.primaryGradientDisabled
                        : AppColors.primaryGradient,
                    shape: BoxShape.circle,
                  ),
                  child: Icon(
                    sending
                        ? Icons.hourglass_top_rounded
                        : Icons.send_rounded,
                    color: Colors.white,
                    size: 19,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
