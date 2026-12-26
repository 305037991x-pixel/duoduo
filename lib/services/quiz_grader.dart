import 'package:flutter/foundation.dart';

enum Grade { correct, wrong, ambiguous, pendingSelfEval }

class QuizGrader {
  static Map<String, String> pairs(String answer) {
    final result = <String, String>{};
    for (final pair in answer.split('|')) {
      final i = pair.indexOf('-');
      if (i < 1 ||
          i == pair.length - 1 ||
          result.containsKey(pair.substring(0, i))) {
        return {};
      }
      result[pair.substring(0, i)] = pair.substring(i + 1);
    }
    return result;
  }

  static bool gradeMatching(
          Map<String, String> userMap, String expectedAnswer) =>
      userMap.isNotEmpty && mapEquals(userMap, pairs(expectedAnswer));
  static String _clean(String input) => String.fromCharCodes(
          input.runes.map((r) => r >= 0xff01 && r <= 0xff5e ? r - 0xfee0 : r))
      .replaceAll('−', '-')
      .trim()
      .replaceAll(RegExp(r'\s+'), ' ');
  static (String, BigInt, int)? _quantity(String text) {
    final m =
        RegExp(r'^([+-]?)(\d*)(?:\.(\d+))?\s*(%|km|m|cm|mm|kg|g|mg|L|mL)?$')
            .firstMatch(text);
    if (m == null) return null;
    final decimal = m[3] ?? '';
    final digits = m[2]! + decimal;
    if (digits.isEmpty) return null;
    const units = {
      '': ('', 0),
      '%': ('', -2),
      'km': ('m', 3),
      'm': ('m', 0),
      'cm': ('m', -2),
      'mm': ('m', -3),
      'kg': ('g', 3),
      'g': ('g', 0),
      'mg': ('g', -3),
      'L': ('L', 0),
      'mL': ('L', -3)
    };
    final u = units[m[4] ?? '']!;
    var n = BigInt.parse(digits) * (m[1] == '-' ? -BigInt.one : BigInt.one);
    var exponent = u.$2 - decimal.length;
    while (n != BigInt.zero && n % BigInt.from(10) == BigInt.zero) {
      n ~/= BigInt.from(10);
      exponent++;
    }
    return (u.$1, n, n == BigInt.zero ? 0 : exponent);
  }

  static Grade gradeFillBlankLocal(String userAnswer, String expectedAnswer) {
    final a = _clean(userAnswer), b = _clean(expectedAnswer);
    if (a.isEmpty) return Grade.wrong;
    if (a == b) return Grade.correct;
    final x = _quantity(a), y = _quantity(b);
    if (x != null && y != null) {
      if (a.startsWith('-') != b.startsWith('-')) return Grade.wrong;
      return x == y ? Grade.correct : Grade.wrong;
    }
    if (a.toLowerCase() == b.toLowerCase() ||
        a.replaceFirst(RegExp(r'^[+-]'), '') ==
            b.replaceFirst(RegExp(r'^[+-]'), '')) {
      return Grade.wrong;
    }
    return Grade.ambiguous;
  }

  static Future<Grade> judge(
      Future<Map<String, dynamic>> Function() request) async {
    try {
      final value = (await request())['correct'];
      if (value is bool) return value ? Grade.correct : Grade.wrong;
    } catch (_) {/* A failed request is never a grade. */}
    return Grade.pendingSelfEval;
  }
}
