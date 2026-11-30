import 'package:flutter/foundation.dart';
import '../../data/models/call_chat_payload.dart';
import 'dart:async';
import 'dart:io';

import 'package:any_link_preview/any_link_preview.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mytogetherapp/core/theme/app_fonts.dart';
import 'package:image_picker/image_picker.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:mytogetherapp/core/localization/app_translations.dart';
import 'package:mytogetherapp/core/media/picked_image.dart';
import 'package:mytogetherapp/core/network/websocket_service.dart';
import 'package:mytogetherapp/core/presentation/widgets/custom_loading_indicator.dart';
import 'package:mytogetherapp/core/theme/app_colors.dart';
import 'package:mytogetherapp/core/utils/time_formatter.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:mytogetherapp/features/chat/data/models/chat_model.dart';
import 'package:mytogetherapp/features/chat/data/models/chat_translation_model.dart';
import 'package:mytogetherapp/features/chat/presentation/widgets/chat_translation_popover.dart';
import 'package:mytogetherapp/features/chat/data/models/chat_window.dart';
import 'package:mytogetherapp/features/chat/data/services/chat_service.dart';
import 'package:mytogetherapp/features/chat/data/services/chat_unread_controller.dart';
import 'package:mytogetherapp/features/chat/data/services/chat_voice_recorder.dart';
import 'package:mytogetherapp/features/chat/presentation/widgets/audio_message_bubble.dart';
import 'package:mytogetherapp/features/chat/presentation/widgets/chat_window_hint.dart';
import 'package:mytogetherapp/features/chat/presentation/widgets/voice_record_button.dart';
import 'package:mytogetherapp/features/chat/presentation/chat_ui_tokens.dart';
import 'package:mytogetherapp/features/reviews/presentation/widgets/image_upload_bottom_sheet.dart';
import 'package:mytogetherapp/features/call/presentation/screens/call_screen.dart';
import 'package:mytogetherapp/features/call/data/call_session.dart';
import 'package:mytogetherapp/features/social/post_share_link.dart';
import 'package:mytogetherapp/features/social/presentation/screens/shared_post_page.dart';
import 'package:mytogetherapp/app.dart';
import 'package:phosphoricons_flutter/phosphoricons_flutter.dart';

/// Order-scoped chat screen wired to `user/chat` REST + `/user/queue/chat-updates`.
///
/// Conversations are keyed by [orderId] on the backend — shop and rider chat
/// buttons both open this same thread for the active order.
class ChatPage extends StatefulWidget {
  /// The orderId of the ChatPage currently open, or null if no ChatPage is visible.
  static int? activeOrderId;
  static bool get isChatOpen => activeOrderId != null;

  final int orderId;
  final String peerName;
  final String peerSubtitle;
  final String? avatarUrl;
  final IconData fallbackIcon;

  const ChatPage({
    super.key,
    required this.orderId,
    required this.peerName,
    required this.peerSubtitle,
    this.avatarUrl,
    this.fallbackIcon = Icons.storefront_rounded,
  });

  @override
  State<ChatPage> createState() => _ChatPageState();
}

