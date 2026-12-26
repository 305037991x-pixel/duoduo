import 'package:file_picker/file_picker.dart';
import 'package:image_picker/image_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:receive_sharing_intent/receive_sharing_intent.dart';
import '../../core/providers/providers.dart';
import '../../services/material_parser.dart';
import '../../services/gateway_client.dart';
import 'deck_preview_screen.dart';

class IngestionScreen extends ConsumerStatefulWidget {
  final List<SharedMediaFile> shared;
  final String? materialId;
  const IngestionScreen({super.key, this.shared = const [], this.materialId});
  @override
  ConsumerState<IngestionScreen> createState() => _Ingest();
}

class _Ingest extends ConsumerState<IngestionScreen> {
  final items = <String, StudyMaterial>{};
  final selected = <String>{}, scans = <String>{};
  final input = TextEditingController();
  bool busy = false;
  String? error, request;
  int count = 10;
  MaterialParser get parser => ref.read(parserProvider);
  @override
  void dispose() {
    input.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      run(() async {
        if (widget.materialId != null) {
          add((await parser.load(widget.materialId!))!);
        }
        for (final file in widget.shared) {
          try {
            if (file.type == SharedMediaType.image) {
              await picture(XFile(file.path));
            } else {
              await paste(file.path);
            }
          } catch (e) {
            error = describe(e);
          }
        }
      });
    });
  }

  String describe(Object e) => e is FormatException
      ? e.message
      : e is Exception
          ? e.toString().split('\n').first
          : '材料处理失败，请检查格式';
  Future<void> run(Future<void> Function() task) async {
    if (busy) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await task();
    } catch (e) {
      error = describe(e);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  void add(StudyMaterial material) {
    if (!mounted) return;
    request = null;
    items[material.id] = material;
    for (final c in material.chunks) {
      if (selected.length < 4 && !c.low && !c.generated) selected.add(c.id);
    }
    ref.invalidate(materialsProvider);
  }

  Future<void> paste(String text) async {
    if (text.trim().isEmpty) return;
    add(await parser.input(text, ref.read(bilibiliServiceProvider)));
    if (mounted) input.clear();
  }

  Future<void> picture(XFile file) async => add(await parser.image(file));
  Future<void> files() async {
    final result = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['pdf', 'docx'],
        allowMultiple: true,
        withData: true);
    for (final f in result?.files ?? <PlatformFile>[]) {
      add(await parser.parse(f.name, f.extension!.toLowerCase(), f.bytes!));
    }
  }

  Future<void> generate() async {
    if (input.text.trim().isNotEmpty) {
      throw const FormatException('请先添加输入框中的内容，或清空后再生成');
    }
    final chunks = items.values
        .expand((m) => m.chunks)
        .where((c) => selected.contains(c.id))
        .toList();
    final images = items.values.where((m) => m.type == 'image').toList();
    if (chunks.isEmpty && images.isEmpty) {
      throw const FormatException('请选择可出题的内容');
    }
    final result = await ref.read(contentAnalyzerProvider).analyze(
        chunks: chunks,
        images: images,
        source: chunks.isEmpty ? 'image' : items[chunks.first.material]!.type,
        questionCount: count,
        requestId: request ??= newId());
    if (!mounted) return;
    request = null;
    final saved = await Navigator.push<bool>(context,
        MaterialPageRoute(builder: (_) => DeckPreviewScreen(result: result)));
    if (mounted && saved == true) Navigator.pop(context);
  }

  Widget materialCard(StudyMaterial m) {
    final lows = m.chunks.where((c) => c.low).toList();
    final pages = lows.isEmpty ? {} : m.meta['pages'] as Map;
    final chosen =
        lows.where((c) => scans.contains(c.id)).map((c) => c.page!).toSet();
    return Card(
        child: Column(children: [
      ListTile(
          title: Text(m.title),
          subtitle: Text(m.type == 'image'
              ? '图片'
              : m.chunks.isEmpty
                  ? '网页正文不足 80 字，请粘贴正文'
                  : '${m.chunks.length} 个材料块'),
          trailing: IconButton(
              tooltip: '移除',
              onPressed: () => setState(() {
                    items.remove(m.id);
                    selected.removeAll(m.chunks.map((c) => c.id));
                    scans.removeAll(m.chunks.map((c) => c.id));
                    request = null;
                  }),
              icon: const Icon(Icons.close))),
      if (lows.isNotEmpty)
        ExpansionTile(
            title: Text('检测到 ${lows.length} 页扫描/公式页，可勾选送云端识别（限 10 页）'),
            children: [
              for (final c in lows)
                CheckboxListTile(
                    title: Text(
                        '第 ${c.page} 页${pages.containsKey('${c.page}') ? '' : ' · 无法单独提取，请用截图'}'),
                    value: scans.contains(c.id),
                    onChanged: !pages.containsKey('${c.page}') ||
                            chosen.length >= 10 && !chosen.contains(c.page)
                        ? null
                        : (v) => setState(() =>
                            v == true ? scans.add(c.id) : scans.remove(c.id))),
              TextButton(
                  onPressed: chosen.isEmpty
                      ? null
                      : () => run(() async {
                            add(await parser.recognize(
                                m, chosen, ref.read(gatewayProvider)));
                            scans.removeAll(lows.map((c) => c.id));
                          }),
                  child: Text('仅识别所选 ${chosen.length} 页'))
            ]),
      for (final c in m.chunks.where((c) => !c.low))
        CheckboxListTile(
            value: selected.contains(c.id),
            onChanged: !selected.contains(c.id) && selected.length >= 4
                ? null
                : (v) => setState(() {
                      request = null;
                      v == true ? selected.add(c.id) : selected.remove(c.id);
                    }),
            title: Text(
                '${c.chapter}${c.page == null ? '' : ' · 第 ${c.page} 页'}${c.generated ? ' · 已出题' : ''}'),
            subtitle:
                Text(c.content, maxLines: 2, overflow: TextOverflow.ellipsis))
    ]));
  }

  @override
  Widget build(BuildContext context) => Scaffold(
      appBar: AppBar(title: const Text('待出题材料清单')),
      body: SafeArea(
          child: AbsorbPointer(
              absorbing: busy,
              child: Column(children: [
                if (busy) const LinearProgressIndicator(),
                Expanded(
                    child:
                        ListView(padding: const EdgeInsets.all(16), children: [
                  TextField(
                      controller: input,
                      maxLines: 4,
                      minLines: 2,
                      decoration: InputDecoration(
                          hintText: '粘贴文字、网页或 B 站链接',
                          suffixIcon: IconButton(
                              tooltip: '添加',
                              icon: const Icon(Icons.add_circle),
                              onPressed: () => run(() => paste(input.text))))),
                  Wrap(spacing: 12, children: [
                    TextButton.icon(
                        icon: const Icon(Icons.photo_library_outlined),
                        onPressed: () => run(() async {
                              for (final file
                                  in await ImagePicker().pickMultiImage()) {
                                await picture(file);
                              }
                            }),
                        label: const Text('选择图片')),
                    TextButton.icon(
                        icon: const Icon(Icons.description_outlined),
                        onPressed: () => run(files),
                        label: const Text('PDF / DOCX'))
                  ]),
                  for (final m in items.values) materialCard(m)
                ])),
                if (error != null)
                  Padding(
                      padding: const EdgeInsets.all(8),
                      child: Text(error!,
                          maxLines: 3,
                          style: TextStyle(
                              color: Theme.of(context).colorScheme.error))),
                Padding(
                    padding: const EdgeInsets.all(14),
                    child: Row(children: [
                      DropdownButton<int>(
                          value: count,
                          items: [
                            for (final n in [5, 10, 15, 20])
                              DropdownMenuItem(value: n, child: Text('$n 题'))
                          ],
                          onChanged: (v) => setState(() {
                                count = v!;
                                request = null;
                              })),
                      const SizedBox(width: 16),
                      Expanded(
                          child: FilledButton(
                              onPressed:
                                  items.isEmpty ? null : () => run(generate),
                              child: Text(
                                  '生成题包 · ${selected.length} 块 / ${items.values.where((m) => m.type == 'image').length} 图')))
                    ]))
              ]))));
}
