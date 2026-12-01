import 'package:flutter/widgets.dart';
import 'package:material_ui/material_ui.dart' show Icon, Icons, InkWell;
import 'package:rubisco_browser/features/page_prompts/html_date.dart';
import 'package:rubisco_browser/features/page_prompts/prompt_widgets.dart';

/// Text as the dialog it is in sets it, in another size or colour.
TextStyle _style(
  BuildContext context, {
  double? fontSize,
  FontWeight? fontWeight,
  Color? color,
}) => DefaultTextStyle.of(context).style.copyWith(
  fontSize: fontSize,
  fontWeight: fontWeight,
  color: color,
  decoration: TextDecoration.none,
);

// ---------------------------------------------------------------------------
// Colour
// ---------------------------------------------------------------------------

/// The text of [color] as the page has it: "#rrggbb".
String colorHex(Color color) =>
    '#${(color.toARGB32() & 0xffffff).toRadixString(16).padLeft(6, '0')}';

Color? parseColorHex(String text) {
  final match = RegExp(r'^#?([0-9a-fA-F]{6})$').firstMatch(text.trim());
  if (match == null) return null;
  return Color(0xff000000 | int.parse(match[1]!, radix: 16));
}

/// What a page's `<input type=color>` is picked from: a few colours at hand, a
/// box for the exact one, and what it comes to. [color] always holds it, as the
/// page follows the colour as it is picked.
class ColorPickerContent extends StatefulWidget {
  const ColorPickerContent({super.key, required this.color});

  final ValueNotifier<String> color;

  @override
  State<ColorPickerContent> createState() => _ColorPickerContentState();
}

class _ColorPickerContentState extends State<ColorPickerContent> {
  static final List<Color> _swatches = [
    for (final gray in const [0.0, 0.2, 0.4, 0.6, 0.8, 0.9, 0.96, 1.0])
      HSLColor.fromAHSL(1, 0, 0, gray).toColor(),
    for (final lightness in const [0.82, 0.68, 0.54, 0.4, 0.26])
      for (final hue in const [
        0.0,
        28.0,
        50.0,
        120.0,
        180.0,
        210.0,
        270.0,
        320.0,
      ])
        HSLColor.fromAHSL(1, hue, 0.75, lightness).toColor(),
  ];

  late final TextEditingController _hex = TextEditingController(
    text: widget.color.value,
  );

  @override
  void dispose() {
    _hex.dispose();
    super.dispose();
  }

  void _pick(Color color) {
    final hex = colorHex(color);
    _hex.text = hex;
    widget.color.value = hex;
  }

  @override
  Widget build(BuildContext context) {
    final colors = PromptColors.of(context);
    return ValueListenableBuilder<String>(
      valueListenable: widget.color,
      builder: (context, hex, _) {
        final current = parseColorHex(hex) ?? const Color(0xff000000);
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 4,
              runSpacing: 4,
              children: [
                for (final swatch in _swatches)
                  GestureDetector(
                    onTap: () => _pick(swatch),
                    child: Container(
                      width: 28,
                      height: 28,
                      decoration: BoxDecoration(
                        color: swatch,
                        borderRadius: BorderRadius.circular(4),
                        border: Border.all(
                          color: swatch == current
                              ? colors.accent
                              : colors.line,
                          width: swatch == current ? 2 : 1,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    color: current,
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: colors.line),
                  ),
                ),
                const SizedBox(width: 12),
                SizedBox(
                  width: 140,
                  child: PromptTextField(
                    controller: _hex,
                    placeholder: '#rrggbb',
                    onChanged: (text) {
                      final parsed = parseColorHex(text);
                      if (parsed != null) widget.color.value = colorHex(parsed);
                    },
                  ),
                ),
              ],
            ),
          ],
        );
      },
    );
  }
}

// ---------------------------------------------------------------------------
// Date and time
// ---------------------------------------------------------------------------

const List<String> _monthNames = [
  'January',
  'February',
  'March',
  'April',
  'May',
  'June',
  'July',
  'August',
  'September',
  'October',
  'November',
  'December',
];

const List<String> _weekdayNames = ['Mo', 'Tu', 'We', 'Th', 'Fr', 'Sa', 'Su'];

/// What a page's `<input type=date>` and its kin are picked from. [picked]
/// always holds what is chosen so far, or null before there is any.
class DatePickerContent extends StatefulWidget {
  const DatePickerContent({
    super.key,
    required this.kind,
    required this.picked,
    this.minimum,
    this.maximum,
  });

  final HtmlDateKind kind;
  final ValueNotifier<DateTime?> picked;
  final DateTime? minimum;
  final DateTime? maximum;

  @override
  State<DatePickerContent> createState() => _DatePickerContentState();
}

