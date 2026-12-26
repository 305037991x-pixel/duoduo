import 'package:dlg_q/services/material_parser.dart';
import 'package:dlg_q/features/ingestion/ingestion_screen.dart';
import 'package:receive_sharing_intent/receive_sharing_intent.dart';
import 'package:image_picker/image_picker.dart';
import 'package:dlg_q/features/learning/widgets/question_widgets.dart';
import 'package:dlg_q/features/learning/quiz_screen.dart';
import 'package:dlg_q/features/ingestion/deck_preview_screen.dart';
import 'package:dlg_q/services/content_analyzer.dart';
import 'package:dlg_q/data/models/question_type.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:dlg_q/core/providers/providers.dart';
import 'package:dlg_q/data/database/database_helper.dart';
import 'package:dlg_q/data/models/deck.dart';
import 'package:dlg_q/data/models/question.dart';
import 'package:dlg_q/data/models/user_stats.dart';
import 'package:dlg_q/main.dart';

class _EmptyDatabase extends Fake implements DatabaseHelper {
  final answers = <String>[];
  @override
  Future<void> record(Question question, String verdict, String method,
      String mode, String logId,
      {bool override = false}) async {
    answers.add('$mode/$verdict/$override');
  }

  @override
  Future<List<Deck>> getAllDecks() async => [];
  @override
  Future<List<Question>> getAllQuestions() async => [];
  @override
  Future<UserStats> getUserStats() async =>
      UserStats(lastStudyDate: DateTime.now());
}

class _FakeParser extends Fake implements MaterialParser {
  @override
  Future<StudyMaterial> image(XFile file) async => StudyMaterial(
      {'id': file.name, 'title': file.name, 'source_type': 'image'}, []);
  @override
  Future<List<Map<String, dynamic>>> list() async => [];
}

void main() {
  testWidgets('多图分享保留所有不同图片，重复图片自动去重，移除一张不影响另一张', (tester) async {
    await tester.pumpWidget(ProviderScope(
        overrides: [parserProvider.overrideWithValue(_FakeParser())],
        child: MaterialApp(
            home: IngestionScreen(shared: [
          for (final path in ['1.jpg', '2.jpg', '1.jpg'])
            SharedMediaFile(path: path, type: SharedMediaType.image)
        ]))));
    await tester.pumpAndSettle();
    expect(find.text('1.jpg'), findsOneWidget);
    expect(find.text('2.jpg'), findsOneWidget);
    expect(find.textContaining('2 图'), findsOneWidget);
    await tester.tap(find.byTooltip('移除').first);
    await tester.pumpAndSettle();
    expect(find.text('1.jpg'), findsNothing);
    expect(find.text('2.jpg'), findsOneWidget);
    expect(find.textContaining('1 图'), findsOneWidget);
  });
  testWidgets('App launches smoke test', (WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({});
    final original = ErrorWidget.builder;
    try {
      await tester.pumpWidget(ProviderScope(
        overrides: [databaseProvider.overrideWithValue(_EmptyDatabase())],
        child: const DIYDuolingoApp(),
      ));
      await tester.pumpAndSettle(const Duration(seconds: 2));
      expect(find.text('复习'), findsWidgets);
      expect(find.text('材料库'), findsOneWidget);
      expect(find.text('错题本'), findsOneWidget);
    } finally {
      ErrorWidget.builder = original;
    }
  });
  final q = Question(
      id: 'q',
      deckId: 'd',
      type: QuestionType.matching,
      content: '配对',
      answer: '甲-一|乙-二',
      matchLeft: ['甲', '乙'],
      matchRight: ['二', '一']);
  testWidgets('配对预览以答案为准', (tester) async {
    await tester.pumpWidget(ProviderScope(
        child: MaterialApp(
            home: DeckPreviewScreen(
                result: AnalysisResult(title: '标题', questions: [q])))));
    expect(find.text('甲 → 一'), findsOneWidget);
    expect(find.text('乙 → 二'), findsOneWidget);
  });
  testWidgets('取消配对清空提交值', (tester) async {
    String value = '';
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: QuestionWidget(
                question: q, onAnswerSelected: (v) => value = v))));
    for (final v in ['乙', '二', '甲', '一']) {
      await tester.tap(find.text(v));
      await tester.pumpAndSettle();
    }
    expect(value, '乙-二|甲-一');
    await tester.tap(find.text('一'));
    await tester.pumpAndSettle();
    expect(value, isEmpty);
  });
  testWidgets('连续排序题复用组件时重置', (tester) async {
    Widget order(String id) => MaterialApp(
        home: Scaffold(
            body: OrderingWidget(
                question: Question(
                    id: id,
                    deckId: 'd',
                    type: QuestionType.ordering,
                    content: '排序',
                    options: ['$id甲', '$id乙', '$id丙'],
                    answer: '乙|甲|丙'),
                onOrderChanged: (_) {})));
    await tester.pumpWidget(order('A'));
    await tester.tap(find.byIcon(Icons.arrow_downward).first);
    await tester.pump();
    await tester.pumpWidget(order('B'));
    expect(find.text('A甲'), findsNothing);
    expect(tester.getTopLeft(find.text('B甲')).dy,
        lessThan(tester.getTopLeft(find.text('B乙')).dy));
  });
  testWidgets('长问答无密钥显示三态自评，不误判不扣心', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(ProviderScope(
        child: MaterialApp(
            home: QuizScreen(questions: [
      Question(
          id: 'q',
          deckId: 'd',
          type: QuestionType.essay,
          content: '什么是光合作用？',
          answer: '参考',
          evidenceQuote: '叶绿体')
    ]))));
    await tester.enterText(find.byType(TextField), '这是一段超过十个字的作答，不应自动判对。');
    await tester.pump();
    await tester.tap(find.text('提交答案'));
    await tester.pumpAndSettle();
    for (final label in ['已掌握', '不完整', '没记住', '叶绿体']) {
      expect(find.text(label), findsOneWidget);
    }
    await tester.ensureVisible(find.text('请网关 AI 点评'));
    await tester.tap(find.text('请网关 AI 点评'));
    await tester.pumpAndSettle();
    expect(find.textContaining('暂时无法点评'), findsOneWidget);
    expect(find.text('答对了'), findsNothing);
    expect(find.text('再练一次'), findsNothing);
  });

  testWidgets('改判和撤销只更改当前记录，错题本轮末尾仅重练一次', (tester) async {
    final db = _EmptyDatabase();
    final question = Question(
        id: 'q',
        deckId: 'd',
        type: QuestionType.trueFalse,
        content: '题干',
        options: ['正确', '错误'],
        answer: '正确');
    await tester.pumpWidget(ProviderScope(
        overrides: [databaseProvider.overrideWithValue(db)],
        child: MaterialApp(home: QuizScreen(questions: [question]))));
    Future<void> tap(String label) async {
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
    }

    await tap('错误');
    await tap('提交答案');
    expect(find.text('1 / 2'), findsOneWidget);
    await tap('标错 / 改判');
    await tap('改判为正确');
    expect(find.text('1 / 1'), findsOneWidget);
    await tap('标错 / 改判');
    await tap('撤销改判');
    await tap('下一题');
    expect(find.textContaining('本轮重练'), findsOneWidget);
    await tap('错误');
    await tap('提交答案');
    expect(find.text('完成'), findsOneWidget);
    expect(db.answers, [
      'review/wrong/false',
      'review/correct/true',
      'review/wrong/true',
      'retry/wrong/false'
    ]);
  });
}
