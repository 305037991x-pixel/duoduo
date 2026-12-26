import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/providers/providers.dart';
import '../../core/constants/app_colors.dart';
import '../learning/quiz_screen.dart';
import '../ingestion/ingestion_screen.dart';
import '../settings/settings_screen.dart';

AppBar mainBar(BuildContext context, String title) =>
    AppBar(title: Text(title), actions: [
      IconButton(
          tooltip: '设置',
          icon: const Icon(Icons.settings_outlined),
          onPressed: () => Navigator.push(context,
              MaterialPageRoute(builder: (_) => const SettingsScreen())))
    ]);
void importMaterial(BuildContext context, [String? id]) => Navigator.push(
    context,
    MaterialPageRoute(builder: (_) => IngestionScreen(materialId: id)));

class HomeScreen extends ConsumerWidget {
  const HomeScreen({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final due = ref.watch(dueQuestionsProvider);
    final wrong = ref.watch(wrongQuestionsProvider).valueOrNull ?? [];
    final recent = ref.watch(materialsProvider);
    final all = ref.watch(allQuestionsProvider).valueOrNull ?? [];
    return Scaffold(
        appBar: mainBar(context, '复习'),
        body: ListView(padding: const EdgeInsets.all(18), children: [
          due.when(
              loading: () => const LinearProgressIndicator(),
              error: (_, __) => const Text('题库读取失败'),
              data: (items) => Card(
                  color: AppColors.greenLight,
                  child: Padding(
                      padding: const EdgeInsets.all(22),
                      child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            const Text('今日到期复习',
                                style: TextStyle(
                                    fontSize: 18,
                                    color: Color(0xff24551b),
                                    fontWeight: FontWeight.bold)),
                            Row(children: [
                              Expanded(
                                  child: Text('${items.length} 题',
                                      style: const TextStyle(
                                          fontSize: 42,
                                          color: Color(0xff153d12),
                                          fontWeight: FontWeight.w900))),
                              const Icon(Icons.style_rounded,
                                  color: AppColors.greenDark, size: 56)
                            ]),
                            const SizedBox(height: 16),
                            FilledButton.icon(
                                icon: const Icon(Icons.arrow_forward_rounded),
                                onPressed: () => items.isEmpty
                                    ? importMaterial(context)
                                    : practice(context, items),
                                label: Text(items.isNotEmpty
                                    ? '继续练习'
                                    : all.isEmpty
                                        ? '导入第一份材料'
                                        : '今日已完成 · 添加材料'))
                          ])))),
          Card(
              child: ListTile(
                  leading:
                      const Icon(Icons.bookmark_outline, color: AppColors.blue),
                  title: Text('近期错题 · ${wrong.length} 题'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap:
                      wrong.isEmpty ? null : () => practice(context, wrong))),
          Row(children: [
            Text('最近材料', style: Theme.of(context).textTheme.titleLarge),
            const Spacer(),
            TextButton.icon(
                onPressed: () => importMaterial(context),
                icon: const Icon(Icons.add),
                label: const Text('导入'))
          ]),
          for (final m in (recent.valueOrNull ?? []).take(6))
            Card(child: Builder(builder: (context) {
              final qs = all
                  .where((q) => q.materialId == m['id'] && q.isSuspended == 0)
                  .toList();
              return ListTile(
                  title: Text(m['title'],
                      maxLines: 2, overflow: TextOverflow.ellipsis),
                  subtitle: Text('${qs.length} 题'),
                  onTap: () => qs.isEmpty
                      ? importMaterial(context, m['id'])
                      : practice(context, qs),
                  trailing: TextButton(
                      onPressed: () => importMaterial(context, m['id']),
                      child: const Text('补出题')));
            })),
        ]));
  }
}

class WrongScreen extends ConsumerWidget {
  const WrongScreen({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final wrong = ref.watch(wrongQuestionsProvider);
    return Scaffold(
        appBar: mainBar(context, '错题本'),
        body: wrong.when(
            loading: () => const LinearProgressIndicator(),
            error: (_, __) => const Text('错题读取失败'),
            data: (items) => items.isEmpty
                ? const Center(child: Text('还没有需要重练的错题'))
                : ListView.builder(
                    padding: const EdgeInsets.all(16),
                    itemCount: items.length + 1,
                    itemBuilder: (context, i) {
                      if (i == 0) {
                        return Padding(
                            padding: const EdgeInsets.only(bottom: 16),
                            child: FilledButton(
                                onPressed: () => practice(context, items),
                                child: Text('重练全部 ${items.length} 题')));
                      }
                      final q = items[i - 1];
                      return Card(
                          child: ListTile(
                              title: Text(q.content),
                              subtitle: Text(
                                  '${q.chapterTitle ?? q.type.label} · 答错 ${q.wrongCount} 次'),
                              onTap: () => practice(context, [q])));
                    })));
  }
}