class _DatePickerContentState extends State<DatePickerContent> {
  late int _year;
  late int _month;
  late final TextEditingController _hour;
  late final TextEditingController _minute;

  @override
  void initState() {
    super.initState();
    final start = widget.picked.value ?? DateTime.now().toUtc();
    _year = start.year;
    _month = start.month;
    final time = widget.picked.value;
    _hour = TextEditingController(
      text: (time?.hour ?? 0).toString().padLeft(2, '0'),
    );
    _minute = TextEditingController(
      text: (time?.minute ?? 0).toString().padLeft(2, '0'),
    );
  }

  @override
  void dispose() {
    _hour.dispose();
    _minute.dispose();
    super.dispose();
  }

  DateTime get _today {
    final now = DateTime.now();
    return DateTime.utc(now.year, now.month, now.day);
  }

  int _clamped(TextEditingController controller, int limit) {
    final value = int.tryParse(controller.text) ?? 0;
    return value.clamp(0, limit);
  }

  void _choose(DateTime day) {
    widget.picked.value = DateTime.utc(
      day.year,
      day.month,
      day.day,
      _clamped(_hour, 23),
      _clamped(_minute, 59),
    );
  }

  void _timeChanged() {
    final current = widget.picked.value ?? _today;
    _choose(current);
  }

  void _step(int months) {
    setState(() {
      final moved = DateTime.utc(_year, _month + months);
      _year = moved.year;
      _month = moved.month;
    });
  }

  bool _allowed(DateTime day) {
    final minimum = widget.minimum;
    final maximum = widget.maximum;
    final date = DateTime.utc(day.year, day.month, day.day);
    if (minimum != null &&
        date.isBefore(DateTime.utc(minimum.year, minimum.month, minimum.day))) {
      return false;
    }
    if (maximum != null &&
        date.isAfter(DateTime.utc(maximum.year, maximum.month, maximum.day))) {
      return false;
    }
    return true;
  }

  Widget _arrow(BuildContext context, String glyph, VoidCallback onTap) {
    final colors = PromptColors.of(context);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: SizedBox(
        width: 32,
        height: 28,
        child: Center(
          child: Text(
            glyph,
            style: _style(context, fontSize: 18, color: colors.text),
          ),
        ),
      ),
    );
  }

  Widget _cell(
    BuildContext context, {
    required String label,
    required bool selected,
    required bool today,
    required bool enabled,
    required VoidCallback onTap,
    double width = 34,
  }) {
    final colors = PromptColors.of(context);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: enabled ? onTap : null,
      child: Container(
        width: width,
        height: 30,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: selected ? colors.accent : null,
          borderRadius: BorderRadius.circular(6),
          border: today && !selected ? Border.all(color: colors.accent) : null,
        ),
        child: Text(
          label,
          style: _style(
            context,
            fontSize: 13,
            color: selected
                ? colors.onAccent
                : (enabled ? colors.text : colors.muted.withValues(alpha: 0.4)),
          ),
        ),
      ),
    );
  }

  Widget _calendar(BuildContext context) {
    final picked = widget.picked.value;
    final first = DateTime.utc(_year, _month);
    final offset = first.weekday - 1;
    final days = daysInMonth(_year, _month);
    final rows = ((offset + days) / 7).ceil();
    final pickedWeek = picked == null ? null : isoWeekOf(picked);

    bool isSelected(DateTime day) {
      if (picked == null) return false;
      if (widget.kind == HtmlDateKind.week) {
        final week = isoWeekOf(day);
        return week.year == pickedWeek!.year && week.week == pickedWeek.week;
      }
      return day.year == picked.year &&
          day.month == picked.month &&
          day.day == picked.day;
    }

    final colors = PromptColors.of(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            _arrow(context, '‹', () => _step(-1)),
            Text(
              '${_monthNames[_month - 1]} $_year',
              style: _style(
                context,
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: colors.text,
              ),
            ),
            _arrow(context, '›', () => _step(1)),
          ],
        ),
        const SizedBox(height: 6),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            for (final name in _weekdayNames)
              SizedBox(
                width: 34,
                child: Center(
                  child: Text(
                    name,
                    style: _style(context, fontSize: 11, color: colors.muted),
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: 2),
        for (var row = 0; row < rows; row++)
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              for (var column = 0; column < 7; column++)
                Builder(
                  builder: (context) {
                    final number = row * 7 + column - offset + 1;
                    if (number < 1 || number > days) {
                      return const SizedBox(width: 34, height: 30);
                    }
                    final day = DateTime.utc(_year, _month, number);
                    return _cell(
                      context,
                      label: '$number',
                      selected: isSelected(day),
                      today: day == _today,
                      enabled: _allowed(day),
                      onTap: () {
                        _choose(day);
                        setState(() {});
                      },
                    );
                  },
                ),
            ],
          ),
      ],
    );
  }

  Widget _months(BuildContext context) {
    final picked = widget.picked.value;
    final colors = PromptColors.of(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            _arrow(context, '‹', () => setState(() => _year--)),
            Text(
              '$_year',
              style: _style(
                context,
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: colors.text,
              ),
            ),
            _arrow(context, '›', () => setState(() => _year++)),
          ],
        ),
        const SizedBox(height: 6),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (var month = 1; month <= 12; month++)
              _cell(
                context,
                label: _monthNames[month - 1].substring(0, 3),
                width: 52,
                selected:
                    picked != null &&
                    picked.year == _year &&
                    picked.month == month,
                today: _today.year == _year && _today.month == month,
                enabled:
                    _allowed(DateTime.utc(_year, month)) ||
                    _allowed(
                      DateTime.utc(_year, month, daysInMonth(_year, month)),
                    ),
                onTap: () {
                  widget.picked.value = DateTime.utc(_year, month);
                  setState(() {});
                },
              ),
          ],
        ),
      ],
    );
  }

  Widget _time(BuildContext context) {
    final colors = PromptColors.of(context);
    Widget field(TextEditingController controller, int limit) => SizedBox(
      width: 64,
      child: PromptTextField(
        controller: controller,
        numeric: true,
        onChanged: (_) {
          _clamped(controller, limit);
          _timeChanged();
        },
      ),
    );
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        field(_hour, 23),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6),
          child: Text(
            ':',
            style: _style(context, fontSize: 16, color: colors.text),
          ),
        ),
        field(_minute, 59),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 7 * 34,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (widget.kind == HtmlDateKind.month)
            _months(context)
          else if (widget.kind.hasDate)
            _calendar(context),
          if (widget.kind.hasTime) ...[
            if (widget.kind.hasDate) const SizedBox(height: 12),
            Center(child: _time(context)),
          ],
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// The options of a <select>, where there is no menu to put them in
// ---------------------------------------------------------------------------

