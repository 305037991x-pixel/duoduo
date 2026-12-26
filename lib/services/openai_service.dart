import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'content_extractor.dart';

/// AI 厂商预设
class AIProviderPreset {
  final String id;
  final String name;
  final String baseUrl;
  final List<String> models;
  final String keyHelpUrl;
  final String keyHint;

  const AIProviderPreset({
    required this.id,
    required this.name,
    required this.baseUrl,
    required this.models,
    required this.keyHelpUrl,
    required this.keyHint,
  });
}

/// 内置 AI 厂商列表
class AIProviders {
  static const List<AIProviderPreset> builtin = [
    AIProviderPreset(
      id: 'openai',
      name: 'OpenAI',
      baseUrl: 'https://api.openai.com/v1',
      models: ['gpt-6.2-sol', 'gpt-6.3-astra', 'gpt-6-luna'],
      keyHelpUrl: 'https://platform.openai.com/api-keys',
      keyHint: 'sk-...',
    ),
    AIProviderPreset(
      id: 'deepseek',
      name: 'DeepSeek',
      baseUrl: 'https://api.deepseek.com',
      models: ['deepseek-flash', 'deepseek-v4-pro'],
      keyHelpUrl: 'https://platform.deepseek.com/api_keys',
      keyHint: 'sk-...',
    ),
  ];

  static AIProviderPreset? getById(String id) {
    for (final p in builtin) {
      if (p.id == id) return p;
    }
    return null;
  }
}

class AIConfig {
  final String provider, baseUrl, model, key;
  const AIConfig(this.provider, this.baseUrl, this.model, this.key);

  static Future<AIConfig> load([String? selection]) async {
    final prefs = await SharedPreferences.getInstance();
    final old = prefs.getString('ai_provider_id');
    final current = old == 'custom' ? 'openai' : old;
    final preset = AIProviders.getById(selection ?? current ?? '') ??
        AIProviders.builtin.first;
    final id = preset.id;
    final saved = prefs.getString('ai_config_$id');
    if (saved != null) {
      final data = jsonDecode(saved);
      return AIConfig(id, data['baseUrl'], data['model'], data['key']);
    }
    final legacy = current == id;
    final url = legacy ? prefs.getString('ai_base_url') : null;
    final original = legacy && url != null && url.isNotEmpty;
    final oldOpenAI =
        old == null && id == 'openai' && prefs.containsKey('openai_api_key');
    var model = original ? prefs.getString('ai_model') : null;
    if (url == 'https://api.openai.com/v1' &&
        ['gpt-4-turbo', 'gpt-4o', 'gpt-4o-mini'].contains(model)) {
      model = null;
    }
    if (id == 'deepseek' &&
        [
          'deepseek-chat',
          'deepseek-reasoner',
          'deepseek-v4-flash',
        ].contains(model)) {
      model = null;
    }
    final key = original
        ? prefs.getString('ai_api_key')
        : oldOpenAI
            ? prefs.getString('openai_api_key')
            : null;
    return AIConfig(
      id,
      original && !(id == 'deepseek' && url == 'https://api.deepseek.com/v1')
          ? url
          : preset.baseUrl,
      model ?? preset.models.first,
      key ?? '',
    );
  }

  Future<void> _write(SharedPreferences prefs) async {
    await prefs.setString(
      'ai_config_$provider',
      jsonEncode({'baseUrl': baseUrl, 'model': model, 'key': key}),
    );
  }

  Future<void> save() async {
    final prefs = await SharedPreferences.getInstance();
    final previous = await load();
    if (previous.provider != provider &&
        previous.key.isNotEmpty &&
        !prefs.containsKey('ai_config_${previous.provider}')) {
      await previous._write(prefs);
    }
    await _write(prefs);
    await prefs.setString('ai_provider_id', provider);
    for (final name in [
      'ai_base_url',
      'ai_model',
      'ai_api_key',
      'openai_api_key',
      'openai_model',
    ]) {
      await prefs.remove(name);
    }
  }
}

