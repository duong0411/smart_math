import 'dart:convert';

import 'package:eduself_study_app/core/config/app_config.dart';
import 'package:eduself_study_app/core/error/result.dart';
import 'package:http/http.dart' as http;

/// Groq OpenAI-compatible chat client with multi-model failover.
///
/// Tries models in [models] order. On rate-limit / overload / missing model,
/// automatically switches to the next model. Image prompts use the vision model.
class GeminiClient {
  GeminiClient({
    http.Client? httpClient,
    List<String>? models,
    this.temperature = 0.2,
    this.maxOutputTokens = 8192,
  })  : _http = httpClient ?? http.Client(),
        models = List.unmodifiable(
          (models == null || models.isEmpty)
              ? AppConfig.geminiModelChain
              : models,
        );

  final http.Client _http;

  /// Accuracy-first chain; later entries are quota/failover fallbacks.
  final List<String> models;
  final double temperature;
  final int maxOutputTokens;

  static const _chatUrl =
      'https://api.groq.com/openai/v1/chat/completions';

  /// Last model that successfully answered (useful for UI / debug).
  String? lastUsedModel;

  Future<Result<String>> generate({
    required String apiKey,
    required String systemPrompt,
    required List<GeminiTurn> history,
    required String userMessage,
    GeminiImage? image,
    Duration timeout = const Duration(seconds: 55),
    List<String>? modelOverride,
  }) async {
    final key = apiKey.trim();
    if (key.isEmpty) {
      return const FailureResult(
        ValidationFailure('Chưa có Groq API key. Vào Cài đặt để dán key.'),
      );
    }

    final requested = (modelOverride == null || modelOverride.isEmpty)
        ? models
        : modelOverride;
    final chain = image == null
        ? requested
        : <String>[
            AppConfig.groqVisionModel,
            for (final model in requested)
              if (model != AppConfig.groqVisionModel) model,
          ];

    final userText = userMessage.trim().isEmpty
        ? (image != null
            ? 'Em gửi ảnh bài tập Toán. Hãy đọc kỹ đề trên ảnh, nêu lại đề ngắn gọn, rồi hướng dẫn em giải từng bước (chưa đưa đáp án ngay trừ khi em yêu cầu).'
            : '')
        : userMessage.trim();

    final userContent = image == null
        ? userText
        : <Map<String, Object?>>[
            {'type': 'text', 'text': userText},
            {
              'type': 'image_url',
              'image_url': {
                'url': 'data:${image.mimeType};base64,${image.base64}',
              },
            },
          ];

    final messages = <Map<String, Object?>>[
      {'role': 'system', 'content': systemPrompt},
      for (final turn in history)
        if (turn.text.trim().isNotEmpty)
          {
            'role': turn.role == GeminiRole.user ? 'user' : 'assistant',
            'content': turn.text.trim(),
          },
      {'role': 'user', 'content': userContent},
    ];

    Failure? lastFailure;
    final tried = <String>[];

    for (final model in chain) {
      tried.add(model);
      final body = jsonEncode({
        'model': model,
        'messages': messages,
        'temperature': temperature,
        'max_tokens': maxOutputTokens,
      });

      try {
        final response = await _http
            .post(
              Uri.parse(_chatUrl),
              headers: {
                'Content-Type': 'application/json',
                'Authorization': 'Bearer $key',
              },
              body: body,
            )
            .timeout(timeout);

        if (response.statusCode == 401 || response.statusCode == 403) {
          final detail = _errorDetail(response.body);
          // Auth errors won't be fixed by switching models.
          return FailureResult(
            ApiFailure(
              detail == null || detail.isEmpty
                  ? 'Groq API key bị từ chối (HTTP ${response.statusCode}). '
                      'Tạo key tại console.groq.com (bắt đầu bằng gsk_).'
                  : 'Groq API key bị từ chối: $detail',
              statusCode: response.statusCode,
            ),
          );
        }

        if (_shouldFailover(response.statusCode, response.body)) {
          lastFailure = ApiFailure(
            _errorDetail(response.body) ??
                'Model $model bị giới hạn (HTTP ${response.statusCode}).',
            statusCode: response.statusCode,
          );
          continue;
        }

        if (response.statusCode < 200 || response.statusCode >= 300) {
          lastFailure = ApiFailure(
            _errorDetail(response.body) ??
                'Groq lỗi HTTP ${response.statusCode}. Thử lại sau.',
            statusCode: response.statusCode,
          );
          // Model missing / server errors: try next model in the chain.
          if (response.statusCode == 404 || response.statusCode >= 500) {
            continue;
          }
          return FailureResult(lastFailure);
        }

        final decoded = jsonDecode(response.body);
        if (decoded is! Map<String, dynamic>) {
          lastFailure = const AiFailure();
          continue;
        }

        // Blocked / empty candidates → try next model.
        if (_isBlockedOrEmpty(decoded)) {
          lastFailure = const AiFailure(
            'Model từ chối hoặc không trả lời được. Đang thử model khác…',
          );
          continue;
        }

        final text = _extractGroqText(decoded);
        if (text == null || text.trim().isEmpty) {
          lastFailure = const AiFailure();
          continue;
        }

        lastUsedModel = model;
        return Success(text.trim());
      } on Object catch (e) {
        lastFailure = NetworkFailure('Không kết nối được Groq ($model): $e');
        // Network blip: try next model.
        continue;
      }
    }

    final triedList = tried.join(' → ');
    final detail = lastFailure?.message ?? 'Không nhận được phản hồi AI.';
    final status = switch (lastFailure) {
      ApiFailure(:final statusCode) => statusCode,
      _ => null,
    };
    return FailureResult(
      ApiFailure(
        'Tất cả model đều thất bại ($triedList). $detail',
        statusCode: status,
      ),
    );
  }