/// An option of a `<select>`, or a heading over some.
class SelectEntry {
  const SelectEntry.option({
    required this.id,
    required this.label,
    this.selected = false,
    this.disabled = false,
    this.indented = false,
  }) : isHeading = false;

  const SelectEntry.heading(this.label)
    : id = null,
      selected = false,
      disabled = true,
      indented = false,
      isHeading = true;

  final int? id;
  final String label;
  final bool selected;
  final bool disabled;
  final bool indented;
  final bool isHeading;

  /// The entries of the engine's JSON, groups opened into a heading and what is
  /// under it, and separators left out.
  static List<SelectEntry> allFrom(List<Object?> items) {
    final entries = <SelectEntry>[];
    void option(Map<String, Object?> json, {bool indented = false}) =>
        entries.add(
          SelectEntry.option(
            id: (json['id'] as num?)?.toInt(),
            label: json['label'] as String? ?? '',
            selected: json['selected'] as bool? ?? false,
            disabled: json['disabled'] as bool? ?? false,
            indented: indented,
          ),
        );
    for (final item in items) {
      final json = (item as Map).cast<String, Object?>();
      switch (json['type']) {
        case 'option':
          option(json);
        case 'group':
          entries.add(SelectEntry.heading(json['label'] as String? ?? ''));
          for (final child in json['items'] as List? ?? const []) {
            option((child as Map).cast<String, Object?>(), indented: true);
          }
      }
    }
    return entries;
  }
}

/// The options as rows to touch, for a sheet.
class SelectOptionList extends StatelessWidget {
  const SelectOptionList({
    super.key,
    required this.entries,
    required this.onChosen,
  });

  final List<SelectEntry> entries;
  final ValueChanged<int> onChosen;

  @override
  Widget build(BuildContext context) {
    final colors = PromptColors.of(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final entry in entries)
          if (entry.isHeading)
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 12, 18, 4),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  entry.label,
                  style: _style(
                    context,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: colors.muted,
                  ),
                ),
              ),
            )
          else
            InkWell(
              onTap: entry.disabled || entry.id == null
                  ? null
                  : () => onChosen(entry.id!),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 48),
                child: Padding(
                  padding: EdgeInsets.fromLTRB(
                    entry.indented ? 34 : 18,
                    8,
                    18,
                    8,
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          entry.label,
                          style: _style(
                            context,
                            fontSize: 16,
                            color: entry.disabled
                                ? colors.muted.withValues(alpha: 0.5)
                                : colors.text,
                          ),
                        ),
                      ),
                      if (entry.selected)
                        Icon(Icons.check, size: 20, color: colors.accent),
                    ],
                  ),
                ),
              ),
            ),
      ],
    );
  }
}
