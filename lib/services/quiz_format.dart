import '../data/models/question.dart';
import '../data/models/question_type.dart';

const _text = {'type': 'string'};
const _list = {'type': 'array', 'items': _text};
Map<String, dynamic> _object(Map<String, dynamic> fields) => {
      'type': 'object',
      'properties': fields,
      'required': fields.keys.toList(),
      'additionalProperties': false,
    };
final quizSchema = _object({
  'title': _text,
  'questions': {
    'type': 'array',
    'items': _object({
      'type': {
        'type': 'string',
        'enum': QuestionType.values.map((e) => e.value).toList(),
      },
      'content': _text,
      'options': _list,
      'match_left': _list,
      'match_right': _list,
      'answer': _text,
      'source_chunk_id': _text,
      'evidence_quote': _text,
      'explanation': _text,
    }),
  },
});

String normalized(String s) => s.replaceAll(RegExp(r'\s+'), '').toLowerCase();

bool validQuestion(Map<String, dynamic> data) {
  for (final field in ['type', 'content', 'answer', 'explanation']) {
    if (data[field] is! String || (data[field] as String).trim().isEmpty) {
      return false;
    }
  }
  if (!QuestionType.values.any((t) => t.value == data['type'])) return false;
  for (final field in ['options', 'match_left', 'match_right']) {
    final values = data[field] ?? [];
    if (values is! List ||
        values.any((v) => v is! String || v.trim().isEmpty) ||
        values.cast<String>().map(normalized).toSet().length != values.length) {
      return false;
    }
  }
  for (final field in [
    'source_chunk_id',
    'evidence_quote',
    'material_id',
    'chapter_title'
  ]) {
    if (data[field] != null && data[field] is! String) return false;
  }
  final q = Question.fromJson(data, '');
  final options = q.options;
  final answer = q.answer;
  switch (q.type) {
    case QuestionType.multipleChoice:
      return options.length == 4 && options.contains(answer);
    case QuestionType.trueFalse:
      return options.length == 2 &&
          options.join('|') == '正确|错误' &&
          options.contains(answer);
    case QuestionType.fillBlank:
      return '___'.allMatches(q.content).length == 1 &&
          !q.content.contains('____');
    case QuestionType.essay:
      return true;
    case QuestionType.ordering:
      final steps = answer.split('|');
      return options.length >= 3 &&
          steps.length == options.length &&
          steps.toSet().containsAll(options) &&
          options.join('|') != answer;
    case QuestionType.matching:
      final left = {...?q.matchLeft};
      final right = {...?q.matchRight};
      if (left.length < 2 || left.length != right.length) return false;
      for (final pair in answer.split('|')) {
        final i = pair.indexOf('-');
        if (i < 1 ||
            !left.remove(pair.substring(0, i)) ||
            !right.remove(pair.substring(i + 1))) {
          return false;
        }
      }
      return left.isEmpty && right.isEmpty;
  }
}
