import 'dart:ui' as ui;
import 'dart:convert';
import 'dart:typed_data';
import 'package:archive/archive.dart';
import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:dlg_q/data/database/database_helper.dart';
import 'package:dlg_q/core/providers/providers.dart';
import 'package:dlg_q/data/models/question.dart';
import 'package:dlg_q/data/models/question_type.dart';
import 'package:dlg_q/services/feedback_service.dart';
import 'package:dlg_q/services/content_analyzer.dart';
import 'package:dlg_q/services/gateway_client.dart';
import 'package:dlg_q/services/material_parser.dart';
import 'package:dlg_q/services/pdf_reader.dart';
import 'package:dlg_q/services/telemetry_service.dart';

void main() {
  sqfliteFfiInit();
  late Database sql;
  late DatabaseHelper db;
  late MaterialParser parser;
  final q = Question(
      id: 'q',
      deckId: 'd',
      type: QuestionType.matching,
      content: '本地私密题干',
      answer: '甲-一|乙-二',
      matchLeft: ['甲', '乙'],
      matchRight: ['二', '一'],
      sourceChunkId: 'c',
      evidenceQuote: '整书原文');
  setUp(() async {
    SharedPreferences.setMockInitialValues({'gateway_token': 'secret'});
    sql = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    db = DatabaseHelper.using(sql);
    parser = MaterialParser(db);
    await db.ensureSchema(sql);
  });
  tearDown(() async => sql.close());
  test('模拟旧版缺列，重复迁移保留题目、题包、字幕与反馈', () async {
    await sql.execute('DROP TABLE questions');
    await sql.execute(
        'CREATE TABLE questions(id TEXT PRIMARY KEY, deck_id TEXT, content TEXT,answer TEXT,type TEXT)');
    await sql.insert('questions', {
      'id': 'q',
      'deck_id': 'd',
      'content': '题',
      'answer': '解',
      'type': 'essay'
    });
    await sql.insert(
        'decks', {'id': 'd', 'title': '原题包', 'created_at': 1, 'updated_at': 1});
    await sql.insert('subtitles', {
      'id': 's',
      'bvid': 'BV',
      'cid': 1,
      'title': '视频',
      'content': '字幕',
      'created_at': 1,
      'updated_at': 1
    });
    await FeedbackService(db).submit(question: q, reason: '其他');
    await db.ensureSchema(sql);
    await db.ensureSchema(sql);
    expect((await db.getAllQuestions()).single.dueAt, 0);
    expect((await db.getAllDecks()).single.title, '原题包');
    expect((await sql.query('subtitles')).single['content'], '字幕');
    expect((await sql.query('question_feedback')).single['question_id'], 'q');
  });
  test('事务失败回滚，首包刷新、错题改判、删除、恢复及清除', () async {
    final c =
        ProviderContainer(overrides: [databaseProvider.overrideWithValue(db)]);
    addTearDown(c.dispose);
    final ops = c.read(deckOperationsProvider);
    final result = AnalysisResult(title: '第一包', questions: [q]);
    expect(await c.read(dueQuestionsProvider.future), isEmpty);
    await sql.execute(
        "CREATE TRIGGER fail BEFORE INSERT ON telemetry_outbox BEGIN SELECT RAISE(ABORT,'test'); END");
    await expectLater(ops.saveAnalysisResult(result), throwsA(anything));
    expect(await db.getAllDecks(), isEmpty);
    expect(await db.getAllQuestions(), isEmpty);
    await sql.execute('DROP TRIGGER fail');
    final id = await ops.saveAnalysisResult(result);
    final saved = (await c.read(dueQuestionsProvider.future)).single;
    expect(saved.deckId, id);
    expect(saved.matchLeft, q.matchLeft);
    expect(saved.matchRight, q.matchRight);
    expect((await sql.query('telemetry_outbox')).single['event_type'],
        'deck_adopted');
    await db.record(saved, 'wrong', 'local', 'review', 'log');
    ops.refresh();
    expect(await c.read(wrongQuestionsProvider.future), hasLength(1));
    await db.record(saved, 'correct', 'manual', 'review', 'log',
        override: true);
    ops.refresh();
    expect(await c.read(wrongQuestionsProvider.future), isEmpty);
    expect((await sql.query('answer_logs')).single['overridden'], 1);
    final backup = await db.backup();
    await db.deleteDeck(id);
    expect((await sql.query('telemetry_outbox')).last['event_type'], 'delete');
    await db.restore(backup);
    expect(await db.getAllDecks(), hasLength(1));
    await db.clear();
    for (final t in [...DatabaseHelper.tables, 'telemetry_outbox']) {
      expect(await sql.query(t), t == 'user_stats' ? hasLength(1) : isEmpty);
    }
  });
  test('反馈只存本机快照，按 ID 标记，脱敏事件仅在确认或重复时出队', () async {
    final service = FeedbackService(db);
    for (int i = 0; i < 22; i++) {
      await service.submit(question: q, reason: '私人备注', comment: 'secret');
    }
    final records = await service.pending(limit: 5, offset: 3);
    final snap = jsonDecode(records.first['question_snapshot']);
    expect(snap['match_left'], q.matchLeft);
    expect(snap['match_right'], q.matchRight);
    expect(snap['evidence_quote'], q.evidenceQuote);
    expect(snap['source_chunk_id'], 'c');
    expect(
        (await SharedPreferences.getInstance()).getKeys(), {'gateway_token'});
    await service.markProcessed([records.first['id']]);
    expect(await service.pending(limit: 99), hasLength(21));
    final dio = Dio();
    final sizes = <int>[];
    dio.interceptors.add(InterceptorsWrapper(onRequest: (r, h) {
      final events = r.data['events'] as List;
      sizes.add(events.length);
      expect(jsonEncode(events), isNot(matches('私人备注|secret|本地私密题干|整书原文')));
      h.resolve(Response(requestOptions: r, data: {
        'ok': true,
        'accepted_ids': [events.first['event_id']],
        'duplicate_ids': [for (final e in events.skip(1)) e['event_id']]
      }));
    }));
    await TelemetryService(GatewayClient(dio: dio)).flush(() => db.database);
    expect(sizes, [20, 2]);
    expect(await sql.query('telemetry_outbox'), isEmpty);
  });
  test('DOCX 章节和表格、长段分块、SHA 缓存及短网页', () async {
    final xml = utf8.encode(
        '<w:document xmlns:w="word"><w:body><w:p><w:pPr><w:pStyle w:val="Heading1"/></w:pPr><w:r><w:t>一章</w:t></w:r></w:p><w:p><w:r><w:t>${'内容' * 800}</w:t></w:r></w:p><w:tbl><w:tr><w:tc><w:p><w:t>表头</w:t></w:p></w:tc></w:tr></w:tbl></w:body></w:document>');
    final bytes = Uint8List.fromList(ZipEncoder().encode(Archive()
      ..addFile(ArchiveFile('word/document.xml', xml.length, xml)))!);
    final doc = await parser.parse('原文', 'docx', bytes);
    expect(doc.chunks, hasLength(2));
    expect(doc.chunks.last.content, contains('|表头|'));
    expect(doc.chunks.first.chapter, '一章');
    expect(doc.id, hasLength(64));
    expect((await parser.parse('重复', 'docx', bytes)).title, '原文');
    expect(await parser.list(), hasLength(1));
    expect((await parser.parse('网页', 'link', utf8.encode('<p>过短</p>'))).chunks,
        isEmpty);
  });
  test('PDF 目录、压缩文本、扫描检测与单页隔离', () async {
    final zipped = latin1.decode(const ZLibEncoder().encode(utf8
        .encode('BT (This page is private and must never be uploaded) Tj ET')));
    final bytes = latin1.encode('''%PDF-1.5
1 0 obj <</Type/Catalog /Pages 2 0 R>> endobj
2 0 obj <</Type/Pages /Kids[3 0 R 4 0 R] /Count 2>> endobj
3 0 obj <</Type/Page /Parent 2 0 R /Contents 5 0 R>> endobj
4 0 obj <</Type/Page /Parent 2 0 R /Contents 6 0 R>> endobj
5 0 obj <</Filter/FlateDecode>>stream
$zipped
endstream endobj
6 0 obj <<>>stream
BT (Scan) Tj ET
endstream endobj
7 0 obj <</Title (Reading) /Dest [3 0 R /Fit]>> endobj
%%EOF''');
    final pdf = await parser.parse('文档', 'pdf', bytes);
    expect(pdf.chunks.first.chapter, 'Reading');
    expect(pdf.chunks.first.low, isFalse);
    expect(pdf.chunks.last.low, isTrue);
    final page = base64Decode(pdf.meta['pages']['2']);
    expect(latin1.decode(page), isNot(contains(zipped)));
    expect(PdfReader(page).pages, hasLength(1));
    final dio = Dio();
    dio.interceptors.add(InterceptorsWrapper(onRequest: (r, h) {
      expect(r.path, endsWith('/api/v1/pdf/parse-pages'));
      expect(r.data['pages'].single['page'], 2);
      expect(r.data['pages'].single['base64'], base64Encode(page));
      h.resolve(Response(requestOptions: r, data: {
        'pages': [
          {'page': 2, 'text': '识别结果' * 360, 'confidence': 'high'}
        ]
      }));
    }));
    final recognized =
        await parser.recognize(pdf, {2}, GatewayClient(dio: dio));
    expect(recognized.chunks, hasLength(3));
    expect(recognized.chunks.last.low, isFalse);
    expect(recognized.chunks.last.content.length, 720);
    expect((await parser.load(pdf.id))!.meta['pages'], isEmpty);

    expect(() => GatewayClient().parsePages(pdf.id, List.filled(11, {})),
        throwsFormatException);
  });

  test('分享与手选图片统一压缩为可解码 JPEG，长边不超过 1600', () async {
    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder).drawColor(const ui.Color(0xffff0000), ui.BlendMode.src);
    final source = await recorder.endRecording().toImage(1800, 90);
    final png = (await source.toByteData(format: ui.ImageByteFormat.png))!
        .buffer
        .asUint8List();
    final m = await parser.parse('错误后缀.webp', 'image', png);
    expect(m.meta['mime'], 'image/jpeg');
    final bytes = base64Decode(m.meta['base64']);
    expect(bytes.take(2), [255, 216]);
    final codec = await ui.instantiateImageCodec(bytes);
    final decoded = (await codec.getNextFrame()).image;
    expect(decoded.width, 1600);
    expect(decoded.height, 80);
    expect((await decoded.toByteData())!.getUint8(0), greaterThan(240));
    decoded.dispose();
    codec.dispose();
    source.dispose();
  });

  test('部分确认仅出队成功 ID，离线保留其余，删除走独立接口', () async {
    await TelemetryService.enqueue(sql, 'answer_submitted',
        question: q, verdict: 'wrong');
    await TelemetryService.enqueue(sql, 'answer_submitted',
        question: q, verdict: 'correct');
    final pending = await sql.query('telemetry_outbox', orderBy: 'rowid');
    final dio = Dio();
    dio.interceptors.add(InterceptorsWrapper(onRequest: (r, h) {
      h.resolve(Response(requestOptions: r, data: {
        'ok': true,
        'accepted_ids': [pending.first['event_id']]
      }));
    }));
    await TelemetryService(GatewayClient(dio: dio)).flush(() => db.database);
    expect((await sql.query('telemetry_outbox')).single['event_id'],
        pending.last['event_id']);
    SharedPreferences.setMockInitialValues({});
    await TelemetryService(GatewayClient()).flush(() => db.database);
    expect(await sql.query('telemetry_outbox'), hasLength(1));
    SharedPreferences.setMockInitialValues({'gateway_token': 'secret'});
    await TelemetryService.enqueue(sql, 'delete', deleted: ['q']);
    dio.interceptors.clear();
    final paths = <String>[];
    dio.interceptors.add(InterceptorsWrapper(onRequest: (r, h) {
      paths.add(r.uri.pathSegments.last);
      if (paths.last == 'delete') {
        expect(r.data['question_ids'], ['q']);
      }
      h.resolve(Response(requestOptions: r, data: {
        'ok': true,
        'duplicate_ids': [pending.last['event_id']],
        'deleted_count': 1
      }));
    }));
    await TelemetryService(GatewayClient(dio: dio)).flush(() => db.database);
    expect(paths, ['events', 'delete']);
    expect(await sql.query('telemetry_outbox'), isEmpty);
  });
  test('中文 PDF 使用字体 ToUnicode 字符与范围映射', () {
    final pdf = PdfReader(latin1.encode('''%PDF-1.5
1 0 obj <</Type/Page /Resources << /Font << /F1 2 0 R >> >> /Contents 3 0 R>> endobj
2 0 obj <</ToUnicode 4 0 R>> endobj
3 0 obj <<>>stream
BT /F1 12 Tf <000100020003> Tj ET
endstream endobj
4 0 obj <<>>stream
1 beginbfchar
<0001> <4E2D>
endbfchar
1 beginbfrange
<0002> <0003> <4E00>
endbfrange
endstream endobj
%%EOF'''));
    expect(pdf.lines(1).single, '中一丁');
  });
  test('字幕保留时间、清理口癖、按话题切分，网页按标题提取', () async {
    final meta = {
      'bvid': 'BV123',
      'cid': 33,
      'page': 1,
      'lang': 'zh',
      'cues': [
        {'from': 495, 'to': 510, 'content': '嗯，第一句'},
        {'from': 512, 'to': 520, 'content': '接下来是第二句'}
      ]
    };
    final m = await parser
        .parse('字幕', 'bilibili', utf8.encode(jsonEncode(meta)), metadata: meta);
    expect(m.chunks.first.row['time_range'], '08:15–08:30');
    expect(m.chunks.first.content, '第一句');
    expect(m.chunks.length, 2);
    expect((await parser.load(m.id))!.meta, meta);
    final web = await parser.parse(
        '网页',
        'link',
        utf8.encode(
            '<title>标题</title><script><p>广告</p></script><h2>章节</h2><p>${'正文' * 60}</p><li>项目</li>'));
    expect(web.title, '标题');
    expect(web.chunks.single.chapter, '章节');
    expect(web.chunks.single.content, endsWith('项目'));
    expect(web.chunks.single.content, isNot(contains('广告')));
  });
}
