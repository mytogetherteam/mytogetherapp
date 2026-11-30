import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:mytogetherapp/core/theme/app_colors.dart';
import 'package:mytogetherapp/features/chat/data/models/chat_translation_model.dart';

class ChatTranslationPopover extends StatefulWidget {
  final String text;
  final ChatTranslationResult? initialResult;
  final Future<ChatTranslationResult?> Function(String text) onTranslate;

  const ChatTranslationPopover({
    super.key,
    required this.text,
    this.initialResult,
    required this.onTranslate,
  });

  static Future<ChatTranslationResult?> show(
    BuildContext context, {
    required String text,
    ChatTranslationResult? initialResult,
    required Future<ChatTranslationResult?> Function(String text) onTranslate,
  }) {
    return showModalBottomSheet<ChatTranslationResult>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      barrierColor: Colors.black54,
      builder: (ctx) => ChatTranslationPopover(
        text: text,
        initialResult: initialResult,
        onTranslate: onTranslate,
      ),
    );
  }

  @override
  State<ChatTranslationPopover> createState() => _ChatTranslationPopoverState();
}

class _ChatTranslationPopoverState extends State<ChatTranslationPopover> {
  ChatTranslationResult? _result;
  bool _isLoading = false;
  String? _errorMessage;
  String? _copiedKey;
  bool _showAllLanguages = false;

  @override
  void initState() {
    super.initState();
    _result = widget.initialResult;
    if (_result == null) {
      _loadTranslation();
    }
  }

