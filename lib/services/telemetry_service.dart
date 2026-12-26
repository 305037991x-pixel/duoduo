import 'dart:convert';
import 'package:sqflite/sqflite.dart';
import '../data/models/question.dart';
import 'gateway_client.dart';

class TelemetryService {
  final GatewayClient client;
  TelemetryService(this.client);

  static Future<void> enqueue(DatabaseExecutor db, String type,
      {Question? question,
      String? runId,
      String? rules,
      String? hash,
      String? source,
      int? count,
      String? verdict,
      String? reason,
      List<String>? deleted}) async {
    final id = newId(), now = DateTime.now().toUtc();
    if (question?.materialId != null) {
      final rows = await db.query('materials',
          columns: ['source_type', 'content_hash'],
          where: 'id=?',
          whereArgs: [question!.materialId]);
      if (rows.isNotEmpty) {
        source = rows.first['source_type'] as String;
        hash = rows.first['content_hash'] as String;
      }
    }
    final event = deleted != null
        ? {'question_ids': deleted}
        : {
            'event_id': id,
            'at': now.toIso8601String(),
            'event_type': type,
            if (runId != null) 'run_id': runId,
            if (rules != null) 'rules_version': rules,
            if (hash != null) 'material_hash': hash.substring(0, 16),
            if (source != null) 'source_type': source,
            if (question != null) ...{
              'question_id': question.id,
              'question_type': question.type.value
            },
            'payload': {
              if (count != null) 'adopted_count': count,
              if (verdict != null) 'correct': verdict == 'correct',
              if (reason != null)
                'reason': feedbackReasons.contains(reason) ? reason : '其他',
              if (question != null) ...{
                'has_evidence': question.evidenceQuote?.isNotEmpty == true,
              }
            }
          };
    await db.insert('telemetry_outbox', {
      'event_id': id,
      'event_type': type,
      'payload_json': jsonEncode(event),
      'created_at': now.millisecondsSinceEpoch
    });
  }

  static const feedbackReasons = ['答案有误', '题意不清', '依据不符', '其他'];
  Future<void> flush(Future<Database> Function() open) async {
    try {
      final db = await open();
      while (true) {
        final rows =
            await db.query('telemetry_outbox', orderBy: 'rowid', limit: 20);
        if (rows.isEmpty) return;
        final deleting = rows.first['event_type'] == 'delete';
        final batch = rows
            .takeWhile((r) => (r['event_type'] == 'delete') == deleting)
            .take(deleting ? 1 : 20)
            .toList();
        final payloads = batch
            .map((r) => jsonDecode(r['payload_json'] as String) as Json)
            .toList();
        final response = deleting
            ? await client.delete(payloads.single)
            : await client.events(payloads);
        if (response['ok'] != true) return;
        final ids = deleting
            ? {batch.single['event_id']}
            : {
                ...?response['accepted_ids'] as List?,
                ...?response['duplicate_ids'] as List?
              };
        await db.transaction((tx) async {
          for (final row in batch) {
            if (ids.contains(row['event_id'])) {
              await tx.delete('telemetry_outbox',
                  where: 'event_id=?', whereArgs: [row['event_id']]);
            }
          }
        });
        if (batch.any((r) => !ids.contains(r['event_id']))) return;
      }
    } catch (_) {
      /* Keep unacknowledged rows for the next foreground session. */
    }
  }
}
