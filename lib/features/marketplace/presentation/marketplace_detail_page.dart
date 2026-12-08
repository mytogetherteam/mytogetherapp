import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:mytogetherapp/core/auth/auth_service.dart';
import 'package:mytogetherapp/core/localization/app_translations.dart';
import 'package:mytogetherapp/core/theme/app_colors.dart';
import 'package:mytogetherapp/core/theme/app_fonts.dart';

import '../data/marketplace_post.dart';
import '../data/marketplace_repository.dart';
import 'marketplace_create_page.dart';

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
        final name = AuthService().currentUser?.fullName.trim() ?? '';
        _comments = [
          MarketplaceComment(
            id: 0,
            content: text,
            authorName: name.isEmpty ? 'MyTogether' : name,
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
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) {
        if (didPop) return;
        Navigator.of(context).pop(_post);
      },
      child: Scaffold(
        backgroundColor: const Color(0xFFF7F4F6),
        resizeToAvoidBottomInset: false,
        appBar: AppBar(
          backgroundColor: Colors.white,
          surfaceTintColor: Colors.white,
          elevation: 0,
          title: Text(
            post?.authorName ?? context.tr('marketplace.title'),
            style: AppFonts.poppins(fontWeight: FontWeight.w700, fontSize: 16),
          ),
          actions: [
            if (_mine)
              TextButton(
                onPressed: _edit,
                child: Text(
                  context.tr('marketplace.edit'),
                  style: AppFonts.poppins(
                    fontWeight: FontWeight.w700,
                    color: AppColors.primary,
                  ),
                ),
              ),
          ],
        ),
        body: post == null
            ? Center(
                child: _loading
                    ? const CircularProgressIndicator(color: AppColors.primary)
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
                    child: ListView(
                      controller: _scroll,
                      keyboardDismissBehavior:
                          ScrollViewKeyboardDismissBehavior.onDrag,
                      padding: const EdgeInsets.only(bottom: 20),
                      children: [
                        _Gallery(
                          post: post,
                          controller: _gallery,
                          index: _photoIndex,
                          onChanged: (index) =>
                              setState(() => _photoIndex = index),
                        ),
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 14, 16, 0),
                          child: _SellerRow(name: post.authorName),
                        ),
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                          child: Text(
                            post.description,
                            style: AppFonts.poppins(
                              fontSize: 16,
                              height: 1.5,
                              fontWeight: FontWeight.w500,
                              color: const Color(0xFF1F2937),
                            ),
                          ),
                        ),
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 14, 16, 0),
                          child: Row(
                            children: [
                              _ActionPill(
                                icon: post.likedByMe
                                    ? Icons.favorite_rounded
                                    : Icons.favorite_border_rounded,
                                label: '${post.likeCount}',
                                selected: post.likedByMe,
                                onTap: _like,
                              ),
                              const SizedBox(width: 10),
                              _ActionPill(
                                icon: Icons.chat_bubble_outline_rounded,
                                label: '${post.commentCount}',
                                onTap: _commentFocus.requestFocus,
                              ),
                            ],
                          ),
                        ),
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 22, 16, 10),
                          child: Row(
                            children: [
                              const Icon(
                                Icons.forum_outlined,
                                size: 18,
                                color: AppColors.primary,
                              ),
                              const SizedBox(width: 8),
                              Text(
                                context.tr('marketplace.comments'),
                                style: AppFonts.poppins(
                                  fontWeight: FontWeight.w700,
                                  fontSize: 16,
                                ),
                              ),
                              const SizedBox(width: 8),
                              Text(
                                '${post.commentCount}',
                                style: AppFonts.poppins(
                                  fontWeight: FontWeight.w600,
                                  fontSize: 13,
                                  color: Colors.grey.shade600,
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
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 16),
                            child: _EmptyComments(
                              text: context.tr('marketplace.no_comments'),
                            ),
                          )
                        else
                          for (var i = 0; i < _comments.length; i++)
                            Padding(
                              key: i == 0 ? _commentsAnchor : null,
                              padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                              child: _CommentCard(comment: _comments[i]),
                            ),
                      ],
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
      ),
    );
  }
}

class _Gallery extends StatelessWidget {
  const _Gallery({
    required this.post,
    required this.controller,
    required this.index,
    required this.onChanged,
  });