class _ChatPageState extends State<ChatPage>
    with RouteAware, WidgetsBindingObserver {
  final TextEditingController _controller = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  final FocusNode _focusNode = FocusNode();
  final List<ChatMessage> _messages = [];
  final ChatVoiceRecorder _voiceRecorder = ChatVoiceRecorder();
  final ImagePicker _imagePicker = ImagePicker();

  late int _conversationId;
  int? _shopId;
  bool _isLoading = true;
  bool _hasError = false;
  bool _isSending = false;
  bool _isLoadingOlder = false;
  bool _isChatClosed = false;
  int _currentPage = 1;
  int _lastPage = 1;

  StreamSubscription<Map<String, dynamic>>? _chatSub;
  StreamSubscription<Map<String, dynamic>>? _orderSub;
  Timer? _chatWindowTimer;
  Timer? _countdownTicker;
  DateTime? _chatClosesAt;

  /// Cache translated results by message ID or content to avoid re-fetching
  final Map<String, ChatTranslationResult> _translationCache = {};

  void _openTranslationModal(ChatMessage message) {
    final content = message.content?.trim() ?? '';
    if (content.isEmpty) return;

    final cacheKey = message.id.isNotEmpty
        ? message.id
        : content;

    ChatTranslationPopover.show(
      context,
      text: content,
      initialResult: _translationCache[cacheKey],
      onTranslate: (text) async {
        final res = await ChatService.instance.translateMessage(text);
        if (res != null) {
          _translationCache[cacheKey] = res;
        }
        return res;
      },
    );
  }

  @override
  void initState() {
    super.initState();
    ChatPage.activeOrderId = widget.orderId;
    WidgetsBinding.instance.addObserver(this);
    _conversationId = 0;
    WebSocketService().connect();
    _scrollController.addListener(_onScroll);
    _controller.addListener(() {
      if (mounted) setState(() {});
    });
    _chatSub = WebSocketService().chatUpdates.listen(_onChatEvent);
    _orderSub = WebSocketService().orderUpdates.listen(_onOrderEvent);
    // Opening a thread marks the shop's messages as read; clear its badge.
    ChatUnreadController.instance.start();
    ChatUnreadController.instance.clear(widget.orderId);

    _bootstrap();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (route is PageRoute) {
      App.routeObserver.subscribe(this, route);
    }
  }

  @override
  void didPush() {
    ChatPage.activeOrderId = widget.orderId;
  }

  @override
  void didPopNext() {
    ChatPage.activeOrderId = widget.orderId;
  }

  @override
  void didPushNext() {
    ChatPage.activeOrderId = null;
  }

  @override
  void didPop() {
    if (ChatPage.activeOrderId == widget.orderId) {
      ChatPage.activeOrderId = null;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _refreshChatWindow();
      return;
    }
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      _voiceRecorder.cancel();
    }
  }

  @override
  void dispose() {
    if (ChatPage.activeOrderId == widget.orderId) {
      ChatPage.activeOrderId = null;
    }
    App.routeObserver.unsubscribe(this);
    WidgetsBinding.instance.removeObserver(this);
    _voiceRecorder.dispose();
    _controller.dispose();
    _scrollController.dispose();
    _focusNode.dispose();
    _chatSub?.cancel();
    _orderSub?.cancel();
    _chatWindowTimer?.cancel();
    _countdownTicker?.cancel();
    // Anything received while the thread was open has now been seen.
    ChatUnreadController.instance.clear(widget.orderId);
    super.dispose();
  }

  Future<void> _bootstrap() async {
    setState(() {
      _isLoading = true;
      _hasError = false;
    });

    final conversation = await ChatService.instance.getConversationByOrder(
      widget.orderId,
    );

    if (!context.mounted) return;

    if (conversation != null) {
      _conversationId = conversation.id;
      _shopId = conversation.shopId;
      _isChatClosed = !conversation.isChatWritable;
      _setChatWindow(
        status: conversation.orderStatus,
        orderUpdatedAt: conversation.orderUpdatedAt,
      );
      if (_conversationId > 0) {
        await ChatService.instance.markAsRead(_conversationId);
        ChatUnreadController.instance.clear(widget.orderId);
        await _loadMessages();
        return;
      }
    }

    setState(() {
      _isLoading = false;
      _hasError = false;
    });
  }

  void _onOrderEvent(Map<String, dynamic> event) {
    if (!context.mounted) return;

    Map<String, dynamic> order = event;
    if (event['order'] is Map) {
      order = Map<String, dynamic>.from(event['order'] as Map);
    } else if (event['data'] is Map) {
      order = Map<String, dynamic>.from(event['data'] as Map);
    }

    final orderId =
        (order['id'] as num?)?.toInt() ?? (event['orderId'] as num?)?.toInt();
    if (orderId != widget.orderId) return;

    _setChatWindow(
      status: order['status']?.toString(),
      orderUpdatedAt: DateTime.tryParse(
        order['updatedAt']?.toString() ?? '',
      )?.toLocal(),
    );
  }

  void _setChatWindow({
    required String? status,
    required DateTime? orderUpdatedAt,
  }) {
    _chatWindowTimer?.cancel();
    _countdownTicker?.cancel();
    final normalized = status?.toUpperCase();

    if (normalized == 'CANCELED' || normalized == 'CANCELLED') {
      _chatClosesAt = null;
      if (mounted) setState(() => _isChatClosed = true);
      return;
    }

    if ((normalized != 'DELIVERED' && normalized != 'PICKED_UP') ||
        orderUpdatedAt == null) {
      _chatClosesAt = null;
      return;
    }

    _chatClosesAt = ChatWindow.closesAt(normalized, orderUpdatedAt);
    _refreshChatWindow();
  }

  void _refreshChatWindow() {
    _chatWindowTimer?.cancel();
    _countdownTicker?.cancel();
    final closesAt = _chatClosesAt;
    if (closesAt == null || !mounted) return;

    final remaining = closesAt.difference(DateTime.now());
    if (remaining <= Duration.zero) {
      setState(() => _isChatClosed = true);
      return;
    }

    setState(() => _isChatClosed = false);
    _countdownTicker = Timer.periodic(const Duration(seconds: 30), (_) {
      if (mounted) setState(() {});
    });
    _chatWindowTimer = Timer(remaining, () {
      _countdownTicker?.cancel();
      if (mounted) setState(() => _isChatClosed = true);
    });
  }

  String get _headerSubtitle {
    if (_isChatClosed) return context.tr('chat.closed_title');
    final timeLeft = ChatWindow.timeLeftUntil(_chatClosesAt);
    if (timeLeft == null) return widget.peerSubtitle;
    return context.trArgs('chat.support_subtitle', {
      'time': context.countdown(timeLeft),
    });
  }

  Future<void> _loadMessages() async {
    if (_conversationId <= 0) {
      setState(() {
        _isLoading = false;
        _hasError = false;
      });
      return;
    }

    setState(() {
      _isLoading = true;
      _hasError = false;
    });

    final result = await ChatService.instance.getMessages(_conversationId);
    if (!context.mounted) return;

    setState(() {
      _isLoading = false;
      if (result == null) {
        _hasError = true;
      } else {
        _hasError = false;
        _messages
          ..clear()
          ..addAll(result.items.reversed);
        _currentPage = result.currentPage;
        _lastPage = result.lastPage;
      }
    });

    WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToBottom());
  }

  Future<void> _loadOlder() async {
    if (_isLoadingOlder || _currentPage >= _lastPage || _conversationId <= 0) {
      return;
    }
    setState(() => _isLoadingOlder = true);

    final result = await ChatService.instance.getMessages(
      _conversationId,
      page: _currentPage + 1,
    );
    if (!context.mounted) return;

    setState(() {
      _isLoadingOlder = false;
      if (result != null) {
        _messages.insertAll(0, result.items.reversed);
        _currentPage = result.currentPage;
        _lastPage = result.lastPage;
      }
    });
  }

  void _onScroll() {
    if (_scrollController.position.pixels <= 80 &&
        !_isLoadingOlder &&
        _currentPage < _lastPage) {
      _loadOlder();
    }
  }

  void _onChatEvent(Map<String, dynamic> event) {
    if (!context.mounted) return;

    final type = event['type'] as String?;
    if (type == 'CHAT_CONVERSATION_HIDDEN') {
      final orderId = (event['orderId'] as num?)?.toInt();
      if (orderId == widget.orderId) {
        setState(() => _isChatClosed = true);
      }
      return;
    }

    // The shop read this conversation → flip our sent messages to ✅✅.
    if (type == 'CONVERSATION_READ') {
      final orderId = (event['orderId'] as num?)?.toInt();
      final conversationId = (event['conversationId'] as num?)?.toInt();
      final matchesOrder = orderId == null || orderId == widget.orderId;
      final matchesConversation =
          conversationId == null ||
          _conversationId <= 0 ||
          conversationId == _conversationId;
      if (!matchesOrder || !matchesConversation) return;
      setState(() {
        for (var i = 0; i < _messages.length; i++) {
          final m = _messages[i];
          if (m.isMe && !m.isRead) {
            _messages[i] = m.copyWith(isRead: true);
          }
        }
      });
      return;
    }

    if (_conversationId <= 0) {
      final conversationId = (event['conversationId'] as num?)?.toInt();
      if (conversationId != null) _conversationId = conversationId;
    } else {
      final conversationId = (event['conversationId'] as num?)?.toInt();
      if (conversationId != null && conversationId != _conversationId) return;
    }

    final raw = (event['message'] as Map?)?.cast<String, dynamic>();
    if (raw == null) return;
    final incoming = ChatMessage.fromJson(raw);

    setState(() {
      final index = _messages.indexWhere((m) => m.id == incoming.id);
      switch (type) {
        case 'CHAT_MESSAGE':
          if (index == -1) {
            _messages.add(incoming);
          } else {
            _messages[index] = incoming;
          }
          break;
        case 'CHAT_MESSAGE_EDIT':
        case 'CHAT_MESSAGE_DELETE':
          if (index != -1) _messages[index] = incoming;
          break;
      }
    });

    if (type == 'CHAT_MESSAGE' && _isNearBottom) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToBottom());
    }
  }

  bool get _isNearBottom {
    if (!_scrollController.hasClients) return true;
    return _scrollController.position.maxScrollExtent -
            _scrollController.position.pixels <
        120;
  }

  void _scrollToBottom({bool animate = true}) {
    if (!_scrollController.hasClients) return;
    final target = _scrollController.position.maxScrollExtent;
    if (animate) {
      _scrollController.animateTo(
        target,
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeOut,
      );
    } else {
      _scrollController.jumpTo(target);
    }
  }

  Future<void> _sendMessage() async {
    final text = _controller.text.trim();
    if (text.isEmpty || _isChatClosed) return;

    _controller.clear();
    
    final tempId = 'temp_${DateTime.now().millisecondsSinceEpoch}';

    final tempMsg = ChatMessage(
      id: tempId,
      senderType: ChatSenderType.user,
      kind: ChatMessageKind.text,
      createdAt: DateTime.now(),
      isSending: true,
      content: text,
    );

    setState(() {
      _messages.add(tempMsg);
      _isSending = true;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToBottom());

    final sent = await ChatService.instance.sendTextMessage(
      widget.orderId,
      text,
    );
    if (!mounted) return;

    setState(() {
      _isSending = false;
      final index = _messages.indexWhere((m) => m.id == tempId);
      if (sent != null) {
        if (_conversationId <= 0 && sent.conversationId != null) {
          _conversationId = sent.conversationId!;
        }
        if (index != -1) {
          _messages[index] = sent;
        } else {
          _messages.add(sent);
        }
      } else {
        if (index != -1) _messages.removeAt(index);
      }
    });

    if (sent != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToBottom());
    } else {
      _controller.text = text;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(context.tr('chat.send_failed'))));
    }
  }

  Future<void> _sendVoiceMessage(VoiceRecordingResult result) async {
    if (_isSending || _isChatClosed) {
      await ChatVoiceRecorder.deleteFile(result.path);
      return;
    }

    setState(() => _isSending = true);
    final sent = await ChatService.instance.sendVoiceMessage(
      widget.orderId,
      result.path,
      durationSeconds: result.durationSeconds,
    );
    await ChatVoiceRecorder.deleteFile(result.path);
    if (!mounted) return;

    setState(() {
      _isSending = false;
      if (sent != null) {
        if (_conversationId <= 0 && sent.conversationId != null) {
          _conversationId = sent.conversationId!;
        }
        final index = _messages.indexWhere((m) => m.id == sent.id);
        if (index == -1) {
          _messages.add(sent);
        } else {
          _messages[index] = sent;
        }
      }
    });

    if (sent != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToBottom());
    } else {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(context.tr('chat.send_failed'))));
    }
  }

  Future<void> _pickAndSendImage() async {
    if (_isChatClosed) return;

    final action = await ImageUploadBottomSheet.show(context);
    if (!mounted || action == null || action == ImageUploadAction.remove) {
      return;
    }

    final source = action == ImageUploadAction.camera
        ? ImageSource.camera
        : ImageSource.gallery;
    final picked = await _imagePicker.pickImage(
      source: source,
      imageQuality: 85,
      maxWidth: 1920,
      maxHeight: 1920,
    );
    if (!mounted || picked == null) return;

    final image = await PickedImage.fromXFile(picked);
    if (!mounted) return;
    if (image.isVideo || !image.mimeType.startsWith('image/')) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.tr('chat.video_not_allowed'))),
      );
      return;
    }

    final tempId = 'temp_${DateTime.now().millisecondsSinceEpoch}';
    final tempMsg = ChatMessage(
      id: tempId,
      senderType: ChatSenderType.user,
      kind: ChatMessageKind.image,
      createdAt: DateTime.now(),
      isSending: true,
      attachmentUrl: picked.path,
    );

    setState(() {
      _messages.add(tempMsg);
      _isSending = true;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToBottom());

    final sent = await ChatService.instance.sendImageMessage(
      widget.orderId,
      image,
    );
    if (!mounted) return;

    setState(() {
      _isSending = false;
      final index = _messages.indexWhere((m) => m.id == tempId);
      if (sent != null) {
        if (_conversationId <= 0 && sent.conversationId != null) {
          _conversationId = sent.conversationId!;
        }
        if (index != -1) {
          _messages[index] = sent;
        } else {
          _messages.add(sent);
        }
      } else {
        if (index != -1) _messages.removeAt(index);
      }
    });

    if (sent != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToBottom());
    } else {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(context.tr('chat.send_failed'))));
    }
  }

  void _openImage(String url) {
    showDialog<void>(
      context: context,
      builder: (ctx) => Dialog(
        backgroundColor: Colors.transparent,
        insetPadding: const EdgeInsets.all(12),
        child: Stack(
          children: [
            InteractiveViewer(
              child: CachedNetworkImage(imageUrl: url, fit: BoxFit.contain),
            ),
            Positioned(
              top: 0,
              right: 0,
              child: IconButton(
                icon: const Icon(Icons.close_rounded, color: Colors.white),
                onPressed: () => Navigator.pop(ctx),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _editMessage(ChatMessage message) async {
    if (_conversationId <= 0) return;
    final editController = TextEditingController(text: message.content ?? '');
    final result = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(
          context.tr('chat.edit_title'),
          style: AppFonts.poppins(fontWeight: FontWeight.w600),
        ),
        content: TextField(
          controller: editController,
          autofocus: true,
          maxLines: 4,
          minLines: 1,
          decoration: const InputDecoration(border: OutlineInputBorder()),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(context.tr('common.cancel')),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, editController.text.trim()),
            child: Text(context.tr('common.save')),
          ),
        ],
      ),
    );

    if (result == null || result.isEmpty || result == message.content) return;

    final updated = await ChatService.instance.editMessage(
      _conversationId,
      message.id,
      result,
    );
    if (!mounted || updated == null) return;
    setState(() {
      final index = _messages.indexWhere((m) => m.id == message.id);
      if (index != -1) _messages[index] = updated;
    });
  }

  Future<void> _deleteMessage(ChatMessage message) async {
    if (_conversationId <= 0) return;
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(
          context.tr('chat.delete_title'),
          style: AppFonts.poppins(fontWeight: FontWeight.w600),
        ),
        content: Text(context.tr('chat.delete_body')),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(context.tr('common.cancel')),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(
              context.tr('common.delete'),
              style: const TextStyle(color: Color(0xFFEF4444)),
            ),
          ),
        ],
      ),
    );
    if (confirm != true) return;

    final ok = await ChatService.instance.deleteMessage(
      _conversationId,
      message.id,
    );
    if (!mounted || !ok) return;
    setState(() {
      final index = _messages.indexWhere((m) => m.id == message.id);
      if (index != -1) {
        _messages[index] = message.copyWith(isDeleted: true, content: '');
      }
    });
  }



  void _showMessageActions(ChatMessage message) {
    if (message.isDeleted) return;

    // Extract links
    final urlRegExp = RegExp(
      r'(?:(?:https?|ftp)://)?[\w/\-?=%.]+\.[\w/\-?=%.]+',
    );
    final matches = urlRegExp.allMatches(message.content ?? '');
    final urls = matches.map((m) => m.group(0)!).toList();

    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [

            if (message.kind == ChatMessageKind.text)
              ListTile(
                leading: const Icon(Icons.copy_rounded),
                title: Text(
                  context.tr('common.copy') == 'common.copy'
                      ? 'Copy Text'
                      : context.tr('common.copy'),
                ),
                onTap: () {
                  Clipboard.setData(ClipboardData(text: message.content ?? ''));
                  Navigator.pop(ctx);
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text(
                        context.tr('chat.copied') == 'chat.copied'
                            ? 'Copied to clipboard'
                            : context.tr('chat.copied'),
                      ),
                    ),
                  );
                },
              ),
            if ((message.kind == ChatMessageKind.text ||
                    message.kind == ChatMessageKind.system) &&
                (message.content?.trim().isNotEmpty ?? false))
              ListTile(
                leading: const Icon(Icons.translate_rounded, color: AppColors.primary),
                title: Text(
                  'Translate (ဘာသာပြန် / แปลภาษา)',
                  style: GoogleFonts.poppins(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                    color: const Color(0xFF1E293B),
                  ),
                ),
                subtitle: Text(
                  '3 Languages: Myanmar 🇲🇲 • Thai 🇹🇭 • English 🇬🇧',
                  style: GoogleFonts.poppins(
                    fontSize: 12,
                    color: const Color(0xFF64748B),
                  ),
                ),
                onTap: () {
                  Navigator.pop(ctx);
                  _openTranslationModal(message);
                },
              ),
            for (var url in urls)
              ListTile(
                leading: const Icon(Icons.open_in_browser_rounded),
                title: Text(
                  'Open link: $url',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                onTap: () {
                  Navigator.pop(ctx);
                  _openMessageLink(url);
                },
              ),
            if (message.isMe && message.kind == ChatMessageKind.text)
              ListTile(
                leading: const Icon(Icons.edit_rounded),
                title: Text(context.tr('chat.edit_title')),
                onTap: () {
                  Navigator.pop(ctx);
                  _editMessage(message);
                },
              ),
            if (message.isMe)
              ListTile(
                leading: const Icon(
                  Icons.delete_outline_rounded,
                  color: Color(0xFFEF4444),
                ),
                title: Text(
                  context.tr('chat.delete_title'),
                  style: const TextStyle(color: Color(0xFFEF4444)),
                ),
                onTap: () {
                  Navigator.pop(ctx);
                  _deleteMessage(message);
                },
              ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: ChatUiTokens.screenBg,
      appBar: AppBar(
        backgroundColor: Colors.white,
        elevation: 0,
        scrolledUnderElevation: 0,
        leading: IconButton(
          icon: const Icon(Icons.arrow_back, color: ChatUiTokens.textPrimary),
          onPressed: () => Navigator.pop(context),
        ),
        titleSpacing: 0,
        title: Row(
          children: [
            _buildAvatar(),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    widget.peerName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ChatUiTokens.headerTitle(
                      color: ChatUiTokens.textPrimary,
                    ),
                  ),
                  Text(
                    _headerSubtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ChatUiTokens.headerSubtitle(),
                  ),
                ],
              ),
            ),
          ],
        ),
        actions: [
          IconButton(
            icon: ShaderMask(
              blendMode: BlendMode.srcIn,
              shaderCallback: (bounds) => AppColors.primaryGradient.createShader(bounds),
              child: const Icon(PhosphorIcons.phoneCallFill, color: Colors.white),
            ),
            onPressed: () async {
              if (_shopId == null) {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('Connecting... Please try again in a moment.')),
                );
                return;
              }
              final success = await CallSession().initiateCall(
                shopId: _shopId!,
                shopName: widget.peerName,
                shopImageUrl: widget.avatarUrl,
                orderId: widget.orderId,
              );
              if (!context.mounted) return;
              if (success) {
                Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => CallScreen(
                      shopName: widget.peerName,
                      shopImageUrl: widget.avatarUrl,
                    ),
                  ),
                );
              } else {
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text(
                      CallSession().lastErrorMessage ??
                          'Could not start the call. Please try again.',
                    ),
                  ),
                );
              }
            },
          ),
          const SizedBox(width: 8),
        ],
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(1),
          child: Container(color: ChatUiTokens.hairline, height: 1),
        ),
      ),
      body: Column(
        children: [
          if (!_isChatClosed && _chatClosesAt != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
              child: ChatWindowHint(closesAt: _chatClosesAt, filled: true),
            ),
          Expanded(
            child: _isLoading
                ? const Center(child: CustomLoadingIndicator())
                : _hasError
                ? _buildErrorState()
                : _messages.isEmpty
                ? _buildEmptyState()
                : ListView.builder(
                    controller: _scrollController,
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
                    itemCount: _messages.length + (_isLoadingOlder ? 1 : 0),
                    itemBuilder: (context, index) {
                      if (_isLoadingOlder && index == 0) {
                        return const Padding(
                          padding: EdgeInsets.all(12),
                          child: Center(
                            child: CustomLoadingIndicator(size: 20),
                          ),
                        );
                      }
                      final msgIndex = _isLoadingOlder ? index - 1 : index;
                      final message = _messages[msgIndex];
                      final prev = msgIndex > 0 ? _messages[msgIndex - 1] : null;
                      final newSender = prev == null || prev.isMe != message.isMe;
                      return Padding(
                        padding: EdgeInsets.only(
                          bottom: newSender
                              ? ChatUiTokens.gapNewSender
                              : ChatUiTokens.gapSameSender,
                        ),
                        child: _buildBubble(context, message),
                      );
                    },
                  ),
          ),
          if (_isChatClosed) _buildClosedOrderAlert() else _buildInputBar(),
        ],
      ),
    );
  }

  Widget _buildClosedOrderAlert() {
    return SafeArea(
      top: false,
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
        color: Colors.white,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          decoration: BoxDecoration(
            color: ChatUiTokens.composerFill,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: ChatUiTokens.hairline),
          ),
          child: Row(
            children: [
              const Icon(
                Icons.lock_outline_rounded,
                color: ChatUiTokens.textSecondary,
                size: 20,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      context.tr('chat.closed_title'),
                      style: ChatUiTokens.hint(
                        color: ChatUiTokens.textPrimary,
                      ).copyWith(fontWeight: FontWeight.w600),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      context.tr('chat.closed_body'),
                      style: ChatUiTokens.hint(),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildErrorState() {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Text(
            context.tr('chat.load_failed'),
            style: AppFonts.poppins(color: Colors.grey[600]),
          ),
          const SizedBox(height: 12),
          TextButton(
            onPressed: _conversationId > 0 ? _loadMessages : _bootstrap,
            child: Text(context.tr('common.retry')),
          ),
        ],
      ),
    );
  }

  Widget _buildAvatar() {
    final url = widget.avatarUrl;
    return Container(
      width: 40,
      height: 40,
      decoration: BoxDecoration(
        color: AppColors.primary.withValues(alpha: 0.1),
        shape: BoxShape.circle,
      ),
      clipBehavior: Clip.antiAlias,
      child: (url != null && url.isNotEmpty)
          ? CachedNetworkImage(
              fadeInDuration: Duration.zero,
              fadeOutDuration: Duration.zero,
              imageUrl: url,
              fit: BoxFit.cover,
              errorWidget: (_, _, _) => _buildAvatarFallback(),
            )
          : _buildAvatarFallback(),
    );
  }

  Widget _buildAvatarFallback() {
    return Center(
      child: ShaderMask(
        blendMode: BlendMode.srcIn,
        shaderCallback: (bounds) => AppColors.primaryGradient.createShader(bounds),
        child: Icon(widget.fallbackIcon, size: 20, color: Colors.white),
      ),
    );
  }

  Widget _buildEmptyState() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              width: 96,
              height: 96,
              decoration: BoxDecoration(
                color: AppColors.primary.withValues(alpha: 0.08),
                shape: BoxShape.circle,
              ),
              child: ShaderMask(
                blendMode: BlendMode.srcIn,
                shaderCallback: (bounds) => AppColors.primaryGradient.createShader(bounds),
                child: const Icon(
                  PhosphorIcons.chatCircleTextFill,
                  size: 44,
                  color: Colors.white,
                ),
              ),
            ),
            const SizedBox(height: 20),
            Text(
              context.tr('chat.empty_title'),
              textAlign: TextAlign.center,
              style: ChatUiTokens.headerTitle(color: ChatUiTokens.textPrimary),
            ),
            const SizedBox(height: 8),
            Text(
              context.tr('chat.empty_sub'),
              textAlign: TextAlign.center,
              style: ChatUiTokens.hint(color: ChatUiTokens.textMuted),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _openMessageLink(String raw) async {
    var value = raw.trim();
    while (value.isNotEmpty && '.,);'.contains(value[value.length - 1])) {
      value = value.substring(0, value.length - 1);
    }
    final withScheme = value.startsWith('http://') || value.startsWith('https://')
        ? value
        : 'https://$value';
    final uri = Uri.tryParse(withScheme);
    if (uri == null) return;
    final postId = postIdFromShareLink(uri);
    if (postId != null) {
      if (!context.mounted) return;
      await Navigator.of(context).push(
        MaterialPageRoute(builder: (_) => SharedPostPage(postId: postId)),
      );
      return;
    }
    try {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (e) {
      if (kDebugMode) debugPrint('chat_page.dart: ignored error: $e');
    }
  }

  Widget _buildCallChatPill(ChatMessage message, CallChatPayload payload) {
    final desc = describeForCustomer(payload);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final timeLabel = TimeFormatter.formatClock(message.createdAt);

    return Container(
      margin: const EdgeInsets.symmetric(vertical: 8, horizontal: 16),
      alignment: Alignment.center,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(24),
          onTap: () async {
            if (_shopId != null) {
              final success = await CallSession().initiateCall(
                shopId: _shopId!,
                shopName: widget.peerName,
                shopImageUrl: widget.avatarUrl,
                orderId: widget.orderId,
              );
              if (!mounted) return;
              if (success) {
                Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => CallScreen(
                      shopName: widget.peerName,
                      shopImageUrl: widget.avatarUrl,
                    ),
                  ),
                );
              } else {
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text(
                      CallSession().lastErrorMessage ??
                          'Could not start the call. Please try again.',
                    ),
                  ),
                );
              }
            }
          },
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            decoration: BoxDecoration(
              color: isDark
                  ? const Color(0xFF27272A).withValues(alpha: 0.85)
                  : const Color(0xFFF1F5F9).withValues(alpha: 0.95),
              borderRadius: BorderRadius.circular(24),
              border: Border.all(
                color: isDark ? const Color(0xFF3F3F46) : const Color(0xFFE2E8F0),
                width: 1,
              ),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.04),
                  blurRadius: 4,
                  offset: const Offset(0, 1),
                ),
              ],
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 26,
                  height: 26,
                  decoration: BoxDecoration(
                    color: desc.isMissed
                        ? (isDark ? const Color(0xFF450A0A) : const Color(0xFFFEE2E2))
                        : (isDark ? const Color(0xFF064E3B) : const Color(0xFFD1FAE5)),
                    shape: BoxShape.circle,
                  ),
                  child: Icon(
                    desc.isMissed ? Icons.phone_missed_rounded : Icons.phone_rounded,
                    size: 15,
                    color: desc.isMissed
                        ? const Color(0xFFDC2626)
                        : const Color(0xFF059669),
                  ),
                ),
                const SizedBox(width: 9),
                Flexible(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        desc.title,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: desc.isMissed
                              ? const Color(0xFFDC2626)
                              : (isDark ? Colors.white : const Color(0xFF0F172A)),
                        ),
                      ),
                      if (desc.subtitle.isNotEmpty)
                        Text(
                          desc.subtitle,
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w400,
                            color: isDark ? const Color(0xFF94A3B8) : const Color(0xFF64748B),
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(width: 10),
                Text(
                  timeLabel,
                  style: TextStyle(
                    fontSize: 10,
                    color: isDark ? const Color(0xFF64748B) : const Color(0xFF94A3B8),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildBubble(BuildContext context, ChatMessage message) {
    if (message.isDeleted) {
      return Center(
        child: Text(
          context.tr('chat.message_deleted'),
          style: ChatUiTokens.hint(color: ChatUiTokens.textMuted)
              .copyWith(fontStyle: FontStyle.italic),
        ),
      );
    }

    final isMine = message.isMe;
    final isSystem = message.isSystem;

    if (message.content != null && message.content!.startsWith(kCallChatPrefix)) {
      final callPayload = CallChatPayload.tryParse(message.content);
      if (callPayload != null) {
        return _buildCallChatPill(message, callPayload);
      }
    }
    final timeLabel = TimeFormatter.formatClock(message.createdAt);
    final imageUrls = message.imageUrls;
    final hasImages = imageUrls.isNotEmpty;
    final displayText = hasImages
        ? (message.content ?? '')
        : message.isVoice
        ? '🎤 ${context.tr('chat.voice')}'
        : (message.content ?? '');

    final urlRegExp = RegExp(
      r'(?:(?:https?|ftp)://)?[\w/\-?=%.]+\.[\w/\-?=%.]+',
    );
    final urls = urlRegExp
        .allMatches(displayText)
        .map((m) => m.group(0)!)
        .toList();
    final firstUrl = urls.isNotEmpty ? urls.first : null;
    final voiceUrl = message.voiceUrl;

    if (isSystem) {
      final isDark = Theme.of(context).brightness == Brightness.dark;
      return GestureDetector(
        onTap: (!message.isDeleted && (message.content?.trim().isNotEmpty ?? false))
            ? () => _openTranslationModal(message)
            : null,
        onLongPress: () => _showMessageActions(message),
        child: Container(
          margin: const EdgeInsets.symmetric(vertical: 8, horizontal: 16),
          alignment: Alignment.center,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              // System Admin Header: Gray Glass Badge with myTogether Logo
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3.5),
                decoration: BoxDecoration(
                  color: isDark
                      ? const Color(0xFF27272A).withValues(alpha: 0.85)
                      : const Color(0xFFE2E8F0).withValues(alpha: 0.85),
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(
                    color: isDark ? const Color(0xFF3F3F46) : const Color(0xFFCBD5E1),
                  ),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.03),
                      blurRadius: 4,
                      offset: const Offset(0, 1),
                    ),
                  ],
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    // myTogether Icon
                    Container(
                      width: 16,
                      height: 16,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: isDark ? const Color(0xFF52525B) : const Color(0xFF94A3B8),
                          width: 0.8,
                        ),
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: Image.asset(
                        'assets/images/app_icon_small.png',
                        fit: BoxFit.cover,
                      ),
                    ),
                    const SizedBox(width: 6),
                    Text(
                      'System Admin',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        color: isDark ? Colors.white : const Color(0xFF1E293B),
                      ),
                    ),
                    if (message.senderName != null &&
                        message.senderName!.isNotEmpty &&
                        message.senderName != 'System') ...[
                      const SizedBox(width: 4),
                      Text(
                        '• ${message.senderName!}',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w500,
                          color: isDark ? const Color(0xFF94A3B8) : const Color(0xFF64748B),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 6),

              // Centered Card Container: Gray Glass Style like Web
              Container(
                constraints: BoxConstraints(
                  maxWidth: MediaQuery.of(context).size.width * 0.85,
                ),
                padding: hasImages
                    ? const EdgeInsets.all(4)
                    : const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                decoration: BoxDecoration(
                  color: isDark
                      ? const Color(0xFF1E293B).withValues(alpha: 0.75)
                      : const Color(0xFFF1F5F9).withValues(alpha: 0.95),
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(
                    color: isDark ? const Color(0xFF334155) : const Color(0xFFE2E8F0),
                  ),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.04),
                      blurRadius: 6,
                      offset: const Offset(0, 2),
                    ),
                  ],
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    if (message.isVoice && voiceUrl != null && voiceUrl.isNotEmpty)
                      AudioMessageBubble(
                        url: voiceUrl,
                        durationSeconds: message.voiceDurationSeconds,
                        isMine: false,
                        foreground: ChatUiTokens.textPrimary,
                        background: Colors.transparent,
                      )
                    else if (hasImages) ...[
                      for (final url in imageUrls)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 4),
                          child: GestureDetector(
                            onTap: () => _openImage(url),
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(
                                ChatUiTokens.imageRadius,
                              ),
                              child: Stack(
                                alignment: Alignment.center,
                                children: [
                                  url.startsWith('http')
                                      ? CachedNetworkImage(
                                          imageUrl: url,
                                          width: 200,
                                          fit: BoxFit.cover,
                                          placeholder: (_, _) => Container(
                                            width: 200,
                                            height: 200,
                                            color: Colors.black12,
                                            child: const Center(
                                              child: CircularProgressIndicator(
                                                strokeWidth: 2,
                                              ),
                                            ),
                                          ),
                                          errorWidget: (_, _, _) => Container(
                                            width: 200,
                                            height: 120,
                                            color: Colors.black12,
                                            child: const Icon(
                                              Icons.broken_image_outlined,
                                            ),
                                          ),
                                        )
                                      : Image.file(
                                          File(url),
                                          width: 200,
                                          fit: BoxFit.cover,
                                          errorBuilder: (context, error, stackTrace) => Container(
                                            width: 200,
                                            height: 120,
                                            color: Colors.black12,
                                            child: const Icon(
                                              Icons.broken_image_outlined,
                                            ),
                                          ),
                                        ),
                                  if (message.isSending)
                                    Container(
                                      width: 200,
                                      height: 200,
                                      color: Colors.black45,
                                      child: const Center(
                                        child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2),
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      if (displayText.trim().isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(8, 4, 8, 4),
                          child: _ChatLinkText(
                            text: displayText,
                            style: ChatUiTokens.messageBody(
                              color: ChatUiTokens.textPrimary,
                            ),
                            onOpen: _openMessageLink,
                          ),
                        ),
                    ] else
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                        child: _ChatLinkText(
                          text: displayText,
                          style: ChatUiTokens.messageBody(
                            color: ChatUiTokens.textPrimary,
                          ),
                          onOpen: _openMessageLink,
                        ),
                      ),
                    const SizedBox(height: 4),
                    Text(
                      message.isEdited
                          ? '$timeLabel · ${context.tr('chat.edited')}'
                          : timeLabel,
                      style: ChatUiTokens.meta(
                        color: isDark ? const Color(0xFF94A3B8) : const Color(0xFF64748B),
                      ),
                    ),
                    if ((message.content?.trim().isNotEmpty ?? false) && !message.isDeleted) ...[
                      const SizedBox(height: 4),
                      InkWell(
                        onTap: () => _openTranslationModal(message),
                        borderRadius: BorderRadius.circular(4),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(
                                Icons.g_translate_rounded,
                                size: 13,
                                color: AppColors.primary,
                              ),
                              const SizedBox(width: 3),
                              Text(
                                'Translate (ဘာသာပြန်)',
                                style: ChatUiTokens.meta(
                                  color: AppColors.primary,
                                ).copyWith(fontSize: 10, fontWeight: FontWeight.w600),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      );
    }

    return GestureDetector(
      onTap: (!message.isDeleted && (message.content?.trim().isNotEmpty ?? false))
          ? () => _openTranslationModal(message)
          : null,
      onLongPress: () => _showMessageActions(message),
      child: Column(
        crossAxisAlignment: isMine
            ? CrossAxisAlignment.end
            : CrossAxisAlignment.start,
        children: [
          Container(
            constraints: BoxConstraints(
              maxWidth: MediaQuery.of(context).size.width *
                  ChatUiTokens.maxBubbleWidthFactor,
            ),
            padding: hasImages
                ? const EdgeInsets.all(4)
                : const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              gradient: isMine ? AppColors.primaryGradient : null,
              color: isMine ? null : ChatUiTokens.incomingBubble,
              borderRadius: ChatUiTokens.bubbleRadiusFor(isMine: isMine),
            ),
            child: message.isVoice && voiceUrl != null && voiceUrl.isNotEmpty
                ? AudioMessageBubble(
                    url: voiceUrl,
                    durationSeconds: message.voiceDurationSeconds,
                    isMine: isMine,
                    foreground: isMine
                        ? Colors.white
                        : ChatUiTokens.textPrimary,
                    background: Colors.transparent,
                  )
                : hasImages
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      for (final url in imageUrls)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 4),
                          child: GestureDetector(
                            onTap: () => _openImage(url),
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(
                                ChatUiTokens.imageRadius,
                              ),
                              child: Stack(
                                alignment: Alignment.center,
                                children: [
                                  url.startsWith('http')
                                    ? CachedNetworkImage(
                                        imageUrl: url,
                                        width: 200,
                                        fit: BoxFit.cover,
                                        placeholder: (_, _) => Container(
                                          width: 200,
                                          height: 200,
                                          color: Colors.black12,
                                          child: const Center(
                                            child: CircularProgressIndicator(
                                              strokeWidth: 2,
                                            ),
                                          ),
                                        ),
                                        errorWidget: (_, _, _) => Container(
                                          width: 200,
                                          height: 120,
                                          color: Colors.black12,
                                          child: const Icon(
                                            Icons.broken_image_outlined,
                                          ),
                                        ),
                                      )
                                    : Image.file(
                                        File(url),
                                        width: 200,
                                        fit: BoxFit.cover,
                                        errorBuilder: (context, error, stackTrace) => Container(
                                          width: 200,
                                          height: 120,
                                          color: Colors.black12,
                                          child: const Icon(
                                            Icons.broken_image_outlined,
                                          ),
                                        ),
                                      ),
                                  if (message.isSending)
                                    Container(
                                      width: 200,
                                      height: 200,
                                      color: Colors.black45,
                                      child: const Center(
                                        child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2),
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      if (displayText.trim().isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(8, 4, 8, 6),
                          child: _ChatLinkText(
                            text: displayText,
                            style: ChatUiTokens.messageBody(
                              color: isMine
                                  ? Colors.white
                                  : ChatUiTokens.textPrimary,
                            ),
                            onOpen: _openMessageLink,
                          ),
                        ),
                    ],
                  )
                : _ChatLinkText(
                    text: displayText,
                    style: ChatUiTokens.messageBody(
                      color: isMine
                          ? Colors.white
                          : ChatUiTokens.textPrimary,
                    ),
                    onOpen: _openMessageLink,
                  ),
          ),

          if (firstUrl != null)
            FutureBuilder(
              future: AnyLinkPreview.getMetadata(
                link: firstUrl.startsWith('http')
                    ? firstUrl
                    : 'https://$firstUrl',
              ),
              builder: (context, snapshot) {
                if (snapshot.connectionState == ConnectionState.waiting) {
                  return const SizedBox.shrink();
                }
                final metadata = snapshot.data;
                if (metadata == null ||
                    metadata.image == null ||
                    metadata.image!.isEmpty) {
                  return const SizedBox.shrink();
                }
                return Container(
                  margin: const EdgeInsets.only(top: 4),
                  constraints: BoxConstraints(
                    maxWidth: MediaQuery.of(context).size.width *
                        ChatUiTokens.maxBubbleWidthFactor,
                  ),
                  child: AnyLinkPreview(
                    link: firstUrl.startsWith('http')
                        ? firstUrl
                        : 'https://$firstUrl',
                    displayDirection: UIDirection.uiDirectionHorizontal,
                    cache: const Duration(hours: 1),
                    backgroundColor: Colors.white,
                    errorWidget: const SizedBox.shrink(),
                    borderRadius: 12,
                    onTap: () => _openMessageLink(firstUrl),
                  ),
                );
              },
            ),
          const SizedBox(height: 4),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  message.isEdited
                      ? '$timeLabel · ${context.tr('chat.edited')}'
                      : timeLabel,
                  style: ChatUiTokens.meta(),
                ),
                if ((message.content?.trim().isNotEmpty ?? false) && !message.isDeleted) ...[
                  const SizedBox(width: 6),
                  InkWell(
                    onTap: () => _openTranslationModal(message),
                    borderRadius: BorderRadius.circular(4),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 1),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(
                            Icons.g_translate_rounded,
                            size: 13,
                            color: AppColors.primary,
                          ),
                          const SizedBox(width: 2),
                          Text(
                            'Translate',
                            style: ChatUiTokens.meta(
                              color: AppColors.primary,
                            ).copyWith(fontSize: 10, fontWeight: FontWeight.w600),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
                if (isMine) ...[
                  const SizedBox(width: 4),
                  Icon(
                    message.isSending
                        ? Icons.access_time_rounded
                        : (message.isRead
                            ? Icons.done_all_rounded
                            : Icons.done_rounded),
                    size: 14,
                    color: message.isRead
                        ? AppColors.primary
                        : ChatUiTokens.textMuted,
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildInputBar() {
    final hasText = _controller.text.trim().isNotEmpty;
    return SafeArea(
      top: false,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [

          Container(
            padding: const EdgeInsets.fromLTRB(10, 10, 10, 10),
            decoration: BoxDecoration(
              color: Colors.white,
              border: const Border(
                top: BorderSide(color: ChatUiTokens.hairline, width: 1),
              ),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.03),
                  offset: const Offset(0, -1),
                  blurRadius: 6,
                ),
              ],
            ),
            child: ValueListenableBuilder<VoiceRecordPhase>(
          valueListenable: _voiceRecorder.phaseNotifier,
          builder: (context, phase, _) {
            final recording = phase != VoiceRecordPhase.idle;
            return Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                if (!recording && !_isChatClosed)
                  IconButton(
                    onPressed: _pickAndSendImage,
                    tooltip: context.tr('chat.add_photo'),
                    icon: ShaderMask(
                      blendMode: BlendMode.srcIn,
                      shaderCallback: (bounds) => AppColors.primaryGradient.createShader(bounds),
                      child: const Icon(
                        Icons.photo_outlined,
                        color: Colors.white,
                      ),
                    ),
                  ),
                Expanded(
                  child: recording
                      ? VoiceRecordingStrip(
                          recorder: _voiceRecorder,
                          isBusy: _isSending,
                          onSend: _sendVoiceMessage,
                        )
                      : Container(
                          decoration: BoxDecoration(
                            color: ChatUiTokens.composerFill,
                            borderRadius: BorderRadius.circular(
                              ChatUiTokens.composerRadius,
                            ),
                          ),
                          padding: const EdgeInsets.symmetric(horizontal: 16),
                          child: TextField(
                            controller: _controller,
                            focusNode: _focusNode,
                            minLines: 1,
                            maxLines: 5,
                            textInputAction: TextInputAction.send,
                            onSubmitted: (_) => _sendMessage(),
                            style: ChatUiTokens.composer(
                              color: ChatUiTokens.textPrimary,
                            ),
                            decoration: InputDecoration(
                              hintText: context.tr('chat.input_hint'),
                              hintStyle: ChatUiTokens.composer(
                                color: ChatUiTokens.textMuted,
                              ),
                              border: InputBorder.none,
                              contentPadding: const EdgeInsets.symmetric(
                                vertical: 12,
                              ),
                            ),
                          ),
                        ),
                ),
                const SizedBox(width: 8),
                if (hasText && !recording)
                  GestureDetector(
                    onTap: _isSending ? null : _sendMessage,
                    child: Container(
                      width: ChatUiTokens.composerActionSize,
                      height: ChatUiTokens.composerActionSize,
                      decoration: BoxDecoration(
                        gradient: _isSending ? null : AppColors.primaryGradient,
                        color: _isSending ? Colors.grey[300] : null,
                        shape: BoxShape.circle,
                      ),
                      child: _isSending
                          ? const Padding(
                              padding: EdgeInsets.all(12),
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            )
                          : const Icon(
                              Icons.send_rounded,
                              color: Colors.white,
                              size: 20,
                            ),
                    ),
                  )
                else
                  VoiceRecordButton(
                    recorder: _voiceRecorder,
                    enabled: !_isSending && !_isChatClosed,
                    isBusy: _isSending,
                    onSend: _sendVoiceMessage,
                    onPermissionDenied: () {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text(context.tr('chat.mic_permission')),
                        ),
                      );
                    },
                  ),
              ],
            );
          },
        ),
      ),
      ],
      ),
    );
  }
}

class _ChatLinkText extends StatefulWidget {
  const _ChatLinkText({
    required this.text,
    required this.style,
    required this.onOpen,
  });

  final String text;
  final TextStyle style;
  final ValueChanged<String> onOpen;

  @override
  State<_ChatLinkText> createState() => _ChatLinkTextState();
}

class _ChatLinkTextState extends State<_ChatLinkText> {
  static final _urlPattern = RegExp(
    r'https?:\/\/[^\s<>]+',
    caseSensitive: false,
  );

  final List<TapGestureRecognizer> _recognizers = [];
  List<InlineSpan> _spans = const [];

  @override
  void initState() {
    super.initState();
    _rebuild();
  }

  @override
  void didUpdateWidget(covariant _ChatLinkText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.text != widget.text) _rebuild();
  }

  @override
  void dispose() {
    for (final recognizer in _recognizers) {
      recognizer.dispose();
    }
    super.dispose();
  }

  void _rebuild() {
    final previous = List<TapGestureRecognizer>.of(_recognizers);
    _recognizers.clear();
    if (previous.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        for (final recognizer in previous) {
          recognizer.dispose();
        }
      });
    }
    final spans = <InlineSpan>[];
    var cursor = 0;
    for (final match in _urlPattern.allMatches(widget.text)) {
      if (match.start > cursor) {
        spans.add(TextSpan(text: widget.text.substring(cursor, match.start)));
      }
      final raw = match.group(0)!;
      final trimmed = raw.replaceFirst(RegExp(r'[.,);]+$'), '');
      final tail = raw.substring(trimmed.length);
      final recognizer = TapGestureRecognizer()
        ..onTap = () => widget.onOpen(trimmed);
      _recognizers.add(recognizer);
      spans.add(
        TextSpan(
          text: trimmed,
          recognizer: recognizer,
          style: TextStyle(
            decoration: TextDecoration.underline,
            decorationColor: widget.style.color,
          ),
        ),
      );
      if (tail.isNotEmpty) spans.add(TextSpan(text: tail));
      cursor = match.end;
    }
    if (cursor < widget.text.length) {
      spans.add(TextSpan(text: widget.text.substring(cursor)));
    }
    _spans = spans;
  }

  @override
  Widget build(BuildContext context) {
    if (_spans.isEmpty) return Text(widget.text, style: widget.style);
    return Text.rich(TextSpan(style: widget.style, children: _spans));
  }
}
