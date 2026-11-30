class ChatTranslationResult {
  final String original;
  final String detectedLang; // 'en', 'my', 'th'
  final String en;
  final String my;
  final String th;

  const ChatTranslationResult({
    required this.original,
    required this.detectedLang,
    required this.en,
    required this.my,
    required this.th,
  });

  factory ChatTranslationResult.fromJson(Map<String, dynamic> json) {
    final translations = json['translations'] is Map
        ? (json['translations'] as Map).cast<String, dynamic>()
        : <String, dynamic>{};

    return ChatTranslationResult(
      original: json['original']?.toString() ?? '',
      detectedLang: json['detectedLang']?.toString() ?? 'en',
      en: translations['en']?.toString() ?? json['en']?.toString() ?? '',
      my: translations['my']?.toString() ?? json['my']?.toString() ?? '',
      th: translations['th']?.toString() ?? json['th']?.toString() ?? '',
    );
  }

  String get detectedLangName {
    switch (detectedLang.toLowerCase()) {
      case 'my':
        return 'မြန်မာဘာသာ (Myanmar)';
      case 'th':
        return 'ภาษาไทย (Thai)';
      case 'en':
      default:
        return 'English';
    }
  }

  String get detectedLangFlag {
    switch (detectedLang.toLowerCase()) {
      case 'my':
        return '🇲🇲';
      case 'th':
        return '🇹🇭';
      case 'en':
      default:
        return '🇬🇧';
    }
  }

  /// Target translation cards.
  /// If input is English -> shows Myanmar and Thai.
  /// If input is Myanmar -> shows Thai and English.
  /// If input is Thai -> shows Myanmar and English.
  List<ChatTranslationCardData> get targetTranslations {
    final lang = detectedLang.toLowerCase();
    if (lang == 'en') {
      return [
        ChatTranslationCardData(
          languageCode: 'my',
          title: 'မြန်မာဘာသာ (Myanmar)',
          flag: '🇲🇲',
          text: my.isNotEmpty ? my : original,
        ),
        ChatTranslationCardData(
          languageCode: 'th',
          title: 'ภาษาไทย (Thai)',
          flag: '🇹🇭',
          text: th.isNotEmpty ? th : original,
        ),
      ];
    } else if (lang == 'my') {
      return [
        ChatTranslationCardData(
          languageCode: 'th',
          title: 'ภาษาไทย (Thai)',
          flag: '🇹🇭',
          text: th.isNotEmpty ? th : original,
        ),
        ChatTranslationCardData(
          languageCode: 'en',
          title: 'English',
          flag: '🇬🇧',
          text: en.isNotEmpty ? en : original,
        ),
      ];
    } else {
      return [
        ChatTranslationCardData(
          languageCode: 'my',
          title: 'မြန်မာဘာသာ (Myanmar)',
          flag: '🇲🇲',
          text: my.isNotEmpty ? my : original,
        ),
        ChatTranslationCardData(
          languageCode: 'en',
          title: 'English',
          flag: '🇬🇧',
          text: en.isNotEmpty ? en : original,
        ),
      ];
    }
  }
}

class ChatTranslationCardData {
  final String languageCode;
  final String title;
  final String flag;
  final String text;

  const ChatTranslationCardData({
    required this.languageCode,
    required this.title,
    required this.flag,
    required this.text,
  });
}
