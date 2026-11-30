/// Keeps a platform keyboard's copy of a page's text field matched to the field.
///
/// A keyboard decides what to capitalize, correct and suggest from the text
/// around the cursor, so it has to be given that text. This holds what the
/// keyboard has, turns each change the keyboard makes into edits of the page,
/// and says when the page has since changed by itself.
///
/// This knows nothing of the engine or of Flutter.
library;

/// What the engine says is around the cursor of the focused field.
class PageTextReport {
  const PageTextReport({
    this.before = '',
    this.after = '',
    this.selectionOffset = 0,
  });

  /// The text just before the cursor, and just after it. A long field is only
  /// reported as far as [reportedLength] each way.
  final String before;
  final String after;

  /// Where the other end of the selection is, from the cursor. 0 where nothing
  /// is selected.
  final int selectionOffset;

  /// How much of a field the engine reports each way, in UTF-16 units.
  static const int reportedLength = 1024;
}

/// What a keyboard holds. Offsets are in UTF-16 units, and [composingStart] is
/// -1 where it is composing nothing.
class KeyboardValue {
  const KeyboardValue({
    required this.text,
    required this.base,
    required this.extent,
    this.composingStart = -1,
    this.composingEnd = -1,
  });

  final String text;
  final int base;
  final int extent;
  final int composingStart;
  final int composingEnd;

  bool get isComposing => composingStart >= 0 && composingEnd > composingStart;
}

/// A stretch of the keyboard's text, [start] to [end], becoming [replacement].
class TextChange {
  const TextChange(this.start, this.end, this.replacement);

  /// The change that makes [from] into [to], where a keyboard does not say.
  static TextChange? between(String from, String to) {
    if (from == to) return null;
    var prefix = 0;
    while (prefix < from.length &&
        prefix < to.length &&
        from.codeUnitAt(prefix) == to.codeUnitAt(prefix)) {
      prefix++;
    }
    var suffix = 0;
    while (suffix < from.length - prefix &&
        suffix < to.length - prefix &&
        from.codeUnitAt(from.length - 1 - suffix) ==
            to.codeUnitAt(to.length - 1 - suffix)) {
      suffix++;
    }
    return TextChange(
      prefix,
      from.length - suffix,
      to.substring(prefix, to.length - suffix),
    );
  }

  final int start;
  final int end;
  final String replacement;
}

/// Something to do to the page.
sealed class PageEdit {
  const PageEdit();
}

/// Types [text] over the stretch [length] long that begins [start] from the
/// cursor. With both 0 it goes in place of the composition or the selection, or
/// else at the cursor.
class CommitText extends PageEdit {
  const CommitText(this.text, [this.start = 0, this.length = 0]);
  final String text;
  final int start;
  final int length;

  @override
  String toString() => 'CommitText(${_quoted(text)}, $start, $length)';
}

/// Shows [text] as what is being composed, in place of what was before.
class MarkText extends PageEdit {
  const MarkText(this.text);
  final String text;

  @override
  String toString() => 'MarkText(${_quoted(text)})';
}

/// Ends the composition, leaving its text in place.
class UnmarkText extends PageEdit {
  const UnmarkText();

  @override
  String toString() => 'UnmarkText()';
}

/// Moves the selection to offsets from the cursor.
class MoveSelection extends PageEdit {
  const MoveSelection(this.anchor, this.focus);
  final int anchor;
  final int focus;

  @override
  String toString() => 'MoveSelection($anchor, $focus)';
}

/// A key that the page is to be given as a key: pages act on these themselves.
enum EditingKey { backspace, delete, enter }

class PressKey extends PageEdit {
  const PressKey(this.key);
  final EditingKey key;

  @override
  String toString() => 'PressKey(${key.name})';
}

String _quoted(String text) => '"${text.replaceAll('\n', r'\n')}"';

class KeyboardMirror {
  KeyboardMirror(PageTextReport report) {
    _adopt(report);
  }

