import 'dart:convert';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:dlg_q/services/openai_service.dart';
import 'package:dlg_q/services/content_analyzer.dart';
import 'package:dlg_q/services/quiz_format.dart';

void main() {
  const sample = {
    'type': 'multiple_choice',
    'content': '20粒中16粒发芽，发芽率是多少？',
    'options': ['80%', '60%', '50%', '20%'],
    'answer': '80%',
    'explanation': '16除以20等于80%'
  };
  test('拒绝错误选项、未知题型、不完整配对和排序', () {
    expect(validQuestion(sample), isTrue);
    for (final patch in [
      {'type': 'unknown'},
      {'answer': 'A'},
      {
        'options': ['80%', '80%', '20%', '10%']
      },
      {
        'type': 'matching',
        'match_left': ['甲', '乙'],
        'match_right': ['一', '二'],
        'answer': '甲-一|乙-一'
      },
      {
        'type': 'ordering',
        'options': ['乙', '甲', '丙'],
        'answer': '甲|甲|丙'
      },
      {'type': 'fill_blank'},
      {'explanation': ' '},
    ]) {
      expect(validQuestion({...sample, ...patch}), isFalse);
    }
  });
  test('切换服务保留旧配置且不共用密钥', () async {
    SharedPreferences.setMockInitialValues({
      'ai_provider_id': 'deepseek',
      'ai_api_key': 'old',
      'ai_base_url': 'https://api.deepseek.com/v1',
      'ai_model': 'deepseek-chat'
    });
    expect((await AIConfig.load('openai')).key, isEmpty);
    await const AIConfig(
            'openai', 'https://api.openai.com/v1', 'gpt-6.2-sol', 'new')
        .save();
    expect((await AIConfig.load('deepseek')).key, 'old');
    expect((await AIConfig.load('deepseek')).model, 'deepseek-flash');
    expect((await AIConfig.load()).key, 'new');
  });
  test('移除的服务不沿用密钥', () async {
    SharedPreferences.setMockInitialValues(
        {'ai_provider_id': 'mimo', 'ai_api_key': 'old'});
    expect((await AIConfig.load()).key, isEmpty);
  });
  for (final preset in AIProviders.builtin) {
    test('${preset.name} 使用结构化输出，跳过推理内容和重复题', () async {
      SharedPreferences.setMockInitialValues({});
      await AIConfig(preset.id, preset.baseUrl, preset.models.first, 'test')
          .save();
      final dio = Dio();
      dio.interceptors.add(InterceptorsWrapper(onRequest: (req, handler) {
        expect(req.path, '${preset.baseUrl}/responses');
        expect(req.data['text']['format']['strict'], true);
        expect(req.data.containsKey('store'), preset.id == 'openai');
        handler.resolve(Response(requestOptions: req, statusCode: 200, data: {
          'status': 'completed',
          'output': [
            {'type': 'reasoning'},
            {
              'type': 'message',
              'content': [
                {
                  'type': 'output_text',
                  'text': jsonEncode({
                    'title': '发芽率',
                    'questions': [
                      sample,
                      sample,
                      {...sample, 'answer': 'A'}
                    ]
                  })
                }
              ]
            }
          ]
        }));
      }));
      final result = await ContentAnalyzer(OpenAIService(dio: dio))
          .analyze(text: '20粒中16粒发芽');
      expect(result.questions.single.answer, '80%');
    });
  }
}
