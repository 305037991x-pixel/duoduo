import 'dart:convert';
import 'dart:typed_data';
import 'package:archive/archive.dart';

class PdfReader {
  final objects = <int, String>{};
  final pages = <int>[];
  final titles = <int, String>{};
  static final refs = RegExp(r'(\d+)\s+\d+\s+R\b');
  static int number(Match m) => int.parse(m[1]!);
  static String literal(String s) {
    if (s.startsWith('<')) {
      final hex = s.substring(1, s.length - 1).replaceAll(RegExp(r'\s'), '');
      if (hex.length.isOdd) return '�';
      s = String.fromCharCodes([
        for (int i = 0; i < hex.length; i += 2)
          int.parse(hex.substring(i, i + 2), radix: 16)
      ]);
    } else {
      s = s.substring(1, s.length - 1).replaceAllMapped(
          RegExp(r'\\([0-7]{1,3}|.)'),
          (m) => String.fromCharCode(
              int.tryParse(m[1]!, radix: 8) ?? m[1]!.codeUnitAt(0)));
    }
    if (s.startsWith('\xfe\xff')) {
      return String.fromCharCodes([
        for (int i = 2; i + 1 < s.length; i += 2)
          s.codeUnitAt(i) * 256 + s.codeUnitAt(i + 1)
      ]);
    }
    return utf8.decode(latin1.encode(s), allowMalformed: true);
  }

  PdfReader(Uint8List bytes) {
    final src = latin1.decode(bytes);
    if (!src.startsWith('%PDF-') || src.contains('/Encrypt')) {
      throw const FormatException('请使用未加密的 PDF');
    }
    for (final m in RegExp(r'(\d+)\s+\d+\s+obj\b(.*?)endobj', dotAll: true)
        .allMatches(src)) {
      objects[number(m)] = m[2]!.trim();
    }
    final visited = <int>{};
    void walk(int id) {
      if (!visited.add(id)) return;
      final obj = objects[id] ?? '';
      if (RegExp(r'/Type\s*/Page\b').hasMatch(obj)) {
        pages.add(id);
        return;
      }
      final kids = RegExp(r'/Kids\s*\[(.*?)\]', dotAll: true).firstMatch(obj);
      if (kids != null) {
        for (final ref in refs.allMatches(kids[1]!)) {
          walk(number(ref));
        }
      }
    }

    for (final obj in objects.values) {
      final root = RegExp(r'/Pages\s+(\d+)\s+\d+\s+R').firstMatch(obj);
      if (root != null) walk(number(root));
      final title = RegExp(r'/Title\s*(\((?:\\.|[^)])*\)|<[a-fA-F0-9\s]+>)')
          .firstMatch(obj);
      final dest =
          RegExp(r'/(?:Dest|D)\s*\[\s*(\d+)\s+\d+\s+R').firstMatch(obj);
      if (title != null && dest != null) {
        titles[number(dest)] = literal(title[1]!);
      }
    }
    if (pages.isEmpty) {
      for (final id in objects.keys) {
        walk(id);
      }
    }
    if (pages.isEmpty) throw const FormatException('无法读取此 PDF 的页面结构，请改用截图');
  }
  String _stream(String obj) {
    final m = RegExp(r'stream\r?\n(.*?)\r?\n?endstream', dotAll: true)
        .firstMatch(obj);
    if (m == null) return '';
    if (!obj.contains('/FlateDecode')) return m[1]!;
    try {
      return latin1
          .decode(const ZLibDecoder().decodeBytes(latin1.encode(m[1]!)));
    } catch (_) {
      return '';
    }
  }

  String? inherited(int id, String key) {
    int? cur = id;
    final seen = <int>{};
    while (cur != null && seen.add(cur)) {
      final body = objects[cur] ?? '';
      final match = RegExp('/$key' r'\s*(\d+\s+\d+\s+R|\[[^\]]*\]|<<|\d+)')
          .firstMatch(body);
      if (match != null) {
        if (match[1] != '<<') return match[1];
        final start = match.end - 2;
        int depth = 0;
        for (final token in RegExp('<<|>>').allMatches(body, start)) {
          depth += token[0] == '<<' ? 1 : -1;
          if (depth == 0) return body.substring(start, token.end);
        }
      }
      final parent = RegExp(r'/Parent\s+(\d+)').firstMatch(body);
      cur = parent == null ? null : number(parent);
    }
    return null;
  }

  String _resolve(String? value) {
    if (value == null) return '';
    final ref = refs.firstMatch(value);
    return ref != null && ref[0] == value ? objects[number(ref)] ?? '' : value;
  }

