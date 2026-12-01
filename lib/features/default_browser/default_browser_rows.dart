import 'package:flutter/widgets.dart';
import 'package:material_ui/material_ui.dart' show Icons;
import 'package:rubisco_browser/features/default_browser/default_browser.dart';
import 'package:rubisco_browser/features/mobile/settings/settings_widgets.dart';

/// Says whether the system opens web addresses with this app, and asks it to
/// on a tap, in the phone's settings.
class MobileDefaultBrowserRow extends StatefulWidget {
  const MobileDefaultBrowserRow({super.key});

  @override
  State<MobileDefaultBrowserRow> createState() =>
      _MobileDefaultBrowserRowState();
}

class _MobileDefaultBrowserRowState extends State<MobileDefaultBrowserRow>
    with WidgetsBindingObserver {
  bool? _isDefault;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _refresh();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  // The user may have changed it in the system's settings and come back.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _refresh();
  }

  Future<void> _refresh() async {
    final isDefault = await DefaultBrowser.isDefault();
    if (mounted) setState(() => _isDefault = isDefault);
  }

  Future<void> _ask() async {
    await DefaultBrowser.request();
    await _refresh();
  }

  @override
  Widget build(BuildContext context) => SettingsRow(
    icon: Icons.open_in_browser,
    title: 'Default browser',
    subtitle: switch (_isDefault) {
      true => 'Rubisco opens the links of other apps',
      false => 'Make Rubisco open the links of other apps',
      null => null,
    },
    onTap: _isDefault == true ? null : _ask,
  );
}
