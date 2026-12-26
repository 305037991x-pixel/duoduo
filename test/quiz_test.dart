import 'package:dlg_q/services/quiz_grader.dart';
import 'package:dlg_q/services/gateway_client.dart';
import 'package:dlg_q/services/material_parser.dart';
import 'package:dlg_q/services/review_scheduler.dart';
import 'package:dlg_q/data/models/question.dart';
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
  test('配对无关顺序且保留右项连字符', () {
    expect(
        QuizGrader.gradeMatching({'乙': 'b-c', '甲': 'a'}, '甲-a|乙-b-c'), isTrue);
    expect(QuizGrader.gradeMatching({'甲': 'a'}, '甲-a|乙-b-c'), isFalse);
  });
  test('填空保留语义和符号，明确等价才快判', () {
    for (final pair in [
      ('３．１４０', '3.14'),
      ('50％', '0.5'),
      ('1000 m', '1km'),
      (' 甲   乙 ', '甲 乙')
    ]) {
      expect(QuizGrader.gradeFillBlankLocal(pair.$1, pair.$2), Grade.correct);
    }
    for (final pair in [
      ('Co', 'CO'),
      ('-1', '1'),
      ('3', '4'),
      ('1km', '1kg')
    ]) {
      expect(QuizGrader.gradeFillBlankLocal(pair.$1, pair.$2), Grade.wrong);
    }
    expect(QuizGrader.gradeFillBlankLocal('别名', '原名'), Grade.ambiguous);
  });
  test('问答判题超时、无口令、异常响应待自评', () async {
    SharedPreferences.setMockInitialValues({});
    expect(await QuizGrader.judge(() => GatewayClient().judge({})),
        Grade.pendingSelfEval);
    expect(await QuizGrader.judge(() async => throw Exception()),
        Grade.pendingSelfEval);
    expect(await QuizGrader.judge(() async => {}), Grade.pendingSelfEval);
    expect(
        await QuizGrader.judge(() async => {'correct': true}), Grade.correct);
    expect(await QuizGrader.judge(() async => {'correct': false}), Grade.wrong);
  });
  test('同日重复不升级，隔日升级，答错重置', () {
    final now = DateTime(2026, 1, 2);
    for (final (i, days) in [1, 3, 7, 14, 30, 30].indexed) {
      final q = Question.fromMap(
          {...Question.fromJson(sample, '').toMap(), 'repetitions': i});
      expect(ReviewScheduler.next(q, 'correct', now, previous: now), isEmpty);
      expect(ReviewScheduler.next(q, 'correct', now, retry: true), isEmpty);
      expect(
          ReviewScheduler.next(q, 'correct', now,
              previous: DateTime(2026))['interval_days'],
          days);
      expect(ReviewScheduler.next(q, 'wrong', now)['repetitions'], 0);
    }
  });
  test('网关仅送勾选块、透传幂等 ID、拒绝伪造引文', () async {
    SharedPreferences.setMockInitialValues({'gateway_token': 'secret'});
    final dio = Dio();
    final id = newId();
    final chunks = [
      for (final i in [1, 2])
        MaterialChunk({
          'id': 'c$i',
          'material_id': 'a' * 64,
          'chapter_title': '第一章',
          'content': '20粒中16粒发芽'
        })
    ];
    int calls = 0;
    dio.interceptors.add(InterceptorsWrapper(onRequest: (req, h) {
      calls++;
      expect(req.headers['Authorization'], 'Bearer secret');
      expect(req.path, endsWith('/api/v1/quiz/generate'));
      if (calls <= 2) {
        expect(req.data['request_id'], id);
        expect(req.data['chunks'], hasLength(2));
      } else {
        expect(req.data['chunks'], hasLength(1));
      }
      expect(req.data['material_hash'], 'a' * 16);
      h.resolve(Response(requestOptions: req, data: {
        'rules_version': 'r1',
        'questions': [
          {...sample, 'source_chunk_id': 'c3', 'evidence_quote': '20粒'},
          {...sample, 'source_chunk_id': 'c1', 'evidence_quote': '编造'},
          {
            ...sample,
            'source_chunk_id': calls <= 2 ? 'c2' : 'c1',
            'evidence_quote': '16粒'
          }
        ]
      }));
    }));
    final analyzer = ContentAnalyzer(OpenAIService(), GatewayClient(dio: dio));
    for (int i = 0; i < 2; i++) {
      final result = await analyzer.analyze(chunks: chunks, requestId: id);
      expect(result.questions.single.sourceChunkId, 'c2');
    }
    final singleChunkResult = await analyzer.analyze(chunks: [chunks.first]);
    expect(singleChunkResult.questions.single.sourceChunkId, 'c1');
    await expectLater(analyzer.analyze(chunks: List.filled(5, chunks.first)),
        throwsFormatException);
    expect(calls, 3);
  });
  test('健康检测和主动点评使用设备口令，保存当前规则版本', () async {
    SharedPreferences.setMockInitialValues({
      'gateway_url': 'https://unit.test/duoduo-api/',
      'gateway_token': 'token'
    });
    final dio = Dio();
    final received = <RequestOptions>[];
    dio.interceptors.add(InterceptorsWrapper(onRequest: (r, h) {
      received.add(r);
      h.resolve(Response(
          requestOptions: r,
          data: r.method == 'GET'
              ? {
                  'ok': true,
                  'model': 'gemini-helium',
                  'thinking_level': 'MEDIUM',
                  'rules_version': 'r2',
                  'daily_token_budget': 500000,
                  'daily_tokens_used': 50
                }
              : {'correct': false, 'feedback': '请补充条件'}));
    }));
    final client = GatewayClient(dio: dio);
    expect((await client.health())['model'], 'gemini-helium');
    expect(
        (await SharedPreferences.getInstance())
            .getString('active_rules_version'),
        'r2');
    final answer = {
      'mode': 'essay',
      'question': '题干',
      'reference_answer': '答案',
      'user_answer': '短答',
      'evidence_quote': '节选'
    };
    expect(await QuizGrader.judge(() => client.judge(answer)), Grade.wrong);
    expect(received.map((r) => r.method), ['GET', 'POST']);
    expect(received.map((r) => r.uri.path),
        ['/duoduo-api/api/v1/health', '/duoduo-api/api/v1/quiz/judge']);
    expect(received.last.data, answer);
    expect(() => client.judge({...answer, 'user_answer': '文' * 241}),
        throwsFormatException);
    expect(received, hasLength(2));
    for (final r in received) {
      expect(r.headers['Authorization'], 'Bearer token');
      expect(r.contentType, 'application/json');
    }
  });
}
