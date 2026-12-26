import 'package:image_picker/image_picker.dart' show XFile;
import 'package:flutter/foundation.dart' show compute;
import 'image_encoder.dart';
import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:xml/xml.dart';
import 'package:mime/mime.dart';
import 'package:http/http.dart' as http;
import '../data/database/database_helper.dart';
import 'bilibili_service.dart';
import 'pdf_reader.dart';
import 'gateway_client.dart';

class MaterialChunk {
  final Json row;
  const MaterialChunk(this.row);
  String get id => row['id'];
  String get material => row['material_id'];
  String get chapter => row['chapter_title'];
  String get content => row['content'];
  int? get page => row['page_start'];
  bool get low => row['needs_cloud_ocr'] == 1;
  bool get generated => row['question_generated'] == 1;
  Json get wire =>
      {'id': id, 'chapter': chapter, 'page': page, 'text': content};
}

class StudyMaterial {
  final Json row;
  final List<MaterialChunk> chunks;
  StudyMaterial(this.row, this.chunks);
  String get id => row['id'];
  String get type => row['source_type'];
  String get title => row['title'];
  late final Json meta = jsonDecode(row['raw_meta_json']);
}

class MaterialParser {
  final DatabaseHelper db;
  MaterialParser(this.db);
  static String hash(List<int> data) => sha256.convert(data).toString();
  Future<List<Json>> list() async => (await db.database).query('materials',
      columns: ['id', 'title', 'source_type'], orderBy: 'updated_at DESC');
  Future<StudyMaterial?> load(String id) async {
    final sql = await db.database;
    final rows = await DatabaseHelper.readMaterials(sql, id: id);
    if (rows.isEmpty) return null;
    final chunks = await sql.query('material_chunks',
        where: 'material_id=?',
        whereArgs: [id],
        orderBy: 'page_start,chunk_index');
    return StudyMaterial(rows.single, chunks.map(MaterialChunk.new).toList());
  }