  bool _shouldFailover(int statusCode, String body) {
    if (statusCode == 429) return true;
    if (statusCode == 503) return true;
    final lower = body.toLowerCase();
    const markers = [
      'resource_exhausted',
      'quota',
      'rate limit',
      'rate_limit',
      'exceeded',
      'too many requests',
      'high demand',
      'temporarily unavailable',
      'overloaded',
      'model is overloaded',
      'try again later',
    ];
    for (final m in markers) {
      if (lower.contains(m)) return true;
    }
    return false;
  }

  bool _isBlockedOrEmpty(Map<String, dynamic> body) {
    final choices = body['choices'];
    if (choices is List && choices.isNotEmpty) {
      final first = choices.first;
      if (first is! Map) return true;
      final finish = first['finish_reason']?.toString().toLowerCase();
      if (finish == 'content_filter') return true;
      return false;
    }
    return true;
  }

  String? _extractGroqText(Map<String, dynamic> body) {
    final choices = body['choices'];
    if (choices is! List || choices.isEmpty) return null;
    final first = choices.first;
    if (first is! Map) return null;
    final message = first['message'];
    if (message is! Map) return null;
    final content = message['content'];
    if (content is String && content.trim().isNotEmpty) return content;
    final reasoning = message['reasoning'];
    if (reasoning is String && reasoning.trim().isNotEmpty) return reasoning;
    return null;
  }

  String? _errorDetail(String body) {
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map && decoded['error'] is Map) {
        final msg = (decoded['error'] as Map)['message'];
        if (msg is String && msg.trim().isNotEmpty) return msg.trim();
      }
    } on Object {
      // ignore
    }
    return null;
  }
}

enum GeminiRole { user, model }

class GeminiTurn {
  const GeminiTurn({required this.role, required this.text});
  final GeminiRole role;
  final String text;
}

class GeminiImage {
  const GeminiImage({required this.base64, required this.mimeType});
  final String base64;
  final String mimeType;
}
