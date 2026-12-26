import '../../../services/quiz_grader.dart';
import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';
import '../../../core/constants/app_colors.dart';
import '../../../data/models/question.dart';
import '../../../data/models/question_type.dart';

/// 匹配题 Widget
class MatchingWidget extends StatefulWidget {
  final Question question;
  final bool showResult;
  final ValueChanged<Map<String, String>> onMatchComplete;

  const MatchingWidget({
    super.key,
    required this.question,
    this.showResult = false,
    required this.onMatchComplete,
  });

  @override
  State<MatchingWidget> createState() => _MatchingWidgetState();
}

class _MatchingWidgetState extends State<MatchingWidget> {
  String? _selectedLeft;
  final Map<String, String> _matches = {};

  // 每对使用不同颜色，让用户直观看到配对关系
  static const List<Color> _pairBgColors = [
    Color(0xFFE3F2FD),
    Color(0xFFFCE4EC),
    Color(0xFFE8F5E9),
    Color(0xFFFFF8E1),
    Color(0xFFF3E5F5),
    Color(0xFFE0F7FA),
  ];
  static const List<Color> _pairBorderColors = [
    Color(0xFF1E88E5),
    Color(0xFFEC407A),
    Color(0xFF43A047),
    Color(0xFFFFB300),
    Color(0xFF8E24AA),
    Color(0xFF00ACC1),
  ];
  static const List<Color> _pairTextColors = [
    Color(0xFF0D47A1),
    Color(0xFFAD1457),
    Color(0xFF1B5E20),
    Color(0xFFE65100),
    Color(0xFF4A148C),
    Color(0xFF006064),
  ];

  int _getColorIndex(String leftItem) {
    final leftItems = widget.question.matchLeft ?? [];
    return leftItems.indexOf(leftItem) % _pairBgColors.length;
  }

