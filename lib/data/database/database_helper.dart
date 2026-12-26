import '../../services/telemetry_service.dart';
import '../../services/gateway_client.dart';
import '../../services/review_scheduler.dart';
import 'package:path/path.dart';
import 'package:sqflite/sqflite.dart';
import '../models/deck.dart';
import '../models/question.dart';

import '../models/user_stats.dart';

/// SQLite 数据库帮助类
class DatabaseHelper {
  static final DatabaseHelper _instance = DatabaseHelper._internal();
  factory DatabaseHelper() => _instance;
  DatabaseHelper._internal();

  DatabaseHelper.using(Database db) : _database = Future.value(db);
  Future<Database>? _database;
  Future<Database> get database => _database ??= _initDatabase();

  Future<Database> _initDatabase() async {
    final dbPath = await getDatabasesPath();
    final path = join(dbPath, 'dlg_q.db');
    return await openDatabase(
      path,
      version: 4,
      onCreate: (db, version) => ensureSchema(db),
      onUpgrade: _onUpgrade,
      onOpen: ensureSchema,
    );
  }

  Future<void> _onCreate(Database db, int version) async {
    // 题包表
    await db.execute('''
      CREATE TABLE IF NOT EXISTS decks (
        id TEXT PRIMARY KEY,
        title TEXT NOT NULL,
        source_text TEXT,
        source_image TEXT,
        question_count INTEGER DEFAULT 0,
        mastery_level INTEGER DEFAULT 0,
        created_at INTEGER NOT NULL,
        updated_at INTEGER NOT NULL
      )
    ''');

    // 题目表
    await db.execute('''
      CREATE TABLE IF NOT EXISTS questions (
        id TEXT PRIMARY KEY,
        deck_id TEXT NOT NULL,
        type TEXT NOT NULL,
        content TEXT NOT NULL,
        options TEXT,
        answer TEXT NOT NULL,
        explanation TEXT,
        match_left TEXT,
        match_right TEXT,
        FOREIGN KEY (deck_id) REFERENCES decks(id) ON DELETE CASCADE
      )
    ''');

    // 学习记录表
    await db.execute('''
      CREATE TABLE IF NOT EXISTS study_records (
        id TEXT PRIMARY KEY,
        deck_id TEXT NOT NULL,
        correct_count INTEGER DEFAULT 0,
        total_count INTEGER DEFAULT 0,
        last_studied_at INTEGER NOT NULL,
        FOREIGN KEY (deck_id) REFERENCES decks(id) ON DELETE CASCADE
      )
    ''');

    // 用户统计表(单行)
    await db.execute('''
      CREATE TABLE IF NOT EXISTS user_stats (
        id INTEGER PRIMARY KEY DEFAULT 1,
        xp INTEGER DEFAULT 0,
        streak INTEGER DEFAULT 0,
        hearts INTEGER DEFAULT 5,
        max_hearts INTEGER DEFAULT 5,
        last_study_date INTEGER NOT NULL,
        daily_goal INTEGER DEFAULT 50,
        today_xp INTEGER DEFAULT 0
      )
    ''');

    // 初始化用户统计
    await db.insert(
        'user_stats',
        {
          'id': 1,
          'xp': 0,
          'streak': 0,
          'hearts': 5,
          'max_hearts': 5,
          'last_study_date': DateTime.now().millisecondsSinceEpoch,
          'daily_goal': 50,
          'today_xp': 0,
        },
        conflictAlgorithm: ConflictAlgorithm.ignore);

    // v2 新增表（全新安装也要建，否则查询直接报错）
    await _createV2Tables(db);
  }

  /// v2/v3 新增表：B站字幕表 + 题目反馈表
  /// 用 IF NOT EXISTS，升级与修复（如 v2 库缺表）都可安全重复执行
  Future<void> _createV2Tables(Database db) async {
    // B站字幕表（只存纯文本，不存时间轴）
    await db.execute('''
      CREATE TABLE IF NOT EXISTS subtitles (
        id TEXT PRIMARY KEY,
        bvid TEXT NOT NULL,
        cid INTEGER NOT NULL,
        title TEXT NOT NULL,
        up_name TEXT,
        page INTEGER DEFAULT 1,
        lang TEXT,
        lang_doc TEXT,
        line_count INTEGER DEFAULT 0,
        content TEXT NOT NULL,
        created_at INTEGER NOT NULL,
        updated_at INTEGER NOT NULL
      )
    ''');

    // 题目反馈表
    await db.execute('''
      CREATE TABLE IF NOT EXISTS question_feedback (
        id TEXT PRIMARY KEY,
        question_id TEXT NOT NULL,
        deck_id TEXT,
        reason TEXT NOT NULL,
        comment TEXT,
        question_snapshot TEXT,
        status TEXT DEFAULT 'pending',
        created_at INTEGER NOT NULL
      )
    ''');
  }

