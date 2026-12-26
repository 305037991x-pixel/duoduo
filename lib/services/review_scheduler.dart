import '../data/models/question.dart';
import 'gateway_client.dart';

class ReviewScheduler {
  static const intervals = [1, 3, 7, 14, 30];
  static Json next(Question q, String verdict, DateTime now,
      {DateTime? previous, bool retry = false}) {
    final correct = verdict == 'correct';
    if (correct &&
        (retry ||
            previous != null &&
                previous.year == now.year &&
                previous.month == now.month &&
                previous.day == now.day)) {
      return {};
    }
    final days =
        correct ? intervals[q.repetitions.clamp(0, intervals.length - 1)] : 0;
    return {
      'last_result': verdict,
      'wrong_count': q.wrongCount + (correct ? 0 : 1),
      'repetitions': correct ? q.repetitions + 1 : 0,
      'interval_days': days,
      'due_at':
          DateTime(now.year, now.month, now.day + days).millisecondsSinceEpoch
    };
  }
}
