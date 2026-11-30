import 'dart:convert';
import 'dart:io';

import 'package:bird_core/bird_core.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:ladybird/ladybird.dart';

/// Whether every page has its frame statistics drawn over it. It is kept in the
/// engine's profile, and is for looking into the browser itself.
class FrameStatisticsSetting extends Notifier<bool> {
  File? _file;

  @override
  bool build() {
    // The engine is up by now: it started with the first tab.
    final tabs = ref.read(browserTabControllerProvider);
    final directory = tabs.isEmpty
        ? null
        : tabs.first.getProfileConfigDirectory();
    var shown = false;
    if (directory != null) {
      final file = _file = File('$directory/DeveloperUI.json');
      try {
        if (file.existsSync()) {
          final json = jsonDecode(file.readAsStringSync());
          shown = json is Map && json['frameStatistics'] == true;
        }
      } on FormatException catch (error) {
        debugPrint('Unable to parse the developer settings: $error');
      } on FileSystemException catch (error) {
        debugPrint('Unable to read the developer settings: $error');
      }
    }
    LadybirdView.showFrameStatistics.value = shown;
    return shown;
  }

  void change(bool shown) {
    state = shown;
    LadybirdView.showFrameStatistics.value = shown;
    final file = _file;
    if (file == null) return;
    try {
      file.parent.createSync(recursive: true);
      final temporary = File(
        '${file.path}.tmp',
      )..writeAsStringSync(jsonEncode({'frameStatistics': shown}), flush: true);
      temporary.renameSync(file.path);
    } on FileSystemException catch (error) {
      debugPrint('Unable to save the developer settings: $error');
    }
  }
}

final frameStatisticsProvider = NotifierProvider<FrameStatisticsSetting, bool>(
  FrameStatisticsSetting.new,
);