  Future<void> _onUpgrade(Database db, int oldVersion, int newVersion) =>
      ensureSchema(db);
  Future<void> ensureSchema(Database db) async {
    await _onCreate(db, 4);
    final names = (await db.rawQuery('PRAGMA table_info(questions)'))
        .map((r) => r['name'])
        .toSet();
    for (final field in [
      'source_chunk_id TEXT',
      'evidence_quote TEXT',
      'material_id TEXT',
      'chapter_title TEXT',
      'due_at INTEGER DEFAULT 0',
      'interval_days REAL DEFAULT 0',
      'ease_factor REAL DEFAULT 2.5',
      'repetitions INTEGER DEFAULT 0',
      'wrong_count INTEGER DEFAULT 0',
      'last_result TEXT',
      'is_suspended INTEGER DEFAULT 0'
    ]) {
      if (!names.contains(field.split(' ').first)) {
        await db.execute('ALTER TABLE questions ADD COLUMN $field');
      }
    }
    await db.execute(
        'CREATE TABLE IF NOT EXISTS materials(id TEXT PRIMARY KEY, content_hash TEXT UNIQUE,title TEXT,source_type TEXT,parser_version TEXT,raw_meta_json TEXT,created_at INTEGER,updated_at INTEGER)');
    await db.execute(
        'CREATE TABLE IF NOT EXISTS material_chunks(id TEXT PRIMARY KEY,material_id TEXT,chapter_title TEXT,chunk_index INTEGER,page_start INTEGER,page_end INTEGER,time_range TEXT,content TEXT,confidence TEXT,needs_cloud_ocr INTEGER DEFAULT 0,question_generated INTEGER DEFAULT 0)');
    await db.execute(
        'CREATE TABLE IF NOT EXISTS answer_logs(id TEXT PRIMARY KEY,question_id TEXT,deck_id TEXT,mode TEXT,judge_method TEXT,verdict TEXT,overridden INTEGER DEFAULT 0,created_at INTEGER)');
    await db.execute(
        'CREATE INDEX IF NOT EXISTS log_time ON answer_logs(question_id,created_at)');
    await db.execute(
        "CREATE TABLE IF NOT EXISTS telemetry_outbox(event_id TEXT PRIMARY KEY,event_type TEXT,payload_json TEXT,status TEXT DEFAULT 'pending',retry_count INTEGER DEFAULT 0,created_at INTEGER)");
  }

  static const tables = [
    'materials',
    'material_chunks',
    'decks',
    'questions',
    'study_records',
    'subtitles',
    'question_feedback',
    'answer_logs',
    'user_stats'
  ];
  // Android CursorWindow cannot always hold a whole scanned document in one row.
  static Future<List<Json>> readMaterials(DatabaseExecutor sql,
      {String? id}) async {
    final rows = await sql.query('materials',
        columns: [
          'id',
          'title',
          'source_type',
          'content_hash',
          'created_at',
          'updated_at',
          'parser_version',
          'length(raw_meta_json) AS size'
        ],
        where: id == null ? null : 'id=? AND parser_version=?',
        whereArgs: id == null ? null : [id, 'v1']);
    final results = <Json>[];
    for (final data in rows) {
      final row = Map<String, dynamic>.from(data);
      final size = row.remove('size') as int? ?? 0;
      final meta = StringBuffer();
      for (int start = 1; start <= size; start += 262144) {
        final slice = await sql.rawQuery(
            'SELECT substr(raw_meta_json,?,262144) AS part FROM materials WHERE id=?',
            [start, row['id']]);
        meta.write(slice.single['part']);
      }
      results.add({...row, 'raw_meta_json': meta.toString()});
    }
    return results;
  }

  Future<Json> backup() async => (await database).transaction((tx) async => {
        for (final table in tables)
          table: table == 'materials'
              ? await readMaterials(tx)
              : await tx.query(table)
      });
  Future<void> restore(Json data) async {
    if (!tables.every((t) => data[t] is List)) {
      throw const FormatException('备份不完整');
    }
    await (await database).transaction((tx) async {
      for (final table in tables.reversed) {
        await tx.delete(table);
      }
      for (final table in tables) {
        for (final row in data[table]) {
          await tx.insert(table, Map<String, Object?>.from(row));
        }
      }
    });
  }

  Future<void> clear() async {
    await (await database).transaction((tx) async {
      for (final table in [...tables.reversed, 'telemetry_outbox']) {
        await tx.delete(table);
      }
      await tx.insert('user_stats',
          {'id': 1, 'last_study_date': DateTime.now().millisecondsSinceEpoch});
    });
  }