  /// Stands before the cursor where the field has nothing there.
  ///
  /// A keyboard says nothing of a backspace where it sees nothing to delete,
  /// and a page may well act on one there, as one that joins two paragraphs
  /// does. So there is always something to delete. It is a new line because a
  /// keyboard takes what follows one for the start of a sentence, which is what
  /// the start of a field is.
  static const String lineStart = '\n';

  late KeyboardValue _value;
  bool _hasLineStart = false;

  // The stretch of the keyboard's text that the page shows as composed.
  ({int start, int end})? _marked;

  KeyboardValue get value => _value;

  int get _first => _hasLineStart ? lineStart.length : 0;

  void _adopt(PageTextReport report) {
    _hasLineStart = report.before.isEmpty;
    _marked = null;
    final text =
        '${_hasLineStart ? lineStart : ''}${report.before}'
        '${report.after}';
    final extent = _first + report.before.length;
    _value = KeyboardValue(
      text: text,
      base: (extent + report.selectionOffset).clamp(_first, text.length),
      extent: extent,
    );
  }

  /// Whether the page holds what the keyboard does.
  bool matches(PageTextReport report) {
    final text = _value.text.substring(_first);
    final cursor = (_value.extent - _first).clamp(0, text.length);
    final before = text.substring(0, cursor);
    final after = text.substring(cursor);

    // Of a long field only what is near the cursor is reported, cut to length.
    bool same(String ours, String theirs, bool Function(String) holds) =>
        ours == theirs ||
        (theirs.length >= PageTextReport.reportedLength - 1 && holds(theirs));

    return same(before, report.before, before.endsWith) &&
        same(after, report.after, after.startsWith) &&
        report.selectionOffset == _value.base - _value.extent;
  }

  /// Takes what the page holds, where it differs from what the keyboard does:
  /// the page changed by itself. Returns whether the keyboard is to be told,
  /// and what the page is to be told first.
  ({bool changed, List<PageEdit> edits}) reconcile(PageTextReport report) {
    if (matches(report)) return (changed: false, edits: const []);
    final wasMarked = _marked != null;
    _adopt(report);
    return (changed: true, edits: [if (wasMarked) const UnmarkText()]);
  }

