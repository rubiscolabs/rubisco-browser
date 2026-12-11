import 'dart:io';

import 'package:flutter/painting.dart';

/// Whether the app shows its phone interface: one window, drawn with the
/// widgets under `features/mobile` rather than the desktop's.
bool get usesMobileInterface =>
    Platform.isAndroid || Platform.isIOS || isLinuxPhone;

/// Whether this is a Linux phone: Rubisco OS's phone session runs every app
/// full screen, with a touchscreen and an on-screen keyboard, and says so in
/// the environment it starts them with.
bool get isLinuxPhone => _isLinuxPhone;

final bool _isLinuxPhone =
    Platform.isLinux &&
    Platform.environment['RUBISCO_FORM_FACTOR']?.toLowerCase() == 'mobile';

/// What a Linux phone's hardware covers of the screen (the 6T's notch, rounded
/// corners), in physical pixels, which content keeps clear of. Linux has no
/// way to ask, so the session says, as `RBC_SAFE_AREA=top,right,bottom,left`.
/// The app is drawn under the status bar (its .desktop entry asks for that
/// with `X-Rubisco-EdgeToEdge=true`), as on Android, and pads itself.
final EdgeInsets linuxPhoneSafeArea = _parseSafeArea(
  isLinuxPhone ? Platform.environment['RBC_SAFE_AREA'] : null,
);

EdgeInsets _parseSafeArea(String? value) {
  if (value == null || value.trim().isEmpty) return EdgeInsets.zero;
  final sides = [
    for (final side in value.split(',')) double.tryParse(side.trim()) ?? 0,
  ];
  while (sides.length < 4) {
    sides.add(0);
  }
  return EdgeInsets.fromLTRB(sides[3], sides[0], sides[1], sides[2]);
}