  Future<void> _loadTranslation() async {
    if (!mounted) return;
    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    try {
      final res = await widget.onTranslate(widget.text);
      if (!mounted) return;
      if (res != null) {
        setState(() {
          _result = res;
          _isLoading = false;
        });
      } else {
        setState(() {
          _isLoading = false;
          _errorMessage = 'ဘာသာပြန်ရန် မအောင်မြင်ပါ။ အင်တာနက်လိုင်း စစ်ဆေးပြီး ပြန်ကြိုးစားပါ။';
        });
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _errorMessage = 'ဘာသာပြန်စနစ် အခက်အခဲရှိနေပါသည်။ ပြန်လည်ကြိုးစားပေးပါ။';
      });
    }
  }

  void _copyToClipboard(String text, String key) {
    Clipboard.setData(ClipboardData(text: text));
    HapticFeedback.lightImpact();
    setState(() => _copiedKey = key);
    Future.delayed(const Duration(seconds: 2), () {
      if (mounted && _copiedKey == key) {
        setState(() => _copiedKey = null);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final maxHeight = MediaQuery.of(context).size.height * 0.88;

    final sheetBg = isDark ? const Color(0xFF1E293B) : Colors.white;
    final dividerColor = isDark ? const Color(0xFF334155) : const Color(0xFFE2E8F0);
    final headerTextColor = isDark ? Colors.white : const Color(0xFF0F172A);
    final headerSubColor = isDark ? const Color(0xFF94A3B8) : const Color(0xFF64748B);

    return Container(
      constraints: BoxConstraints(maxHeight: maxHeight),
      decoration: BoxDecoration(
        color: sheetBg,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        boxShadow: const [
          BoxShadow(
            color: Colors.black26,
            blurRadius: 20,
            offset: Offset(0, -4),
          ),
        ],
      ),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Grab Handle
            Container(
              margin: const EdgeInsets.only(top: 10, bottom: 6),
              width: 44,
              height: 4,
              decoration: BoxDecoration(
                color: isDark ? const Color(0xFF475569) : Colors.grey.shade300,
                borderRadius: BorderRadius.circular(2),
              ),
            ),

            // Header Row
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
              child: Row(
                children: [
                  Container(
                    width: 38,
                    height: 38,
                    decoration: const BoxDecoration(
                      gradient: AppColors.primaryGradient,
                      borderRadius: BorderRadius.all(Radius.circular(12)),
                    ),
                    child: const Icon(
                      Icons.translate_rounded,
                      color: Colors.white,
                      size: 20,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Message Translation',
                          style: GoogleFonts.poppins(
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                            color: headerTextColor,
                          ),
                        ),
                        Text(
                          'စကားပြော ဘာသာပြန်စနစ် (TH • MM • EN)',
                          style: GoogleFonts.padauk(
                            fontSize: 12,
                            color: headerSubColor,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    icon: Icon(Icons.close_rounded, color: headerSubColor),
                    onPressed: () => Navigator.of(context).pop(_result),
                  ),
                ],
              ),
            ),
            Divider(height: 1, color: dividerColor),

            // Content Body
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(20),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // Original Message Box
                    _buildOriginalCard(isDark),

                    const SizedBox(height: 16),

                    // Translation State
                    if (_isLoading)
                      _buildLoadingIndicator(isDark)
                    else if (_errorMessage != null)
                      _buildErrorView(isDark)
                    else if (_result != null)
                      _buildTranslationsView(_result!, isDark),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildOriginalCard(bool isDark) {
    final isCopied = _copiedKey == 'orig';
    final detectedName = _result?.detectedLangName ?? 'Detecting...';
    final detectedFlag = _result?.detectedLangFlag ?? '🌐';

    final cardBg = isDark ? const Color(0xFF0F172A) : const Color(0xFFF8FAFC);
    final borderColor = isDark ? const Color(0xFF334155) : const Color(0xFFE2E8F0);
    final badgeBg = isDark ? const Color(0xFF1E293B) : Colors.white;
    final badgeBorder = isDark ? const Color(0xFF475569) : const Color(0xFFCBD5E1);
    final textColor = isDark ? const Color(0xFFF1F5F9) : const Color(0xFF1E293B);

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: borderColor),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: badgeBg,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: badgeBorder),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(detectedFlag, style: const TextStyle(fontSize: 13)),
                    const SizedBox(width: 4),
                    Text(
                      detectedName,
                      style: GoogleFonts.poppins(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: isDark ? const Color(0xFFCBD5E1) : const Color(0xFF475569),
                      ),
                    ),
                  ],
                ),
              ),
              const Spacer(),
              InkWell(
                onTap: () => _copyToClipboard(widget.text, 'orig'),
                borderRadius: BorderRadius.circular(6),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  child: Row(
                    children: [
                      Icon(
                        isCopied ? Icons.check_circle_rounded : Icons.copy_rounded,
                        size: 14,
                        color: isCopied ? const Color(0xFF10B981) : const Color(0xFF64748B),
                      ),
                      const SizedBox(width: 4),
                      Text(
                        isCopied ? 'Copied' : 'Copy',
                        style: GoogleFonts.poppins(
                          fontSize: 11,
                          fontWeight: FontWeight.w500,
                          color: isCopied ? const Color(0xFF10B981) : const Color(0xFF64748B),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          SelectableText(
            widget.text,
            style: GoogleFonts.poppins(
              fontSize: 14,
              color: textColor,
              height: 1.45,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildLoadingIndicator(bool isDark) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(vertical: 36, horizontal: 16),
      child: Column(
        children: [
          const SizedBox(
            width: 32,
            height: 32,
            child: CircularProgressIndicator(
              strokeWidth: 3,
              valueColor: AlwaysStoppedAnimation<Color>(AppColors.primary),
            ),
          ),
          const SizedBox(height: 16),
          Text(
            'Translating into 3 Languages...',
            style: GoogleFonts.poppins(
              fontSize: 14,
              fontWeight: FontWeight.w600,
              color: isDark ? Colors.white : const Color(0xFF1E293B),
            ),
          ),
          const SizedBox(height: 4),
          Text(
            'မြန်မာ • ภาษาไทย • English သို့ ဘာသာပြန်နေပါသည်',
            style: GoogleFonts.padauk(
              fontSize: 12,
              color: isDark ? const Color(0xFF94A3B8) : const Color(0xFF64748B),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildErrorView(bool isDark) {
    final errorBg = isDark ? const Color(0xFF450A0A) : const Color(0xFFFEF2F2);
    final errorBorder = isDark ? const Color(0xFF7F1D1D) : const Color(0xFFFECACA);
    final errorTextColor = isDark ? const Color(0xFFFCA5A5) : const Color(0xFF991B1B);

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: errorBg,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: errorBorder),
      ),
      child: Column(
        children: [
          const Icon(
            Icons.error_outline_rounded,
            color: Color(0xFFEF4444),
            size: 32,
          ),
          const SizedBox(height: 8),
          Text(
            _errorMessage ?? 'Translation failed',
            textAlign: TextAlign.center,
            style: GoogleFonts.padauk(
              fontSize: 13,
              color: errorTextColor,
              height: 1.4,
            ),
          ),
          const SizedBox(height: 12),
          TextButton.icon(
            onPressed: _loadTranslation,
            icon: const Icon(Icons.refresh_rounded, size: 16),
            label: const Text('Try Again (ပြန်ကြိုးစားမည်)'),
            style: TextButton.styleFrom(
              foregroundColor: AppColors.primary,
              textStyle: GoogleFonts.poppins(fontWeight: FontWeight.w600, fontSize: 13),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTranslationsView(ChatTranslationResult result, bool isDark) {
    final targets = result.targetTranslations;

    final allCards = <ChatTranslationCardData>[
      ...targets,
    ];

    if (_showAllLanguages) {
      final lang = result.detectedLang.toLowerCase();
      if (lang == 'en') {
        allCards.add(ChatTranslationCardData(
          languageCode: 'en',
          title: 'English (Original)',
          flag: '🇬🇧',
          text: result.en.isNotEmpty ? result.en : result.original,
        ));
      } else if (lang == 'my') {
        allCards.add(ChatTranslationCardData(
          languageCode: 'my',
          title: 'မြန်မာဘာသာ (Original)',
          flag: '🇲🇲',
          text: result.my.isNotEmpty ? result.my : result.original,
        ));
      } else {
        allCards.add(ChatTranslationCardData(
          languageCode: 'th',
          title: 'ภาษาไทย (Original)',
          flag: '🇹🇭',
          text: result.th.isNotEmpty ? result.th : result.original,
        ));
      }
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Icon(
              Icons.auto_awesome_rounded,
              color: AppColors.primary,
              size: 16,
            ),
            const SizedBox(width: 6),
            Text(
              'Translations (ဘာသာပြန်ဆိုချက်များ)',
              style: GoogleFonts.poppins(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: isDark ? const Color(0xFFCBD5E1) : const Color(0xFF334155),
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        for (int i = 0; i < allCards.length; i++) ...[
          _buildTranslationCard(allCards[i], 'card_$i', isDark),
          if (i < allCards.length - 1) const SizedBox(height: 12),
        ],
        const SizedBox(height: 12),
        Center(
          child: TextButton.icon(
            onPressed: () {
              setState(() => _showAllLanguages = !_showAllLanguages);
            },
            icon: Icon(
              _showAllLanguages
                  ? Icons.unfold_less_rounded
                  : Icons.unfold_more_rounded,
              size: 16,
              color: isDark ? const Color(0xFF94A3B8) : const Color(0xFF64748B),
            ),
            label: Text(
              _showAllLanguages
                  ? 'Show fewer languages'
                  : 'View all 3 languages (TH • MM • EN)',
              style: GoogleFonts.poppins(
                fontSize: 12,
                fontWeight: FontWeight.w500,
                color: isDark ? const Color(0xFF94A3B8) : const Color(0xFF64748B),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildTranslationCard(ChatTranslationCardData card, String copyKey, bool isDark) {
    final isCopied = _copiedKey == copyKey;

    final cardBg = isDark ? const Color(0xFF0F172A) : Colors.white;
    final cardTitleColor = isDark ? Colors.white : const Color(0xFF0F172A);
    final cardTextColor = isDark ? const Color(0xFFE2E8F0) : const Color(0xFF1E293B);
    final btnBg = isCopied
        ? const Color(0xFFD1FAE5)
        : (isDark ? const Color(0xFF1E293B) : const Color(0xFFF1F5F9));
    final btnTextColor = isCopied
        ? const Color(0xFF059669)
        : (isDark ? const Color(0xFFCBD5E1) : const Color(0xFF475569));

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: const Color(0xFFED3973).withValues(alpha: isDark ? 0.4 : 0.25),
          width: 1.2,
        ),
        boxShadow: [
          BoxShadow(
            color: isDark ? Colors.black38 : const Color(0x08000000),
            blurRadius: 8,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(card.flag, style: const TextStyle(fontSize: 16)),
              const SizedBox(width: 6),
              Text(
                card.title,
                style: GoogleFonts.poppins(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: cardTitleColor,
                ),
              ),
              const Spacer(),
              InkWell(
                onTap: () => _copyToClipboard(card.text, copyKey),
                borderRadius: BorderRadius.circular(8),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                  decoration: BoxDecoration(
                    color: btnBg,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        isCopied ? Icons.check_circle_rounded : Icons.copy_rounded,
                        size: 13,
                        color: btnTextColor,
                      ),
                      const SizedBox(width: 4),
                      Text(
                        isCopied ? 'Copied' : 'Copy',
                        style: GoogleFonts.poppins(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: btnTextColor,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          SelectableText(
            card.text,
            style: GoogleFonts.poppins(
              fontSize: 14,
              color: cardTextColor,
              height: 1.5,
              fontWeight: FontWeight.w400,
            ),
          ),
        ],
      ),
    );
  }
}