  /// Takes a change the keyboard made, [next] being what it holds now, and
  /// returns what to do to the page to match.
  List<PageEdit> apply(TextChange? change, KeyboardValue next) {
    final edits = <PageEdit>[];
    // Where the page's selection is once the edits so far are made.
    var anchor = _value.base;
    var cursor = _value.extent;

    void movedTo(int offset) {
      anchor = offset;
      cursor = offset;
    }

    // Types over [start] to [end], wherever the selection is.
    void type(int start, int end, String text) {
      if (start == _min(anchor, cursor) && end == _max(anchor, cursor)) {
        edits.add(CommitText(text));
      } else {
        edits.add(CommitText(text, start - cursor, end - start));
      }
      movedTo(start + text.length);
    }

    void unmark() {
      if (_marked == null) return;
      edits.add(const UnmarkText());
      _marked = null;
    }

    void plain(TextChange change) {
      var start = change.start;
      var end = change.end;
      final text = change.replacement;

      if (start < _first) {
        if (text.isEmpty) {
          // Deleting back past the start of what the page has.
          if (end > _first) {
            type(_first, end, '');
          } else {
            edits.add(const PressKey(EditingKey.backspace));
            movedTo(_first);
          }
          return;
        }
        start = _first;
        end = _max(end, _first);
      }

      final selected = anchor != cursor;
      final isSelection =
          start == _min(anchor, cursor) && end == _max(anchor, cursor);

      if (text == '\n' && isSelection) {
        edits.add(const PressKey(EditingKey.enter));
        movedTo(start + 1);
      } else if (text.isEmpty && selected && isSelection) {
        edits.add(const PressKey(EditingKey.backspace));
        movedTo(start);
      } else if (text.isEmpty &&
          !selected &&
          end == cursor &&
          _isOneCharacter(_value.text, start, end)) {
        edits.add(const PressKey(EditingKey.backspace));
        movedTo(start);
      } else if (text.isEmpty &&
          !selected &&
          start == cursor &&
          _isOneCharacter(_value.text, start, end)) {
        edits.add(const PressKey(EditingKey.delete));
        movedTo(start);
      } else {
        type(start, end, text);
      }
    }

    if (change == null) {
      if (!next.isComposing) unmark();
    } else if (next.isComposing) {
      final grown = change.replacement.length - (change.end - change.start);
      final composed = next.text.substring(
        next.composingStart,
        next.composingEnd,
      );
      final marked = _marked;
      if (marked != null &&
          change.start >= marked.start &&
          change.end <= marked.end &&
          next.composingStart == marked.start &&
          next.composingEnd == marked.end + grown) {
        edits.add(MarkText(composed));
        _marked = (start: next.composingStart, end: next.composingEnd);
        movedTo(next.composingEnd);
      } else {
        unmark();
        // The stretch of the old text that is now being composed. It is empty
        // for a new word, and a whole word where a keyboard goes back into one.
        final start = next.composingStart;
        final end = next.composingEnd - grown;
        if (start >= _first &&
            change.start >= start &&
            change.end <= end &&
            end >= start &&
            end <= _value.text.length) {
          final overSelection =
              start == _min(anchor, cursor) && end == _max(anchor, cursor);
          final replacesSelection =
              change.start == start &&
              change.start == _min(anchor, cursor) &&
              change.end == _max(anchor, cursor);
          if (end > start) {
            if (!overSelection) type(start, end, '');
          } else if (!replacesSelection &&
              (anchor != start || cursor != start)) {
            edits.add(MoveSelection(start - cursor, start - cursor));
            movedTo(start);
          }
          edits.add(MarkText(composed));
          _marked = (start: next.composingStart, end: next.composingEnd);
          movedTo(next.composingEnd);
        } else {
          plain(change);
        }
      }
    } else {
      final marked = _marked;
      if (marked != null &&
          change.start >= marked.start &&
          change.end <= marked.end) {
        // The composition is finished, perhaps as something else.
        final text =
            _value.text.substring(marked.start, change.start) +
            change.replacement +
            _value.text.substring(change.end, marked.end);
        edits.add(CommitText(text));
        _marked = null;
        movedTo(marked.start + text.length);
      } else {
        unmark();
        plain(change);
      }
    }

    // A keyboard also moves the cursor, as by sliding over its space bar.
    if (_marked == null) {
      final nextBase = _max(next.base, _first);
      final nextExtent = _max(next.extent, _first);
      if (nextBase != anchor || nextExtent != cursor) {
        edits.add(MoveSelection(nextBase - cursor, nextExtent - cursor));
      }
    }

    _value = next;
    // What was deleted may have taken the line start with it.
    if (_hasLineStart && !next.text.startsWith(lineStart)) {
      _hasLineStart = false;
    }
    return edits;
  }

  /// Whether the keyboard is left with nothing to delete, so that it has to be
  /// given [lineStart] again.
  bool get lostLineStart => !_hasLineStart && _value.extent == 0;

  /// Puts [lineStart] back before the cursor.
  void restoreLineStart() {
    if (!lostLineStart) return;
    _hasLineStart = true;
    _value = KeyboardValue(
      text: '$lineStart${_value.text}',
      base: _value.base + lineStart.length,
      extent: _value.extent + lineStart.length,
    );
  }

  static bool _isOneCharacter(String text, int start, int end) {
    if (end - start == 1) return true;
    if (end - start != 2 || end > text.length) return false;
    final first = text.codeUnitAt(start);
    return first >= 0xD800 && first <= 0xDBFF;
  }

  static int _min(int a, int b) => a < b ? a : b;
  static int _max(int a, int b) => a > b ? a : b;
}