  String? _getMatchedLeft(String rightItem) {
    for (final entry in _matches.entries) {
      if (entry.value == rightItem) return entry.key;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final leftItems = widget.question.matchLeft ?? [];
    final rightItems = widget.question.matchRight ?? [];
    final usedRights = _matches.values.toSet();
    final correct = QuizGrader.pairs(widget.question.answer);

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // 左侧
        Expanded(
          child: Column(
            children: leftItems.map((item) {
              final matchedRight = _matches[item];
              final isMatched = matchedRight != null;
              final isSelected = _selectedLeft == item && !isMatched;
              final colorIndex = _getColorIndex(item);
              final isCorrect = widget.showResult &&
                  isMatched &&
                  correct[item] == matchedRight;
              final isWrong = widget.showResult &&
                  isMatched &&
                  correct[item] != matchedRight;

              Color bgColor = Theme.of(context).colorScheme.surface;
              Color borderColor = AppColors.border;
              Color textColor = Theme.of(context).colorScheme.onSurface;
              Color? iconColor;

              if (isCorrect) {
                bgColor = AppColors.greenLight;
                borderColor = AppColors.green;
                textColor = AppColors.greenDark;
                iconColor = AppColors.green;
              } else if (isWrong) {
                bgColor = AppColors.redLight;
                borderColor = AppColors.red;
                textColor = AppColors.redDark;
                iconColor = AppColors.red;
              } else if (isMatched) {
                bgColor = _pairBgColors[colorIndex];
                borderColor = _pairBorderColors[colorIndex];
                textColor = _pairTextColors[colorIndex];
                iconColor = _pairBorderColors[colorIndex];
              } else if (isSelected) {
                bgColor = AppColors.blueLight;
                borderColor = AppColors.blue;
                textColor = AppColors.blueDark;
              }

              return Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: GestureDetector(
                  onTap: widget.showResult
                      ? null
                      : () {
                          if (isMatched) {
                            // 点击已匹配项可取消配对
                            setState(() => _matches.remove(item));
                            widget.onMatchComplete({});
                          } else {
                            setState(
                                () => _selectedLeft = isSelected ? null : item);
                          }
                        },
                  child: AnimatedContainer(
                    duration: 200.ms,
                    padding: const EdgeInsets.symmetric(
                        horizontal: 12, vertical: 14),
                    decoration: BoxDecoration(
                      color: bgColor,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: borderColor, width: 2),
                    ),
                    child: Row(
                      children: [
                        if (isMatched) ...[
                          Icon(
                            widget.showResult
                                ? (isCorrect ? Icons.check : Icons.close)
                                : Icons.link,
                            size: 16,
                            color: iconColor,
                          ),
                          const SizedBox(width: 6),
                        ],
                        Expanded(
                          child: Text(
                            item,
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                              color: textColor,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            }).toList(),
          ),
        ),
        const SizedBox(width: 8),
        // 右侧
        Expanded(
          child: Column(
            children: rightItems.map((item) {
              final isUsed = usedRights.contains(item);
              final matchedLeft = _getMatchedLeft(item);
              final colorIndex =
                  matchedLeft != null ? _getColorIndex(matchedLeft) : 0;
              final isCorrect = widget.showResult &&
                  isUsed &&
                  matchedLeft != null &&
                  correct[matchedLeft] == item;
              final isWrong = widget.showResult &&
                  isUsed &&
                  matchedLeft != null &&
                  correct[matchedLeft] != item;

              Color bgColor = Theme.of(context).colorScheme.surface;
              Color borderColor = AppColors.border;
              Color textColor = Theme.of(context).colorScheme.onSurface;
              Color? iconColor;

              if (isCorrect) {
                bgColor = AppColors.greenLight;
                borderColor = AppColors.green;
                textColor = AppColors.greenDark;
                iconColor = AppColors.green;
              } else if (isWrong) {
                bgColor = AppColors.redLight;
                borderColor = AppColors.red;
                textColor = AppColors.redDark;
                iconColor = AppColors.red;
              } else if (isUsed && matchedLeft != null) {
                bgColor = _pairBgColors[colorIndex];
                borderColor = _pairBorderColors[colorIndex];
                textColor = _pairTextColors[colorIndex];
                iconColor = _pairBorderColors[colorIndex];
              }

              return Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: GestureDetector(
                  onTap: widget.showResult || (_selectedLeft == null && !isUsed)
                      ? null
                      : () {
                          setState(() {
                            if (isUsed) {
                              _matches.remove(matchedLeft);
                            } else {
                              _matches[_selectedLeft!] = item;
                            }
                            _selectedLeft = null;
                          });
                          if (isUsed) {
                            widget.onMatchComplete({});
                          } else if (_matches.length == leftItems.length) {
                            widget.onMatchComplete(_matches);
                          }
                        },
                  child: AnimatedContainer(
                    duration: 200.ms,
                    padding: const EdgeInsets.symmetric(
                        horizontal: 12, vertical: 14),
                    decoration: BoxDecoration(
                      color: bgColor,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: borderColor, width: 2),
                    ),
                    child: Row(
                      children: [
                        if (isUsed) ...[
                          Icon(
                            widget.showResult
                                ? (isCorrect ? Icons.check : Icons.close)
                                : Icons.link,
                            size: 16,
                            color: iconColor,
                          ),
                          const SizedBox(width: 6),
                        ],
                        Expanded(
                          child: Text(
                            item,
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                              color: textColor,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            }).toList(),
          ),
        ),
      ],
    );
  }
}

/// 排序题 Widget
class OrderingWidget extends StatefulWidget {
  final Question question;
  final bool showResult;
  final ValueChanged<List<String>> onOrderChanged;

  const OrderingWidget({
    super.key,
    required this.question,
    this.showResult = false,
    required this.onOrderChanged,
  });

  @override
  State<OrderingWidget> createState() => _OrderingWidgetState();
}

class _OrderingWidgetState extends State<OrderingWidget> {
  late List<String> _items;
  @override
  void didUpdateWidget(covariant OrderingWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.question.id != widget.question.id) {
      _items = List.from(widget.question.options);
    }
  }

  @override
  void initState() {
    super.initState();
    _items = List.from(widget.question.options);
  }

  void _moveUp(int index) {
    if (index > 0) {
      setState(() {
        final item = _items.removeAt(index);
        _items.insert(index - 1, item);
      });
      widget.onOrderChanged(_items);
    }
  }

  void _moveDown(int index) {
    if (index < _items.length - 1) {
      setState(() {
        final item = _items.removeAt(index);
        _items.insert(index + 1, item);
      });
      widget.onOrderChanged(_items);
    }
  }

  @override
  Widget build(BuildContext context) {
    final correctOrder = widget.question.answer.split('|');

    return Column(
      children: List.generate(_items.length, (index) {
        final item = _items[index];
        final isCorrect = widget.showResult &&
            index < correctOrder.length &&
            item == correctOrder[index];

        return Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
            decoration: BoxDecoration(
              color: widget.showResult
                  ? (isCorrect ? AppColors.greenLight : AppColors.redLight)
                  : Theme.of(context).colorScheme.surface,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: widget.showResult
                    ? (isCorrect ? AppColors.green : AppColors.red)
                    : AppColors.border,
                width: 1,
              ),
            ),
            child: Row(
              children: [
                Container(
                  width: 28,
                  height: 28,
                  decoration: BoxDecoration(
                    color: widget.showResult
                        ? (isCorrect ? AppColors.green : AppColors.red)
                        : AppColors.surface,
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Center(
                    child: Text(
                      '${index + 1}',
                      style: TextStyle(
                        fontWeight: FontWeight.w800,
                        color: widget.showResult
                            ? Colors.white
                            : AppColors.textSecondary,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    item,
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      color: widget.showResult
                          ? AppColors.textPrimary
                          : Theme.of(context).colorScheme.onSurface,
                    ),
                  ),
                ),
                if (!widget.showResult) ...[
                  IconButton(
                    icon: const Icon(Icons.arrow_upward, size: 18),
                    color: index > 0
                        ? AppColors.textSecondary
                        : AppColors.textLight,
                    onPressed: index > 0 ? () => _moveUp(index) : null,
                  ),
                  IconButton(
                    icon: const Icon(Icons.arrow_downward, size: 18),
                    color: index < _items.length - 1
                        ? AppColors.textSecondary
                        : AppColors.textLight,
                    onPressed: index < _items.length - 1
                        ? () => _moveDown(index)
                        : null,
                  ),
                ],
              ],
            ),
          ),
        );
      }),
    );
  }
}

class QuestionWidget extends StatelessWidget {
  final Question question;
  final bool showResult;
  final String? selectedAnswer;
  final ValueChanged<String> onAnswerSelected;

  const QuestionWidget({
    super.key,
    required this.question,
    this.showResult = false,
    this.selectedAnswer,
    required this.onAnswerSelected,
  });

  @override
  Widget build(BuildContext context) {
    switch (question.type) {
      case QuestionType.multipleChoice:
      case QuestionType.trueFalse:
        return Column(children: [
          for (final option in question.options)
            Card(
                color: showResult && option == question.answer
                    ? Theme.of(context).colorScheme.primaryContainer
                    : null,
                child: ListTile(
                    selected: selectedAnswer == option,
                    leading: Icon(selectedAnswer == option
                        ? Icons.radio_button_checked
                        : Icons.radio_button_off),
                    title: Text(option),
                    onTap: showResult ? null : () => onAnswerSelected(option)))
        ]);
      case QuestionType.fillBlank:
      case QuestionType.essay:
        return TextField(
            readOnly: showResult,
            onChanged: onAnswerSelected,
            minLines: question.type == QuestionType.essay ? 4 : 1,
            maxLines: null,
            decoration: const InputDecoration(hintText: '输入答案'));
      case QuestionType.matching:
        return MatchingWidget(
          question: question,
          showResult: showResult,
          onMatchComplete: (matches) {
            final answerStr =
                matches.entries.map((e) => '${e.key}-${e.value}').join('|');
            onAnswerSelected(answerStr);
          },
        );
      case QuestionType.ordering:
        return OrderingWidget(
          key: ValueKey(question.id),
          question: question,
          showResult: showResult,
          onOrderChanged: (items) {
            onAnswerSelected(items.join('|'));
          },
        );
    }
  }
}
