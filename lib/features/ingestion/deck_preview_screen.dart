import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/providers/providers.dart';
import '../../services/content_analyzer.dart';
import '../../services/quiz_format.dart';
import '../../services/quiz_grader.dart';
import '../../data/models/question.dart';
import '../../data/models/question_type.dart';

class DeckPreviewScreen extends ConsumerStatefulWidget {
  final AnalysisResult result;
  const DeckPreviewScreen({super.key, required this.result});
  @override
  ConsumerState<DeckPreviewScreen> createState() => _Preview();
}

class _Preview extends ConsumerState<DeckPreviewScreen> {
  late String title = widget.result.title;
  late final questions = [...widget.result.questions];
  bool saving = false;
  Future<void> edit(int i) async {
    final data = questions[i].toJson();
    String? error;
    final updated = await showDialog<Question>(
        context: context,
        builder: (ctx) => StatefulBuilder(
            builder: (ctx, refresh) => AlertDialog(
                    title: const Text('编辑题目'),
                    content: SingleChildScrollView(
                        child:
                            Column(mainAxisSize: MainAxisSize.min, children: [
                      for (final entry in {
                        'content': '题干',
                        'answer': '答案',
                        'explanation': '解析'
                      }.entries)
                        Padding(
                            padding: const EdgeInsets.only(bottom: 14),
                            child: TextFormField(
                                initialValue: data[entry.key],
                                maxLines: null,
                                decoration:
                                    InputDecoration(labelText: entry.value),
                                onChanged: (v) => data[entry.key] = v.trim())),
                      if (error != null) Text(error!)
                    ])),
                    actions: [
                      TextButton(
                          onPressed: () => Navigator.pop(ctx),
                          child: const Text('取消')),
                      FilledButton(
                          onPressed: () {
                            if (!validQuestion(data)) {
                              refresh(() => error = '请检查题干、解析和答案，答案需与选项及题型一致');
                              return;
                            }
                            Navigator.pop(ctx, Question.fromJson(data, ''));
                          },
                          child: const Text('确定'))
                    ])));
    if (updated != null && mounted) {
      setState(() {
        questions[i] = updated;
        widget.result.edited.add(i);
      });
    }
  }

  Future<void> save() async {
    setState(() => saving = true);
    final r = widget.result;
    try {
      await ref.read(deckOperationsProvider).saveAnalysisResult(AnalysisResult(
          title: title.trim(),
          questions: questions,
          hash: r.hash,
          source: r.source,
          runId: r.runId,
          rules: r.rules)
        ..edited.addAll(r.edited));
      if (mounted) Navigator.pop(context, true);
    } catch (_) {
      if (mounted) {
        setState(() => saving = false);
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('保存失败，未写入题包，请重试')));
      }
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
      appBar: AppBar(title: const Text('题包预览'), actions: [
        TextButton(
            onPressed: saving || title.trim().isEmpty ? null : save,
            child: const Text('保存题包'))
      ]),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        TextFormField(
            initialValue: title,
            decoration: const InputDecoration(labelText: '题包名'),
            onChanged: (v) => setState(() => title = v)),
        const SizedBox(height: 18),
        for (final (i, q) in questions.indexed)
          Card(
              child: ListTile(
                  onTap: saving ? null : () => edit(i),
                  trailing: const Icon(Icons.edit_outlined),
                  title: Text('${i + 1}. ${q.content}'),
                  subtitle: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        for (final option in q.options) Text(option),
                        if (q.type == QuestionType.matching)
                          for (final pair in QuizGrader.pairs(q.answer).entries)
                            Text('${pair.key} → ${pair.value}')
                        else
                          Text('答案  ${q.answer}'),
                        Text(q.explanation ?? ''),
                        if (q.evidenceQuote?.isNotEmpty == true)
                          Text('原文依据  ${q.evidenceQuote}',
                              style: TextStyle(
                                  color: Theme.of(context).colorScheme.primary))
                      ])))
      ]));
}
