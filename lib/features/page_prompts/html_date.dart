/// The dates and times that HTML's `<input>` types read and write as text,
/// which are the same on every platform whatever the user's own formats are.
///
/// Everything is in UTC here only so that no time zone or daylight saving gets
/// in the way of counting days: these are calendar dates, not moments.
library;

/// What an `<input>` of a type that takes a date or a time takes.
enum HtmlDateKind {
  date,
  month,
  week,
  time,
  datetimeLocal;

  static HtmlDateKind? of(String inputType) => switch (inputType) {
    'date' => date,
    'month' => month,
    'week' => week,
    'time' => time,
    'datetime-local' => datetimeLocal,
    _ => null,
  };

  bool get hasDate => this != time;
  bool get hasTime => this == time || this == datetimeLocal;
}

String _pad(int number, [int width = 2]) =>
    number.toString().padLeft(width, '0');

/// The Monday that begins ISO week [week] of [year].
DateTime mondayOfIsoWeek(int year, int week) {
  final january4 = DateTime.utc(year, 1, 4);
  final firstMonday = january4.subtract(Duration(days: january4.weekday - 1));
  return firstMonday.add(Duration(days: (week - 1) * 7));
}

/// The ISO week [date] is in, and the year that week belongs to, which is not
/// always the date's own.
({int year, int week}) isoWeekOf(DateTime date) {
  final day = DateTime.utc(date.year, date.month, date.day);
  final thursday = day.add(Duration(days: 4 - day.weekday));
  final week =
      thursday.difference(DateTime.utc(thursday.year, 1, 1)).inDays ~/ 7 + 1;
  return (year: thursday.year, week: week);
}

/// How many days [month] of [year] has.
int daysInMonth(int year, int month) => DateTime.utc(year, month + 1, 0).day;

/// Reads [text] as a value of [kind], or null where it is not one. Where the
/// kind has no date the date is 1970-01-01, and where it has no time the time
/// is midnight.
DateTime? parseHtmlDate(HtmlDateKind kind, String text) {
  final value = text.trim();
  DateTime? date(String part) {
    final match = RegExp(r'^(\d{4,})-(\d{2})-(\d{2})$').firstMatch(part);
    if (match == null) return null;
    final year = int.parse(match[1]!);
    final month = int.parse(match[2]!);
    final day = int.parse(match[3]!);
    if (month < 1 || month > 12 || day < 1 || day > daysInMonth(year, month)) {
      return null;
    }
    return DateTime.utc(year, month, day);
  }

  ({int hour, int minute})? time(String part) {
    final match = RegExp(
      r'^(\d{2}):(\d{2})(?::\d{2}(?:\.\d{1,3})?)?$',
    ).firstMatch(part);
    if (match == null) return null;
    final hour = int.parse(match[1]!);
    final minute = int.parse(match[2]!);
    if (hour > 23 || minute > 59) return null;
    return (hour: hour, minute: minute);
  }

  switch (kind) {
    case HtmlDateKind.date:
      return date(value);
    case HtmlDateKind.month:
      final match = RegExp(r'^(\d{4,})-(\d{2})$').firstMatch(value);
      if (match == null) return null;
      final month = int.parse(match[2]!);
      return month < 1 || month > 12
          ? null
          : DateTime.utc(int.parse(match[1]!), month);
    case HtmlDateKind.week:
      final match = RegExp(r'^(\d{4,})-W(\d{2})$').firstMatch(value);
      if (match == null) return null;
      final year = int.parse(match[1]!);
      final week = int.parse(match[2]!);
      // A year has 52 weeks, or 53 where its last Thursday is in week 53.
      final weeks = isoWeekOf(DateTime.utc(year, 12, 28)).week;
      return week < 1 || week > weeks ? null : mondayOfIsoWeek(year, week);
    case HtmlDateKind.time:
      final parsed = time(value);
      return parsed == null
          ? null
          : DateTime.utc(1970, 1, 1, parsed.hour, parsed.minute);
    case HtmlDateKind.datetimeLocal:
      final parts = value.split(RegExp('[T ]'));
      if (parts.length != 2) return null;
      final day = date(parts[0]);
      final clock = time(parts[1]);
      if (day == null || clock == null) return null;
      return DateTime.utc(
        day.year,
        day.month,
        day.day,
        clock.hour,
        clock.minute,
      );
  }
}

/// The text of [value] as a value of [kind].
String formatHtmlDate(HtmlDateKind kind, DateTime value) {
  final day = '${_pad(value.year, 4)}-${_pad(value.month)}-${_pad(value.day)}';
  final clock = '${_pad(value.hour)}:${_pad(value.minute)}';
  switch (kind) {
    case HtmlDateKind.date:
      return day;
    case HtmlDateKind.month:
      return '${_pad(value.year, 4)}-${_pad(value.month)}';
    case HtmlDateKind.week:
      final week = isoWeekOf(value);
      return '${_pad(week.year, 4)}-W${_pad(week.week)}';
    case HtmlDateKind.time:
      return clock;
    case HtmlDateKind.datetimeLocal:
      return '${day}T$clock';
  }
}
