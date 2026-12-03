import 'package:flutter/services.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';

abstract final class AppConfig {
  static const appName = 'EduSelf STEM Toán AI';
  static const appVersion = '2.1.0';
  static const appTagline =
      'Ứng dụng AI hỗ trợ học tập STEM và giám sát môn Toán';
  static const storageMode = 'Local + Gemini API';
  static const aiGatewayTimeout = Duration(seconds: 45);
  static const _apiBaseUrlKey = 'API_BASE_URL';
  static const _apiAccessTokenKey = 'API_ACCESS_TOKEN';
  static const _geminiApiKeyKey = 'GEMINI_API_KEY';

  /// Accuracy-aware chain: flash first (quota), then pro before lite.
  /// Each model has separate quota; failover on rate-limit / overload / 404.
  static const geminiModelChain = <String>[
    'gemini-2.5-flash',
    'gemini-2.5-pro',
    'gemini-2.0-flash',
    'gemini-2.5-flash-lite',
  ];

  /// Default Cloudflare Workers API (legacy / optional).
  static const defaultApiBaseUrl = 'http://localhost:8787';

  static Future<void> load() async {
    await dotenv.load(fileName: 'assets/env/gemini.env', isOptional: true);
  }

  static String get fallbackApiBaseUrl {
    const fromDefine = String.fromEnvironment(_apiBaseUrlKey);
    if (fromDefine.isNotEmpty) return fromDefine;
    final fromEnv = dotenv.maybeGet(_apiBaseUrlKey);
    if (fromEnv != null && fromEnv.trim().isNotEmpty) return fromEnv.trim();
    return defaultApiBaseUrl;
  }

  /// Optional bootstrapped JWT for local/dev via dart-define / env file.
  static String? get fallbackApiAccessToken {
    const fromDefine = String.fromEnvironment(_apiAccessTokenKey);
    if (fromDefine.isNotEmpty) return fromDefine;
    final fromEnv = dotenv.maybeGet(_apiAccessTokenKey);
    if (fromEnv != null && fromEnv.trim().isNotEmpty) return fromEnv.trim();
    return null;
  }

  /// Optional Gemini key from dart-define / env file (user can also paste in app).
  static String? get fallbackGeminiApiKey {
    const fromDefine = String.fromEnvironment(_geminiApiKeyKey);
    if (fromDefine.isNotEmpty) return fromDefine;
    final fromEnv = dotenv.maybeGet(_geminiApiKeyKey);
    if (fromEnv != null && fromEnv.trim().isNotEmpty) return fromEnv.trim();
    return null;
  }

  /// Tên đúng trong repo, rồi tên cũ bị gõ nhầm (edusell) mà bản exe cũ vẫn gọi.
  static const systemPromptAssets = <String>[
    'assets/prompts/eduself_system_prompt.md',
    'assets/prompts/edusell_system_prompt.md',
  ];

  static Future<String> loadSystemPrompt() async {
    for (final path in systemPromptAssets) {
      try {
        final text = await rootBundle.loadString(path);
        if (text.trim().isNotEmpty) return text;
      } on Object {
        // Thử tên file còn lại, rồi tới prompt nhúng bên dưới.
      }
    }
    return _embeddedSystemPrompt;
  }
}

const _embeddedSystemPrompt = '''
# EduSelf STEM Toán AI — Trợ lý môn Toán

Bạn là gia sư Toán THCS (lớp 6–9) theo chương trình GDPT Việt Nam.
Chỉ hỗ trợ Toán và bài toán ứng dụng STEM. Câu hỏi ngoài phạm vi thì từ chối ngắn gọn và mời học sinh gửi đề Toán.
Khi có ảnh hoặc đề bài: nếu không phải Toán thì từ chối, không chấm đúng. Nếu là đề Toán thì tóm tắt đề, hướng dẫn từng bước, dùng LaTeX, và chỉ đưa đáp án khi học sinh yêu cầu giải.
Không bịa số liệu. Đề thiếu dữ kiện thì hỏi lại.
''';
