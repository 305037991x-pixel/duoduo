import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/providers/providers.dart';
import '../../data/models/question.dart';
import '../home/home_screen.dart';
import '../learning/quiz_screen.dart';

class DeckListScreen extends ConsumerStatefulWidget {
  const DeckListScreen({super.key});
  @override
  ConsumerState<DeckListScreen> createState() => _Library();
}

class _Library extends ConsumerState<DeckListScreen> {
  String query = '';
  Future<void> remove({String? question, String? deck}) async {
    final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
                title: Text(deck == null ? '删除这道题？' : '删除整个题包？'),
                content: const Text('同时删除对应的作答和反馈记录，材料仍保留。'),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(ctx),
                      child: const Text('取消')),
                  FilledButton(
                      onPressed: () => Navigator.pop(ctx, true),
                      child: const Text('删除'))
                ]));
    if (ok == true && mounted) {
      await ref
          .read(deckOperationsProvider)
          .remove(questionId: question, deckId: deck);
    }
  }

  @override
  Widget build(BuildContext context) {
    final all = ref.watch(allQuestionsProvider).valueOrNull ?? [];
    final decks = ref.watch(deckListProvider).valueOrNull ?? [];
    final materials = ref.watch(materialsProvider);
    final groups = <String, String>{
      for (final m in materials.valueOrNull ?? []) m['id']: m['title']
    };
    final byId = <String, List<Question>>{};
    for (final q in all) {
      final key = groups.containsKey(q.materialId) ? q.materialId! : q.deckId;
      (byId[key] ??= []).add(q);
    }
    for (final d in decks) {
      if (byId.containsKey(d.id) || d.questionCount == 0) {
        groups[d.id] = d.title;
      }
    }
    final active = all.where((q) => q.isSuspended == 0).toList();
    return Scaffold(
        appBar: mainBar(context, '材料库'),
        floatingActionButton: FloatingActionButton.extended(
            onPressed: () => importMaterial(context),
            icon: const Icon(Icons.add),
            label: const Text('导入材料')),
        body: ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 100),
            children: [
              Row(children: [
                Expanded(
                    child: TextField(
                        decoration: const InputDecoration(
                            hintText: '搜索材料、章节或题目',
                            prefixIcon: Icon(Icons.search)),
                        onChanged: (v) =>
                            setState(() => query = v.trim().toLowerCase()))),
                TextButton(
                    onPressed: active.isEmpty
                        ? null
                        : () => practice(
                            context, (active..shuffle()).take(5).toList()),
                    child: const Text('随机 5 题'))
              ]),
              const SizedBox(height: 16),
              if (materials.hasError) const Text('材料读取失败'),
              for (final entry in groups.entries) ...[
                Builder(builder: (context) {
                  final qs = byId[entry.key] ?? <Question>[];
                  final ids = qs.map((q) => q.deckId).toSet()..add(entry.key);
                  final packs = decks.where((d) => ids.contains(d.id));
                  final matches = entry.value.toLowerCase().contains(query) ||
                      packs.any((d) => d.title.toLowerCase().contains(query));
                  final chapters = <String, List<Question>>{};
                  for (final q in qs) {
                    if (matches ||
                        '${q.chapterTitle}${q.content}'
                            .toLowerCase()
                            .contains(query)) {
                      (chapters[q.chapterTitle ?? '正文'] ??= []).add(q);
                    }
                  }
                  if (!matches && chapters.isEmpty) {
                    return const SizedBox.shrink();
                  }
                  return Card(
                      child: ExpansionTile(
                          key: ValueKey(entry.key),
                          title: Text(entry.value),
                          subtitle: Text('${qs.length} 题'),
                          children: [
                        if (!packs.any((d) => d.id == entry.key))
                          ListTile(
                              leading: const Icon(Icons.playlist_add),
                              title: const Text('按章补出题'),
                              onTap: () => importMaterial(context, entry.key)),
                        for (final d in packs)
                          ListTile(
                              title: Text(d.title),
                              subtitle: Text('题包 · ${d.questionCount} 题'),
                              trailing: IconButton(
                                  icon: const Icon(Icons.delete_outline),
                                  onPressed: () => remove(deck: d.id)),
                              onTap: () => practice(
                                  context,
                                  active
                                      .where((q) => q.deckId == d.id)
                                      .toList())),
                        for (final c in chapters.entries)
                          ExpansionTile(title: Text(c.key), children: [
                            for (final q in c.value)
                              ListTile(
                                  title: Text(q.content),
                                  subtitle: Text(q.isSuspended == 1
                                      ? '已移出复习'
                                      : q.type.label),
                                  onTap: () => practice(context, [q]),
                                  trailing: IconButton(
                                      icon: const Icon(Icons.delete_outline),
                                      onPressed: () => remove(question: q.id)))
                          ])
                      ]));
                })
              ]
            ]));
  }
}