class OpenAIService {
  final Dio _dio;
  OpenAIService({Dio? dio})
      : _dio = dio ??
            Dio(
              BaseOptions(
                connectTimeout: const Duration(seconds: 30),
                receiveTimeout: const Duration(seconds: 120),
              ),
            );

  Future<bool> hasApiKey() async => (await AIConfig.load()).key.isNotEmpty;

  Future<String> chatCompletion({
    required String systemPrompt,
    required String userContent,
    List<ExtractedFile>? files,
    AIConfig? config,
    Map<String, dynamic>? schema,
  }) async {
    final cfg = config ?? await AIConfig.load();
    if (cfg.key.isEmpty) throw Exception('请先在设置中填写 API Key');
    final base = cfg.baseUrl.replaceFirst(RegExp(r'/+$'), '');
    final uri = Uri.tryParse(base);
    if (uri == null ||
        !uri.hasAuthority ||
        !['http', 'https'].contains(uri.scheme) ||
        cfg.model.isEmpty) {
      throw Exception('请检查接口地址和模型名称');
    }
    final deep = uri.host == 'api.deepseek.com';
    if ((cfg.provider == 'deepseek') != deep) {
      throw Exception('请在对应的服务下填写接口地址和密钥');
    }
    final responses = deep ||
        base.endsWith('/responses') ||
        (uri.host == 'api.openai.com' && !base.endsWith('/chat/completions'));
    final url = deep
        ? 'https://api.deepseek.com/responses'
        : base.endsWith('/responses') || base.endsWith('/chat/completions')
            ? base
            : responses
                ? '$base/responses'
                : '$base/chat/completions';
    final options = Options(headers: {'Authorization': 'Bearer ${cfg.key}'});
    final parts = <Map<String, dynamic>>[
      {'type': responses ? 'input_text' : 'text', 'text': userContent},
    ];
    void addImage(String mime, String data) {
      final src = 'data:$mime;base64,$data';
      parts.add(
        responses
            ? {'type': 'input_image', 'image_url': src}
            : {
                'type': 'image_url',
                'image_url': {'url': src},
              },
      );
    }

    for (final file in files ?? <ExtractedFile>[]) {
      if (!file.mime.startsWith('image/')) {
        throw const FormatException('请先在本机解析文档');
      }
      addImage(file.mime, file.base64);
    }
    final user = {
      'role': 'user',
      'content': parts.length == 1 ? userContent : parts,
    };
    final result = await _dio.post(
      url,
      options: options,
      data: {
        'model': cfg.model,
        if (responses) ...{
          'instructions': systemPrompt,
          'input': [user],
          if (!deep) 'store': false,
          if (deep) 'reasoning': {'effort': schema == null ? 'low' : 'high'},
          if (schema != null)
            'text': {
              'format': {
                'type': 'json_schema',
                'name': 'quiz',
                'strict': true,
                'schema': schema,
              },
            },
        } else
          'messages': [
            {'role': 'system', 'content': systemPrompt},
            user,
          ],
      },
    );
    final data = result.data as Map;
    if (responses) {
      if (data['status'] != 'completed') throw Exception('生成未完成，请减少题量或缩短材料');
      for (final item in data['output']) {
        if (item['type'] != 'message') continue;
        for (final part in item['content']) {
          if (part['type'] == 'output_text' &&
              (part['text'] as String).trim().isNotEmpty) {
            return part['text'];
          }
        }
      }
    } else {
      for (final choice in data['choices']) {
        if (choice['finish_reason'] == 'length') {
          throw Exception('输出被截断，请减少题量');
        }
        final content = choice['message']['content'];
        if (content is String && content.trim().isNotEmpty) return content;
      }
    }
    throw Exception('模型没有返回可用内容，请检查材料');
  }
}