  Future<void> record(Question question, String verdict, String method,
      String mode, String logId,
      {bool override = false}) async {
    await (await database).transaction((tx) async {
      final row =
          (await tx.query('questions', where: 'id=?', whereArgs: [question.id]))
              .single;
      final q = override ? question : Question.fromMap(row);
      final last = await tx.query('answer_logs',
          where: 'question_id=? AND id<>?',
          whereArgs: [q.id, logId],
          orderBy: 'created_at DESC',
          limit: 1);
      final now = DateTime.now();
      final change = ReviewScheduler.next(q, verdict, now,
          previous: last.isEmpty
              ? null
              : DateTime.fromMillisecondsSinceEpoch(
                  last.first['created_at'] as int),
          retry: mode == 'retry');
      if (override) {
        change.putIfAbsent('last_result', () => q.lastResult);
        change.putIfAbsent('due_at', () => q.dueAt);
        change.putIfAbsent('repetitions', () => q.repetitions);
        change.putIfAbsent(
            'interval_days',
            () => q.repetitions == 0
                ? 0
                : ReviewScheduler.intervals[(q.repetitions - 1).clamp(0, 4)]);
        change.putIfAbsent('wrong_count', () => q.wrongCount);
      }
      if (change.isNotEmpty) {
        await tx.update('questions', change, where: 'id=?', whereArgs: [q.id]);
      }
      final log = {'verdict': verdict, 'judge_method': method};
      if (override) {
        await tx.update('answer_logs', {...log, 'overridden': 1},
            where: 'id=?', whereArgs: [logId]);
      } else {
        await tx.insert('answer_logs', {
          ...log,
          'id': logId,
          'question_id': q.id,
          'deck_id': q.deckId,
          'mode': mode,
          'created_at': now.millisecondsSinceEpoch
        });
      }
      await TelemetryService.enqueue(
          tx, override ? 'answer_overridden' : 'answer_submitted',
          question: q, verdict: verdict);
    });
  }

  Future<void> suspend(String id, bool value) async {
    await (await database).update('questions', {'is_suspended': value ? 1 : 0},
        where: 'id=?', whereArgs: [id]);
  }

  Future<void> remove({String? deckId, String? questionId}) async {
    if ((deckId == null) == (questionId == null)) throw ArgumentError();
    await (await database).transaction((tx) async {
      final where = deckId == null ? 'id=?' : 'deck_id=?';
      final args = [deckId ?? questionId];
      final items = await tx.query('questions', where: where, whereArgs: args);
      for (final row in items) {
        final q = Question.fromMap(row);
        await tx
            .delete('answer_logs', where: 'question_id=?', whereArgs: [q.id]);
        await tx.delete('question_feedback',
            where: 'question_id=?', whereArgs: [q.id]);
        await TelemetryService.enqueue(tx, 'question_deleted', question: q);
      }
      await tx.delete('questions', where: where, whereArgs: args);
      for (final item in items) {
        await tx.rawUpdate(
            'UPDATE material_chunks SET question_generated=0 WHERE id=? AND NOT EXISTS (SELECT 1 FROM questions WHERE source_chunk_id=material_chunks.id)',
            [item['source_chunk_id']]);
      }
      if (items.isNotEmpty) {
        await TelemetryService.enqueue(tx, 'delete',
            deleted: [for (final r in items) r['id'] as String]);
      }
      if (deckId != null) {
        await tx.delete('study_records', where: 'deck_id=?', whereArgs: args);
        await tx.delete('decks', where: 'id=?', whereArgs: args);
      } else if (items.isNotEmpty) {
        await tx.rawUpdate(
            'UPDATE decks SET question_count=(SELECT COUNT(*) FROM questions WHERE deck_id=decks.id) WHERE id=?',
            [items.single['deck_id']]);
      }
    });
  }

  Future<void> deleteDeck(String id) => remove(deckId: id);
  Future<void> deleteQuestion(String id) => remove(questionId: id);

  Future<List<Deck>> getAllDecks() async {
    final db = await database;
    final maps = await db.query('decks', orderBy: 'created_at DESC');
    return maps.map(Deck.fromMap).toList();
  }

  Future<List<Question>> getAllQuestions() async {
    final db = await database;
    final maps = await db.query('questions');
    return maps.map(Question.fromMap).toList();
  }

  Future<UserStats> getUserStats() async {
    final db = await database;
    final maps = await db.query('user_stats', where: 'id = 1');
    if (maps.isEmpty) {
      return UserStats(lastStudyDate: DateTime.now());
    }
    return UserStats.fromMap(maps.first);
  }
}
