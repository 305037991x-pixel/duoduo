import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:dlg_q/core/providers/providers.dart';
import 'package:dlg_q/data/database/database_helper.dart';
import 'package:dlg_q/data/models/deck.dart';
import 'package:dlg_q/data/models/question.dart';
import 'package:dlg_q/data/models/user_stats.dart';
import 'package:dlg_q/main.dart';

class _EmptyDatabase extends Fake implements DatabaseHelper {
  @override
  Future<List<Deck>> getAllDecks() async => [];
  @override
  Future<List<Question>> getAllQuestions() async => [];
  @override
  Future<UserStats> getUserStats() async =>
      UserStats(lastStudyDate: DateTime.now());
}

void main() {
  testWidgets('App launches smoke test', (WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({});
    final original = ErrorWidget.builder;
    try {
      await tester.pumpWidget(ProviderScope(
        overrides: [databaseProvider.overrideWithValue(_EmptyDatabase())],
        child: const DIYDuolingoApp(),
      ));
      await tester.pumpAndSettle(const Duration(seconds: 2));
      expect(find.text('学习'), findsWidgets);
    } finally {
      ErrorWidget.builder = original;
    }
  });
}
