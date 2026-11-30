import 'package:flutter/foundation.dart';

/// Asks for the keyboard to go to the address bar, as Command+L does. Whatever
/// shows the address of the tab asked about listens.
class AddressFocusRequests extends ChangeNotifier {
  AddressFocusRequests._();

  static final AddressFocusRequests instance = AddressFocusRequests._();

  int? _viewId;

  /// The tab last asked about.
  int? get viewId => _viewId;

  void request(int viewId) {
    _viewId = viewId;
    notifyListeners();
  }
}