  final _maps = <int, Map<String, String>>{};
  Map<String, String> _font(int id) => _maps.putIfAbsent(id, () {
        final mapping = <String, String>{};
        final unicode = RegExp(r'/ToUnicode\s+(\d+)\s+\d+\s+R')
            .firstMatch(objects[id] ?? '');
        if (unicode == null) return mapping;
        final source = _stream(objects[number(unicode)] ?? '');
        final hex = RegExp(r'<([a-fA-F0-9]+)>');
        for (final block
            in RegExp(r'beginbf(char|range)(.*?)endbf\1', dotAll: true)
                .allMatches(source)) {
          final pattern = block[1] == 'char'
              ? RegExp(r'<\w+>\s*<\w+>')
              : RegExp(r'<\w+>\s*<\w+>\s*(?:<\w+>|\[[^\]]+\])');
          for (final line in pattern.allMatches(block[2]!)) {
            final values = hex
                .allMatches(line[0]!)
                .map((m) => m[1]!.toUpperCase())
                .toList();
            if (block[1] == 'char' && values.length == 2) {
              mapping[values.first] = literal('<FEFF${values.last}>');
            }
            if (block[1] != 'range' || values.length < 3) continue;
            final start = int.parse(values.first, radix: 16),
                end = int.parse(values[1], radix: 16);
            if (end - start > 65535) continue;
            for (int n = start; n <= end; n++) {
              final key = n
                  .toRadixString(16)
                  .padLeft(values.first.length, '0')
                  .toUpperCase();
              if (line[0]!.contains('[')) {
                if (n - start + 2 >= values.length) break;
                mapping[key] = literal('<FEFF${values[n - start + 2]}>');
              } else {
                final code = int.parse(values[2], radix: 16) + n - start;
                if (code <= 0x10ffff) mapping[key] = String.fromCharCode(code);
              }
            }
          }
        }
        return mapping;
      });
  String _decode(String token, Map<String, String> map) {
    if (map.isEmpty || !token.startsWith('<')) return literal(token);
    final hex = token
        .substring(1, token.length - 1)
        .toUpperCase()
        .replaceAll(RegExp(r'\s'), '');
    final out = StringBuffer();
    final sizes = map.keys.map((key) => key.length).toSet().toList()
      ..sort((a, b) => b.compareTo(a));
    int i = 0;
    while (i < hex.length) {
      final length = sizes
          .where((n) =>
              n + i <= hex.length && map.containsKey(hex.substring(i, i + n)))
          .firstOrNull;
      if (length == null) {
        out.write('�');
        i += 2;
      } else {
        out.write(map[hex.substring(i, i + length)]);
        i += length;
      }
    }
    return out.toString();
  }

  List<String> lines(int id) {
    final resources = _resolve(inherited(id, 'Resources'));
    final fontRef = RegExp(r'/Font\s*(\d+\s+\d+\s+R)').firstMatch(resources);
    final fonts = fontRef == null ? resources : _resolve(fontRef[1]);
    final dict = {
      for (final match
          in RegExp(r'/([^\s/]+)\s+(\d+)\s+\d+\s+R').allMatches(fonts))
        match[1]!: int.parse(match[2]!)
    };
    var active = <String, String>{};

    final contents =
        RegExp(r'/Contents\s*(\[.*?\]|\d+\s+\d+\s+R)', dotAll: true)
            .firstMatch(objects[id]!);
    final out = <String>[];
    for (final ref in refs.allMatches(contents?[1] ?? '')) {
      final stream = _stream(objects[number(ref)] ?? '');
      for (final op in RegExp(
              r'(\((?:\\.|[^)\\])*\)|<[a-fA-F0-9\s]+>|\[.*?\])\s*(?:Tj|TJ|\x27|\x22)|/([^\s/]+)\s+[-.\d]+\s+Tf',
              dotAll: true)
          .allMatches(stream)) {
        if (op[2] != null) {
          final font = dict[op[2]];
          active = font == null ? {} : _font(font);
          continue;
        }
        final line = RegExp(r'\((?:\\.|[^)\\])*\)|<[a-fA-F0-9\s]+>')
            .allMatches(op[1]!)
            .map((m) => _decode(m[0]!, active))
            .join()
            .trim();
        if (line.isNotEmpty) out.add(line);
      }
    }
    return out;
  }

  /// Rebuild only the selected page and its resource graph.
  Uint8List singlePage(int id) {
    final out = <int, String>{};
    final catalog = objects.keys.reduce((a, b) => a > b ? a : b) + 1,
        root = catalog + 1;
    final fields = StringBuffer();
    for (final key in [
      'MediaBox',
      'CropBox',
      'Rotate',
      'Resources',
      'Contents'
    ]) {
      final value = inherited(id, key);
      if (value != null) fields.write('/$key $value ');
    }
    if (!fields.toString().contains('/Contents')) {
      throw const FormatException('此页无法单独提取，请用截图');
    }
    void copy(int n, String obj) {
      if (out.containsKey(n)) return;
      final header = obj.split('stream').first;
      if (n != id &&
          RegExp(r'/Type\s*/(?:Pages?|Catalog|Filespec|EmbeddedFile)\b|/Metadata\b|/Annots\b')
              .hasMatch(header)) {
        throw const FormatException('页面引用了其他内容，请用截图');
      }
      out[n] = header.replaceAllMapped(refs, (m) => '${number(m)} 0 R') +
          obj.substring(header.length);
      for (final m in refs.allMatches(header)) {
        final child = number(m);
        if (child != root) {
          copy(child,
              objects[child] ?? (throw const FormatException('页面资源不完整')));
        }
      }
    }

    copy(id, '<</Type/Page /Parent $root 0 R $fields>>');
    out[root] = '<</Type/Pages /Count 1 /Kids [$id 0 R]>>';
    out[catalog] = '<</Type/Catalog /Pages $root 0 R>>';
    final pdf = StringBuffer('%PDF-1.5\n');
    final offsets = <int, int>{};
    out.forEach((n, obj) {
      offsets[n] = pdf.length;
      pdf.write('$n 0 obj\n$obj\nendobj\n');
    });
    final xref = pdf.length;
    pdf.write('xref\n0 1\n0000000000 65535 f \n');
    offsets.forEach((n, offset) =>
        pdf.write('$n 1\n${offset.toString().padLeft(10, '0')} 00000 n \n'));
    pdf.write(
        'trailer\n<< /Size ${root + 1} /Root $catalog 0 R >>\nstartxref\n$xref\n%%EOF\n');
    return latin1.encode(pdf.toString());
  }
}
