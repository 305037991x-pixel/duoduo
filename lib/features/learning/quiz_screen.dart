import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/providers/providers.dart';
import '../../data/models/question.dart';
import '../../data/models/question_type.dart';
import '../../services/gateway_client.dart';
import '../../services/quiz_grader.dart';
import '../../services/telemetry_service.dart';
import 'widgets/question_widgets.dart';

void practice(BuildContext context, List<Question> questions) {
  if (questions.isEmpty) return;
  Navigator.push(context,
      MaterialPageRoute(builder: (_) => QuizScreen(questions: questions)));
}

class QuizScreen extends ConsumerStatefulWidget {
  final List<Question> questions;
  const QuizScreen({super.key, required this.questions});
  @override
  ConsumerState<QuizScreen> createState() => _Quiz();
}

class _Quiz extends ConsumerState<QuizScreen> {
  late final queue = [...widget.questions];
  int index = 0;
  bool busy = false, pending = false;
  String answer = '', feedback = '', logId = newId();
  String? result, beforeOverride;
  Question get q => queue[index];
  bool get retry => index >= widget.questions.length;
  bool get revealed => pending || result != null;
  Future<void> save(String verdict, String method,
      {bool override = false}) async {
    if (busy) return;
    setState(() => busy = true);
    try {
      await ref.read(databaseProvider).record(
          q, verdict, method, retry ? 'retry' : 'review', logId,
          override: override);
      if (!mounted) return;
      ref.read(deckOperationsProvider).refresh();
      setState(() {
        result = verdict;
        pending = false;
        if (!retry) {
          if (verdict != 'correct') {
            queue.add(Question.fromMap({
              ...q.toMap(),
              'last_result': verdict,
              'repetitions': 0,
              'wrong_count': q.wrongCount + 1,
              'due_at':
                  DateUtils.dateOnly(DateTime.now()).millisecondsSinceEpoch
            }));
          } else if (override) {
            for (int i = queue.length - 1; i >= widget.questions.length; i--) {
              if (queue[i].id == q.id) queue.removeAt(i);
            }
          }
        }
      });
    } catch (_) {
      if (mounted) message('记录保存失败，请重试');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  void message(String text) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  void submit() {
    FocusScope.of(context).unfocus();
    final grade = switch (q.type) {
      QuestionType.essay => Grade.pendingSelfEval,
      QuestionType.fillBlank =>
        QuizGrader.gradeFillBlankLocal(answer, q.answer),
      QuestionType.matching =>
        QuizGrader.gradeMatching(QuizGrader.pairs(answer), q.answer)
            ? Grade.correct
            : Grade.wrong,
      _ => answer == q.answer ? Grade.correct : Grade.wrong
    };
    if (grade == Grade.ambiguous || grade == Grade.pendingSelfEval) {
      setState(() => pending = true);
      return;
    }
    save(grade.name, 'local');
  }

  Future<void> judge() async {
    setState(() => busy = true);
    String comment = '';
    final grade = await QuizGrader.judge(() async {
      final r = await ref.read(gatewayProvider).judge({
        'mode': q.type.value,
        'question': q.content,
        'reference_answer': q.answer,
        'user_answer': answer,
        'evidence_quote': q.evidenceQuote ?? ''
      });
      comment = r['feedback'] ?? '';
      return r;
    });
    if (!mounted) return;
    setState(() {
      busy = false;
      feedback = grade == Grade.pendingSelfEval ? '暂时无法点评，请对照参考答案自评。' : comment;
    });
    if (grade != Grade.pendingSelfEval) await save(grade.name, 'gateway');
  }

  void next() {
    if (index == queue.length - 1) {
      ref.read(deckOperationsProvider).flush();
      Navigator.pop(context);
      return;
    }
    setState(() {
      index++;
      answer = '';
      pending = false;
      result = null;
      beforeOverride = null;
      feedback = '';
      logId = newId();
    });
  }

  Future<void> actions() async {
    final choice = await showModalBottomSheet<String>(
        context: context,
        builder: (ctx) => SafeArea(
                child: ListView(shrinkWrap: true, children: [
              if (beforeOverride != null && result == 'correct')
                ListTile(
                    title: const Text('撤销改判'),
                    onTap: () => Navigator.pop(ctx, 'undo')),
              if (result != null && result != 'correct')
                ListTile(
                    title: const Text('改判为正确'),
                    onTap: () => Navigator.pop(ctx, 'override')),
              ListTile(
                  title: Text(q.isSuspended == 1 ? '恢复复习' : '移出复习'),
                  onTap: () => Navigator.pop(ctx, 'suspend')),
              const Divider(),
              for (final reason in TelemetryService.feedbackReasons)
                ListTile(
                    title: Text('标错 · $reason'),
                    onTap: () => Navigator.pop(ctx, reason))
            ])));
    if (!mounted || choice == null) return;
    if (choice == 'override') {
      beforeOverride = result;
      await save('correct', 'manual', override: true);
      return;
    }
    if (choice == 'undo') {
      await save(beforeOverride!, 'manual', override: true);
      if (result != 'correct') beforeOverride = null;
      return;
    }
    if (choice == 'suspend') {
      final item = q;
      final ops = ref.read(deckOperationsProvider);
      final messenger = ScaffoldMessenger.of(context);
      final remove = item.isSuspended == 0;
      await ops.db.suspend(item.id, remove);
      ops.refresh();
      if (!mounted) return;
      messenger.showSnackBar(SnackBar(
          content: Text(remove ? '已移出复习' : '已恢复复习'),
          action: SnackBarAction(
              label: '撤销',
              onPressed: () async {
                await ops.db.suspend(item.id, !remove);
                ops.refresh();
              })));
      if (remove) {
        for (int i = queue.length - 1; i > index; i--) {
          if (queue[i].id == item.id) queue.removeAt(i);
        }
        next();
      }
      return;
    }
    await ref.read(feedbackServiceProvider).submit(question: q, reason: choice);
    if (mounted) message('已记录反馈');
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Scaffold(
        appBar: AppBar(
            title: Text('${index + 1} / ${queue.length}'),
            actions: [
              TextButton(
                  onPressed: busy ? null : actions,
                  child: const Text('标错 / 改判'))
            ],
            bottom: PreferredSize(
                preferredSize: const Size.fromHeight(6),
                child: LinearProgressIndicator(
                    value: (index + 1) / queue.length, minHeight: 6))),
        body: SafeArea(
            child: ListView(
                key: ValueKey(index),
                padding: const EdgeInsets.all(20),
                children: [
              Text('${retry ? '本轮重练 · ' : ''}${q.type.label}',
                  style: TextStyle(
                      color: colors.primary, fontWeight: FontWeight.bold)),
              const SizedBox(height: 12),
              Text(q.content,
                  style: Theme.of(context)
                      .textTheme
                      .titleLarge
                      ?.copyWith(height: 1.45, fontWeight: FontWeight.bold)),
              const SizedBox(height: 22),
              IgnorePointer(
                  ignoring: busy || revealed,
                  child: QuestionWidget(
                      key: ValueKey(q.id),
                      question: q,
                      showResult: revealed,
                      selectedAnswer: answer,
                      onAnswerSelected: (v) => setState(() => answer = v))),
              const SizedBox(height: 18),
              if (revealed) ...[
                Card(
                    child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                  pending
                                      ? '对照答案自评'
                                      : result == 'correct'
                                          ? '答对了'
                                          : result == 'partial'
                                              ? '还没答全'
                                              : '再练一次',
                                  style:
                                      Theme.of(context).textTheme.titleMedium),
                              Text('参考答案  ${q.answer}'),
                              if (feedback.isNotEmpty) Text(feedback),
                              if (q.explanation != null) Text(q.explanation!),
                              if (q.evidenceQuote?.isNotEmpty == true) ...[
                                const Divider(),
                                Text('原文依据 · ${q.chapterTitle ?? ''}'),
                                SelectableText(q.evidenceQuote!,
                                    style: TextStyle(
                                        backgroundColor:
                                            colors.primaryContainer,
                                        color: colors.onPrimaryContainer,
                                        height: 1.6))
                              ]
                            ]))),
                if (pending) ...[
                  Wrap(spacing: 6, runSpacing: 8, children: [
                    for (final e in {
                      'correct': '已掌握',
                      'partial': '不完整',
                      'wrong': '没记住'
                    }.entries)
                      FilledButton.tonal(
                          onPressed: busy ? null : () => save(e.key, 'self'),
                          child: Text(e.value))
                  ]),
                  if (answer.length <= GatewayClient.maxAnswerLength)
                    TextButton(
                        onPressed: busy ? null : judge,
                        child: const Text('请网关 AI 点评'))
                ] else
                  FilledButton(
                      onPressed: busy ? null : next,
                      child: Text(index == queue.length - 1 ? '完成' : '下一题'))
              ] else
                FilledButton(
                    onPressed: busy || answer.trim().isEmpty ? null : submit,
                    child: const Text('提交答案')),
              if (busy) const LinearProgressIndicator()
            ])));
  }
}