  final MarketplacePost post;
  final PageController controller;
  final int index;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    if (post.photos.isEmpty) return const SizedBox(height: 12);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      child: Column(
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(24),
            child: SizedBox(
              height: 340,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  ColoredBox(
                    color: const Color(0xFFFFF1F4),
                    child: PageView.builder(
                      controller: controller,
                      itemCount: post.photos.length,
                      onPageChanged: onChanged,
                      itemBuilder: (context, photoIndex) {
                        return CachedNetworkImage(
                          imageUrl: post.photos[photoIndex],
                          fit: BoxFit.cover,
                          width: double.infinity,
                          height: 340,
                        );
                      },
                    ),
                  ),
                  if (post.priceLabel != null)
                    Positioned(
                      left: 12,
                      bottom: 12,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 7,
                        ),
                        decoration: BoxDecoration(
                          gradient: AppColors.primaryGradient,
                          borderRadius: BorderRadius.circular(14),
                          boxShadow: [
                            BoxShadow(
                              color: AppColors.primary.withValues(alpha: 0.28),
                              blurRadius: 10,
                              offset: const Offset(0, 4),
                            ),
                          ],
                        ),
                        child: Text(
                          post.priceLabel!,
                          style: AppFonts.poppins(
                            color: Colors.white,
                            fontWeight: FontWeight.w700,
                            fontSize: 16,
                            height: 1.1,
                          ),
                        ),
                      ),
                    ),
                  if (post.photos.length > 1)
                    Positioned(
                      right: 12,
                      bottom: 14,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.55),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Text(
                          '${index + 1}/${post.photos.length}',
                          style: AppFonts.poppins(
                            color: Colors.white,
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
          if (post.photos.length > 1) ...[
            const SizedBox(height: 10),
            SizedBox(
              height: 58,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: post.photos.length,
                separatorBuilder: (_, _) => const SizedBox(width: 8),
                itemBuilder: (context, photoIndex) {
                  final selected = photoIndex == index;
                  return GestureDetector(
                    onTap: () {
                      controller.animateToPage(
                        photoIndex,
                        duration: const Duration(milliseconds: 220),
                        curve: Curves.easeOut,
                      );
                    },
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 180),
                      width: 58,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: selected
                              ? AppColors.primary
                              : Colors.transparent,
                          width: 2,
                        ),
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: CachedNetworkImage(
                        imageUrl: post.photos[photoIndex],
                        fit: BoxFit.cover,
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _SellerRow extends StatelessWidget {
  const _SellerRow({required this.name});

  final String name;

  @override
  Widget build(BuildContext context) {
    final trimmed = name.trim();
    final initial = trimmed.isEmpty
        ? 'M'
        : trimmed.substring(0, 1).toUpperCase();
    return Row(
      children: [
        Container(
          width: 40,
          height: 40,
          alignment: Alignment.center,
          decoration: const BoxDecoration(
            shape: BoxShape.circle,
            gradient: AppColors.primaryGradient,
          ),
          child: Text(
            initial,
            style: AppFonts.poppins(
              color: Colors.white,
              fontWeight: FontWeight.w700,
              fontSize: 16,
            ),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppFonts.poppins(
                  fontWeight: FontWeight.w700,
                  fontSize: 15,
                ),
              ),
              Text(
                context.tr('marketplace.seller'),
                style: AppFonts.poppins(
                  fontSize: 12,
                  color: Colors.grey.shade600,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _ActionPill extends StatelessWidget {
  const _ActionPill({
    required this.icon,
    required this.label,
    required this.onTap,
    this.selected = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final color = selected ? AppColors.primary : const Color(0xFF374151);
    return Material(
      color: selected ? AppColors.primary.withValues(alpha: 0.1) : Colors.white,
      borderRadius: BorderRadius.circular(24),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(24),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(24),
            border: Border.all(
              color: selected
                  ? AppColors.primary.withValues(alpha: 0.35)
                  : const Color(0xFFE7E5E4),
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 18, color: color),
              const SizedBox(width: 6),
              Text(
                label,
                style: AppFonts.poppins(
                  fontWeight: FontWeight.w700,
                  fontSize: 13,
                  color: color,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _EmptyComments extends StatelessWidget {
  const _EmptyComments({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 22),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: AppColors.primary.withValues(alpha: 0.12)),
      ),
      child: Column(
        children: [
          Icon(
            Icons.chat_bubble_outline_rounded,
            color: AppColors.primary.withValues(alpha: 0.7),
            size: 28,
          ),
          const SizedBox(height: 8),
          Text(
            text,
            textAlign: TextAlign.center,
            style: AppFonts.poppins(
              color: Colors.grey.shade600,
              height: 1.4,
              fontSize: 13,
            ),
          ),
        ],
      ),
    );
  }
}

class _CommentCard extends StatelessWidget {
  const _CommentCard({required this.comment});

  final MarketplaceComment comment;

  @override
  Widget build(BuildContext context) {
    final trimmed = comment.authorName.trim();
    final initial = trimmed.isEmpty
        ? 'M'
        : trimmed.substring(0, 1).toUpperCase();
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        CircleAvatar(
          radius: 16,
          backgroundColor: AppColors.primary.withValues(alpha: 0.12),
          child: Text(
            initial,
            style: AppFonts.poppins(
              fontSize: 13,
              fontWeight: FontWeight.w700,
              color: AppColors.primary,
            ),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Container(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: const BorderRadius.only(
                topRight: Radius.circular(16),
                bottomLeft: Radius.circular(16),
                bottomRight: Radius.circular(16),
              ),
              border: Border.all(color: const Color(0xFFF1E4E8)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  comment.authorName,
                  style: AppFonts.poppins(
                    fontWeight: FontWeight.w700,
                    fontSize: 13,
                    color: AppColors.primary,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  comment.content,
                  style: AppFonts.poppins(
                    fontSize: 14,
                    height: 1.4,
                    color: const Color(0xFF1F2937),
                  ),
                ),
              ],
            ),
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
    return Material(
      color: Colors.white,
      elevation: 12,
      shadowColor: Colors.black26,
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
                  style: AppFonts.poppins(fontSize: 14),
                  decoration: InputDecoration(
                    hintText: hint,
                    hintStyle: AppFonts.poppins(
                      color: Colors.grey.shade500,
                      fontSize: 14,
                    ),
                    filled: true,
                    fillColor: const Color(0xFFFFF6F8),
                    isDense: true,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 12,
                    ),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(22),
                      borderSide: BorderSide.none,
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(22),
                      borderSide: BorderSide(
                        color: AppColors.primary.withValues(alpha: 0.12),
                      ),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(22),
                      borderSide: const BorderSide(
                        color: AppColors.primary,
                        width: 1.4,
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Material(
                color: Colors.transparent,
                child: Ink(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    gradient: sending
                        ? AppColors.primaryGradientDisabled
                        : AppColors.primaryGradient,
                    shape: BoxShape.circle,
                  ),
                  child: InkWell(
                    onTap: sending ? null : onSend,
                    customBorder: const CircleBorder(),
                    child: Icon(
                      sending
                          ? Icons.hourglass_top_rounded
                          : Icons.send_rounded,
                      color: Colors.white,
                      size: 20,
                    ),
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