  Future<StudyMaterial> image(XFile file) async =>
      parse(file.name, 'image', await file.readAsBytes());
  Future<StudyMaterial> parse(String title, String type, Uint8List bytes,
      {Json? metadata}) async {
    final id = hash(bytes);
    final hit = await load(id);
    if (hit != null) return hit;
    final meta = metadata ?? <String, dynamic>{};
    final parts = <MaterialChunk>[];
    void add(String chapter, String body,
        {int? page,
        String? time,
        bool low = false,
        String confidence = 'high'}) {
      final text = body.trim();
      if (text.isEmpty && !low) return;
      final chars = text.runes.toList();
      final count = low ? 1 : (chars.length / 1200).ceil();
      for (int i = 0; i < count; i++) {
        final index = parts.length;
        parts.add(MaterialChunk({
          'id': '${id.substring(0, 16)}_$index',
          'material_id': id,
          'chapter_title': chapter,
          'chunk_index': index,
          'page_start': page,
          'page_end': page,
          'time_range': time,
          'content': String.fromCharCodes(chars, i * chars.length ~/ count,
              (i + 1) * chars.length ~/ count),
          'confidence': low ? 'low' : confidence,
          'needs_cloud_ocr': low ? 1 : 0
        }));
      }
    }

    switch (type) {
      case 'pdf':
        final pdf = PdfReader(bytes);
        final pages = pdf.pages.map(pdf.lines).toList();
        final edges = <String, int>{};
        for (final lines in pages.where((l) => l.length >= 3)) {
          for (final s in {lines.first, lines.last}) {
            edges[s] = (edges[s] ?? 0) + 1;
          }
        }
        String chapter = '正文';
        final scans = <String, String>{};
        for (int i = 0; i < pages.length; i++) {
          final n = pdf.pages[i];
          chapter = pdf.titles[n] ?? chapter;
          final lines = pages[i];
          if (lines.length >= 3) {
            if ((edges[lines.last] ?? 0) > 1) lines.removeLast();
            if ((edges[lines.first] ?? 0) > 1) lines.removeAt(0);
          }
          final text = lines.join('\n');
          final good =
              RegExp(r'[\u3400-\u9fffA-Za-z0-9]').allMatches(text).length;
          final bad = RegExp(r'[\x00-\x08\x0e-\x1f�]').allMatches(text).length;
          final low =
              good < 24 || good < text.length * .35 || bad > text.length * .05;
          add(chapter, text, page: i + 1, low: low);
          if (low) {
            try {
              scans['${i + 1}'] = base64Encode(pdf.singlePage(n));
            } on FormatException {/* Surface as unavailable in selection. */}
          }
        }
        meta['pages'] = scans;
      case 'docx':
        final file =
            ZipDecoder().decodeBytes(bytes).findFile('word/document.xml');
        if (file == null) throw const FormatException('文档缺少正文');
        final doc = XmlDocument.parse(utf8.decode(file.content));
        String textOf(XmlElement e) => e.descendants
            .whereType<XmlElement>()
            .where((n) => n.name.local == 't')
            .map((n) => n.innerText)
            .join()
            .trim();
        String chapter = '正文';
        final body = StringBuffer();
        for (final e in doc.descendants
            .whereType<XmlElement>()
            .firstWhere((n) => n.name.local == 'body')
            .childElements) {
          if (e.name.local == 'p') {
            final heading = e.descendants.whereType<XmlElement>().any((n) =>
                n.name.local == 'pStyle' &&
                n.attributes.any((a) =>
                    RegExp(r'^(Heading|标题)\s*[123]$', caseSensitive: false)
                        .hasMatch(a.value)));
            if (heading) {
              add(chapter, body.toString());
              chapter = textOf(e);
              body.clear();
            } else {
              body.writeln(textOf(e));
            }
          } else if (e.name.local == 'tbl') {
            bool first = true;
            for (final tr
                in e.childElements.where((n) => n.name.local == 'tr')) {
              final cells = tr.childElements
                  .where((n) => n.name.local == 'tc')
                  .map((n) => textOf(n).replaceAll('|', r'\|'))
                  .toList();
              body.writeln('|${cells.join('|')}|');
              if (first) body.writeln('|${'---|' * cells.length}');
              first = false;
            }
          }
        }
        add(chapter, body.toString());
      case 'image':
        final mime = lookupMimeType('', headerBytes: bytes);
        if (!['image/jpeg', 'image/png', 'image/webp'].contains(mime)) {
          throw const FormatException('仅支持 PNG、JPEG 和 WebP 图片');
        }
        final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
        final desc = await ui.ImageDescriptor.encoded(buffer);
        final wide = desc.width > desc.height;
        final resize = (wide ? desc.width : desc.height) > 1600;
        final codec = await desc.instantiateCodec(
            targetWidth: resize && wide ? 1600 : null,
            targetHeight: resize && !wide ? 1600 : null);
        final image = (await codec.getNextFrame()).image;
        final data = await image.toByteData();
        final pixels = (data!.buffer.asUint8List(), image.width, image.height);
        image.dispose();
        codec.dispose();
        desc.dispose();
        buffer.dispose();
        final jpeg = await compute(encodeStudyImage, pixels);
        meta.addAll({'mime': 'image/jpeg', 'base64': base64Encode(jpeg)});
      case 'link':
        final html = utf8.decode(bytes).replaceAll(
            RegExp(r'<(script|style|nav|footer|aside)\b[^>]*>.*?</\1>',
                caseSensitive: false, dotAll: true),
            '');
        String chapter = '正文';
        final body = StringBuffer();
        for (final m in RegExp(r'<(title|h[123]|p|li)\b[^>]*>(.*?)</\1>',
                caseSensitive: false, dotAll: true)
            .allMatches(html)) {
          final tag = m[1]!.toLowerCase();
          final value = m[2]!
              .replaceAll(RegExp('<[^>]*>'), '')
              .replaceAll('&nbsp;', ' ')
              .replaceAll('&amp;', '&')
              .replaceAll(RegExp(r'\s+'), ' ')
              .trim();
          if (tag == 'title') {
            title = value;
          } else if (tag.startsWith('h')) {
            add(chapter, body.toString());
            chapter = value;
            body.clear();
          } else {
            body.writeln(value);
          }
        }
        add(chapter, body.toString());
        if (parts.fold<int>(0, (n, c) => n + c.content.length) < 80) {
          parts.clear();
        }
      case 'bilibili':
        final body = StringBuffer();
        num start = 0, end = 0;
        String stamp(num n) =>
            '${(n ~/ 60).toString().padLeft(2, '0')}:${(n.toInt() % 60).toString().padLeft(2, '0')}';
        void finish() {
          if (body.isNotEmpty) {
            final span = '${stamp(start)}–${stamp(end)}';
            add(span, body.toString(), time: span);
            body.clear();
          }
        }
        for (final cue in meta['cues']) {
          final text = (cue['content'] as String)
              .replaceFirst(RegExp(r'^(嗯+|呃+|那个)[，, ]*'), '')
              .trim();
          if (text.isEmpty) continue;
          final num from = cue['from'] ?? end;
          if (from - start >= 240 ||
              from - end > 8 ||
              body.length > 900 ||
              RegExp(r'^(接下来|下面我们|第二点|第三点)').hasMatch(text)) {
            finish();
          }
          if (body.isEmpty) start = from;
          end = cue['to'] ?? from;
          body.writeln(text);
        }
        finish();
      default:
        add('正文', utf8.decode(bytes));
    }
    if (parts.isEmpty && type != 'image' && type != 'link') {
      throw const FormatException('未找到可用正文');
    }
    if (parts.length == 1 && !parts.first.low) {
      final original = parts.first;
      final text = original.content;
      final middle = text.length ~/ 2;
      final breaks = RegExp(r'[。\n！？；.!?]\s*')
          .allMatches(text)
          .map((m) => m.end)
          .where((i) => i >= 8 && text.length - i >= 8)
          .toList()
        ..sort((a, b) => (a - middle).abs().compareTo((b - middle).abs()));
      if (breaks.isNotEmpty) {
        final cut = breaks.first;
        parts.clear();
        for (final section in [text.substring(0, cut), text.substring(cut)]) {
          add(original.chapter, section,
              page: original.page, time: original.row['time_range']);
        }
      }
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    final row = {
      'id': id,
      'content_hash': id,
      'title': title,
      'source_type': type,
      'parser_version': 'v1',
      'raw_meta_json': jsonEncode(meta),
      'created_at': now,
      'updated_at': now
    };
    if (parts.isNotEmpty || type == 'image') {
      await (await db.database).transaction((tx) async {
        await tx.insert('materials', row);
        for (final chunk in parts) {
          await tx.insert('material_chunks', chunk.row);
        }
      });
    }
    return StudyMaterial(row, parts);
  }

  Future<StudyMaterial> input(String value, BilibiliService bili) async {
    final text = value.trim().replaceAll('\r\n', '\n');
    final url = RegExp(r'https?://[^\s，。】]+').firstMatch(text)?[0];
    if (RegExp(r'bilibili\.com/|b23\.tv/|^BV\w{10}$').hasMatch(text)) {
      final r = await bili.fetchVideoSubtitles(url ?? text);
      final data = {
        'bvid': r.bvid,
        'cid': r.cid,
        'page': r.page,
        'lang': r.lang,
        'cues': r.cues
      };
      return parse(r.title, 'bilibili', utf8.encode(jsonEncode(data)),
          metadata: data);
    }
    if (url != null && text == url) {
      final response =
          await http.get(Uri.parse(url)).timeout(const Duration(seconds: 20));
      if (response.statusCode != 200) {
        throw const FormatException('网页读取失败，请粘贴正文');
      }
      return parse(Uri.parse(url).host, 'link',
          utf8.encode(utf8.decode(response.bodyBytes, allowMalformed: true)));
    }
    return parse(
        String.fromCharCodes(text.runes.take(24)), 'text', utf8.encode(text));
  }

  Future<StudyMaterial> recognize(
      StudyMaterial material, Set<int> selected, GatewayClient client) async {
    final meta = Map<String, dynamic>.from(material.meta);
    meta['pages'] = Map<String, dynamic>.from(meta['pages']);
    final scans = meta['pages'] as Map;
    final result = await client.parsePages(material.id, [
      for (final page in selected)
        {
          'page': page,
          'mime': 'application/pdf',
          'base64': scans['$page'] as String
        }
    ]);
    await (await db.database).transaction((tx) async {
      for (final r in result['pages']) {
        final page = r['page'];
        if (!selected.contains(page) || (r['text'] as String).trim().isEmpty) {
          continue;
        }
        final original =
            material.chunks.where((c) => c.low && c.page == page).single;
        final chars = (r['text'] as String).trim().runes.toList();
        final count = (chars.length / 1200).ceil();
        for (int i = 0; i < count; i++) {
          final changes = {
            'chunk_index': 0,
            'content': String.fromCharCodes(chars, i * chars.length ~/ count,
                (i + 1) * chars.length ~/ count),
            'confidence': r['confidence'],
            'needs_cloud_ocr': 0
          };
          if (i == 0) {
            await tx.update('material_chunks', changes,
                where: 'id=?', whereArgs: [original.id]);
          } else {
            await tx.insert('material_chunks', {
              ...original.row,
              ...changes,
              'id': '${original.id}_ocr_$i',
              'chunk_index': i
            });
          }
        }
        scans.remove('$page');
      }
      final ordered = await tx.query('material_chunks',
          columns: ['id'],
          where: 'material_id=?',
          whereArgs: [material.id],
          orderBy: 'page_start,chunk_index');
      for (final (index, row) in ordered.indexed) {
        await tx.update('material_chunks', {'chunk_index': index},
            where: 'id=?', whereArgs: [row['id']]);
      }
      await tx.update(
          'materials',
          {
            'raw_meta_json': jsonEncode(meta),
            'updated_at': DateTime.now().millisecondsSinceEpoch
          },
          where: 'id=?',
          whereArgs: [material.id]);
    });
    return (await load(material.id))!;
  }
}
