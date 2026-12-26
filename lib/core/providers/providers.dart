import 'dart:async';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../data/database/database_helper.dart';
import '../../data/models/deck.dart';
import '../../data/models/question.dart';
import '../../services/bilibili_service.dart';
import '../../services/content_analyzer.dart';
import '../../services/feedback_service.dart';
import '../../services/openai_service.dart';
import '../../services/material_parser.dart';
import '../../services/gateway_client.dart';
import '../../services/telemetry_service.dart';

final databaseProvider = Provider((ref) => DatabaseHelper());
final gatewayProvider = Provider((ref) => GatewayClient());
final parserProvider =
    Provider((ref) => MaterialParser(ref.watch(databaseProvider)));
final contentAnalyzerProvider = Provider(
    (ref) => ContentAnalyzer(OpenAIService(), ref.watch(gatewayProvider)));
final bilibiliServiceProvider =
    Provider((ref) => BilibiliService(ref.watch(databaseProvider)));
final feedbackServiceProvider =
    Provider((ref) => FeedbackService(ref.watch(databaseProvider)));
final deckListProvider =
    FutureProvider((ref) => ref.watch(databaseProvider).getAllDecks());
final materialsProvider =
    FutureProvider((ref) => ref.watch(parserProvider).list());
final allQuestionsProvider =
    FutureProvider((ref) => ref.watch(databaseProvider).getAllQuestions());
final dueQuestionsProvider = FutureProvider((ref) async {
  final all = await ref.watch(allQuestionsProvider.future);
  final now = DateTime.now().millisecondsSinceEpoch;
  return all.where((q) => q.isSuspended == 0 && q.dueAt <= now).toList()
    ..sort((a, b) => a.dueAt.compareTo(b.dueAt));
});
final wrongQuestionsProvider = FutureProvider((ref) async => (await ref
        .watch(allQuestionsProvider.future))
    .where((q) =>
        q.isSuspended == 0 && q.lastResult != null && q.lastResult != 'correct')
    .toList());
final deckOperationsProvider = Provider(DeckOperations.new);

class DeckOperations {
  final Ref ref;
  DeckOperations(this.ref);
  DatabaseHelper get db => ref.read(databaseProvider);
  void refresh() {
    ref.invalidate(deckListProvider);
    ref.invalidate(materialsProvider);
    ref.invalidate(allQuestionsProvider);
    ref.invalidate(dueQuestionsProvider);
    ref.invalidate(wrongQuestionsProvider);
  }

  void flush() {
    final helper = db;
    unawaited(TelemetryService(ref.read(gatewayProvider))
        .flush(() => helper.database));
  }

  Future<String> saveAnalysisResult(AnalysisResult result) async {
    final now = DateTime.now(), id = newId();
    final deck = Deck(
        id: id,
        title: result.title,
        questionCount: result.questions.length,
        createdAt: now,
        updatedAt: now);
    await (await db.database).transaction((tx) async {
      await tx.insert('decks', deck.toMap());
      for (final (index, item) in result.questions.indexed) {
        final row = {...item.toMap(), 'deck_id': id, 'id': newId()};
        await tx.insert('questions', row);
        if (item.sourceChunkId != null) {
          await tx.update('material_chunks', {'question_generated': 1},
              where: 'id=?', whereArgs: [item.sourceChunkId]);
        }
        if (result.edited.contains(index)) {
          await TelemetryService.enqueue(tx, 'question_edited',
              question: Question.fromMap(row), runId: result.runId);
        }
      }
      await TelemetryService.enqueue(tx, 'deck_adopted',
          runId: result.runId,
          rules: result.rules,
          hash: result.hash,
          source: result.source,
          count: result.questions.length);
    });
    refresh();
    return id;
  }

  Future<void> remove({String? questionId, String? deckId}) async {
    await db.remove(questionId: questionId, deckId: deckId);
    refresh();
    flush();
  }
}
