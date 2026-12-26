import 'dart:convert';
import '../data/database/database_helper.dart';
import '../data/models/question.dart';
import 'gateway_client.dart';
import 'telemetry_service.dart';

class FeedbackService {
  final DatabaseHelper db;
  FeedbackService(this.db);
  Future<void> submit(
      {required Question question,
      required String reason,
      String? comment}) async {
    await (await db.database).transaction((tx) async {
      await tx.insert('question_feedback', {
        'id': newId(),
        'question_id': question.id,
        'deck_id': question.deckId,
        'reason': reason,
        'comment': comment,
        'question_snapshot': jsonEncode(question.toJson()),
        'created_at': DateTime.now().millisecondsSinceEpoch
      });
      await TelemetryService.enqueue(tx, 'question_feedback',
          question: question, reason: reason);
    });
  }

  Future<List<Json>> pending({int offset = 0, int limit = 20}) async =>
      (await db.database).query('question_feedback',
          where: "status='pending'",
          orderBy: 'created_at,rowid',
          limit: limit,
          offset: offset);
  Future<void> markProcessed(List<String> ids) async {
    await (await db.database).transaction((tx) async {
      for (final id in ids) {
        await tx.update('question_feedback', {'status': 'processed'},
            where: 'id=?', whereArgs: [id]);
      }
    });
  }
}
