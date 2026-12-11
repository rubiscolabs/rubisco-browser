import 'dart:async';
import 'dart:io' show Platform;
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:ladybird/ladybird.dart';

import '../native_momentum.dart';
import 'keyboard_mirror.dart';
import 'keys.dart';
import 'page_crash_screen.dart';
import 'page_field.dart';
import 'touch_arbiter.dart';

class LadybirdView extends StatefulWidget {
  final LadybirdController controller;

  /// Supplies the frame a view last presented, if the host keeps such a store
  /// (FlutterBird answers this from its HistoryBitmapCache). Called once per
  /// mount, before the first build.
  ///
  /// libbird has no frame store of its own: a texture only ever holds whatever
  /// the engine last presented for its view. Creating one is an async platform
  /// call, and the engine's surface only matches this view's box once the
  /// engine has presented a frame at that size -- a tab that was hidden across
  /// a window resize has not. Until either holds, that texture would paint
  /// nothing and reveal the window behind it, so the returned frame is drawn
  /// over it: the tab shows the page it last presented instead of the
  /// background while its own view catches up.
  ///
  /// Ownership passes to the view, which disposes the image with the widget;
  /// return a fresh handle (e.g. `ui.Image.clone()`), not one still shared
  /// with a cache.
  static ui.Image? Function(int viewId)? lastFrameProvider;

  /// Whether the page takes keyboard focus when the view first appears. Asking
  /// for focus in a window that does not have it would make that window the key
  /// one, so a view in a background window should not.
  final bool autofocus;

  /// Whether the app's interface around a view is light or dark, for what the
  /// view draws itself, such as its crash screen. The system's setting decides
  /// where the app does not say.
  static Brightness Function(BuildContext context)? interfaceBrightnessProvider;

  /// Whether every view draws its frame statistics over its page, where the
  /// platform counts them.
  static final ValueNotifier<bool> showFrameStatistics = ValueNotifier(false);

  /// Says which keys are the browser's alone, as the one that opens a tab is: a
  /// page never hears of these. Every other key goes to the page first, and
  /// comes back on [LadybirdController.unhandledKeys] if the page leaves it.
  static bool Function(KeyEvent event)? isReservedKey;

  const LadybirdView({
    super.key,
    required this.controller,
    this.autofocus = true,
  });

  @override
  State<LadybirdView> createState() => _LadybirdViewState();
}

class _LadybirdViewState extends State<LadybirdView>
    with
        SingleTickerProviderStateMixin,
        WidgetsBindingObserver,
        TextInputClient,
        DeltaTextInputClient {
  int? _textureId;
  // Where a texture is a canvas of a fixed size (see
  // LadybirdController.usesFixedCanvasTextures), its size in physical pixels, and
  // whether a larger one is being made. Null where a texture follows the page.
  Size? _canvasPhysicalSize;
  bool _replacingTexture = false;
  // The frame this view last presented, held for as long as the live texture
  // cannot be trusted to fill the box (see LadybirdView.lastFrameProvider) and
  // disposed with the widget.
  ui.Image? _previousFrame;
  // The stand-in is drawn only while the texture does not exist yet; once it
  // does, the engine's own frame (even a stale-sized one) is what is shown.
  final FocusNode _focusNode = FocusNode();
  TextInputConnection? _textInputConnection;

  // What the keyboard holds, kept matched to the focused field.
  KeyboardMirror? _keyboard;

  // Waits for the engine's reports to settle before taking one that differs
  // from what the keyboard holds: reports lag behind what is typed.
  Timer? _keyboardReconciliation;
  static const Duration _reportsSettleIn = Duration(milliseconds: 150);
  Timer? _frameDiagnosticsTimer;
  bool _frameDiagnosticsPollInFlight = false;
  final ValueNotifier<_FrameDiagnosticsSnapshot?> _frameDiagnosticsNotifier =
      ValueNotifier(null);
  _RawFrameDiagnostics? _lastFrameDiagnosticsRaw;

  double _accumulatedWheelX = 0;
  double _accumulatedWheelY = 0;
  Ticker? _momentumTicker;

  // Flutter draws a frame only when asked, and a page's new image asks only
  // once it has arrived. Android's frames reach the texture just before the
  // next refresh, close enough that about 2% of refreshes go by with no frame
  // drawn and the one after shows two steps of scroll at once. While a finger
  // is scrolling or a fling runs, a ticker that does nothing keeps a frame
  // drawn at every refresh.
  Ticker? _frameKeeper;

  void _keepFramesFlowing() {
    if (defaultTargetPlatform != TargetPlatform.android) return;
    _frameKeeper ??= createTicker((_) {
      if (!_touchPanning && !_compositorFlingIsRunning) _frameKeeper?.stop();
    });
    if (!_frameKeeper!.isActive) _frameKeeper!.start();
  }

  // Fingers: who each gesture belongs to, where each finger was last, and how
  // long the page may still take to say whether it keeps one.
  TouchArbiter _touch = TouchArbiter();
  final Map<int, PointerEvent> _fingers = {};
  Timer? _touchAnswerTimer;
  static const Duration _touchAnswerPatience = Duration(milliseconds: 150);
  Offset _lastPointerPos = Offset.zero;
  VelocityTracker? _panZoomVelocityTracker;

  // Set from a trackpad gesture's first step until its momentum is over, with
  // where its last step was, in the page's pixels.
  bool _trackpadScrolling = false;

  // On macOS a trackpad's momentum is the system's own, passed on by the plugin
  // (see NativeMomentum), and not made here. The fingers are on the pad between
  // a pan's start and its end; the glide is under way once the first step of it
  // has come; and if none comes soon after the lift, there is none.
  StreamSubscription<NativeMomentumEvent>? _nativeMomentumEvents;
  Timer? _nativeMomentumWait;
  bool _panZoomActive = false;

  // LADYBIRD_MOMENTUM_LOG=1 prints what the fingers' lift and the system's
  // momentum are, to fit a curve of Dart's own to (see MacMomentumSimulation).
  static final bool _logMomentum =
      !kIsWeb && Platform.environment['LADYBIRD_MOMENTUM_LOG'] == '1';
  bool _nativeMomentumRunning = false;
  Offset _trackpadScrollPosition = Offset.zero;

  // Platform-native scrolling physics trackers
  Simulation? _simulationX;
  Simulation? _simulationY;
  double _lastSimX = 0;
  double _lastSimY = 0;

  bool get _showFrameDiagnostics => LadybirdView.showFrameStatistics.value;

  void _onFrameStatisticsToggled() {
    if (!mounted) return;
    setState(() {});
    // Stops the polling where they are no longer wanted.
    _startFrameDiagnosticsIfNeeded();
  }

  void _onNativeResize() {
    if (!mounted) return;
    setState(() {});
  }

  void _onLoadingStateChanged() {
    if (!mounted) return;
    if (widget.controller.isLoadingNotifier.value) {
      LadybirdAutofill.instance.pageLeft(widget.controller);
      // A real navigation just started loading a new document -- close the
      // soft keyboard now rather than waiting for the engine to report the
      // old focused element as gone. SPA route changes via the History API
      // don't flip isLoadingNotifier (no document is actually reloaded), so
      // a persistently-focused search field across client-side routes is
      // left alone; only genuine navigations (typed URL, submitted search,
      // clicked link, reload) dismiss the keyboard.
      _detachTextInputConnection();
    }
  }

  void _attachControllerListeners(LadybirdController controller) {
    controller.addResizeListener(_onNativeResize);
    controller.isLoadingNotifier.addListener(_onLoadingStateChanged);
    controller.mouseCursorNotifier.addListener(_onCursorChanged);
    controller.inputCaretRectNotifier.addListener(_onInputCaretRectChanged);
    controller.inputStateNotifier.addListener(_onFieldReported);
    controller.pointerLockNotifier.addListener(_onPointerLockChanged);
  }

  void _detachControllerListeners(LadybirdController controller) {
    controller.pointerLockNotifier.removeListener(_onPointerLockChanged);
    // A view that goes, or moves to another page, takes no mouse with it.
    _releasePointer(controller);
    controller.inputStateNotifier.removeListener(_onFieldReported);
    controller.inputCaretRectNotifier.removeListener(_onInputCaretRectChanged);
    controller.mouseCursorNotifier.removeListener(_onCursorChanged);
    controller.isLoadingNotifier.removeListener(_onLoadingStateChanged);
    controller.removeResizeListener(_onNativeResize);
  }

  // Only a page that is being used keeps the mouse.
  void _onPointerLockChanged() {
    if (!mounted) return;
    final controller = widget.controller;
    if (!controller.pointerLockNotifier.value) {
      LadybirdPointerLock.instance.release(controller);
    } else if (_focusNode.hasFocus && _appOnScreen && _tickersEnabled) {
      unawaited(
        LadybirdPointerLock.instance.capture(
          controller,
          MediaQuery.devicePixelRatioOf(context),
        ),
      );
    } else {
      controller.exitPointerLock();
    }
  }

  void _releasePointer(LadybirdController controller) {
    if (!controller.pointerLockNotifier.value) return;
    LadybirdPointerLock.instance.release(controller);
    controller.exitPointerLock();
  }

  void _onCursorChanged() {
    if (mounted) {
      setState(() {});
    }
  }

  // Attaches/detaches (and shows/hides) a platform soft-keyboard connection
  // in lockstep with whether ladybird reports an editable element as focused
  // -- see LadybirdController.inputCaretRectNotifier and
  // Web::PageClient::page_did_change_focused_editable_element on the engine
  // side, which is what drives this notifier.
  void _onInputCaretRectChanged() {
    if (!mounted) return;

    final rect = widget.controller.inputCaretRectNotifier.value;
    if (rect == null) {
      _detachTextInputConnection();
      return;
    }

    // The engine reports a focused editable element any time the page
    // focuses one -- including a page autofocusing an <input> the moment
    // it finishes loading (e.g. a search engine's homepage in a new tab).
    // Don't let that steal the platform text input connection away from
    // some other widget (like the omnibox) that currently holds Flutter
    // focus: only attach here if the webview itself is focused. When the
    // user actually taps into the page, _onTouchTapUp already requests
    // focus and reattaches explicitly.
    if (!_focusNode.hasFocus) return;

    _ensureTextInputConnectionAttached();

    final density = MediaQuery.devicePixelRatioOf(context);
    _textInputConnection?.setCaretRect(
      Rect.fromLTWH(
        rect.left / density,
        rect.top / density,
        rect.width / density,
        rect.height / density,
      ),
    );
  }

  // The field the keyboard is set up for.
  PageField _pageField = PageField.unknown;

  void _ensureTextInputConnectionAttached() {
    final json = widget.controller.focusedFieldJson();
    final field = PageField.parse(json);
    // A field that cannot be typed into, or that has keys of its own, gets no
    // keyboard.
    if (!field.editable || field.keyboard == FieldKeyboard.none) {
      _detachTextInputConnection();
      return;
    }

    if (_textInputConnection != null &&
        _textInputConnection!.attached &&
        field == _pageField) {
      _textInputConnection!.show();
      return;
    }

    // A keyboard is told what it is typing into when it is connected, so
    // another field takes another connection, which starts it afresh.
    _pageField = field;
    _keyboardReconciliation?.cancel();
    _keyboard = KeyboardMirror(_reportedFieldText());
    _textInputConnection = TextInput.attach(
      this,
      _keyboardFor(field, View.of(context).viewId),
    );
    _textInputConnection!.setEditingState(_editingValue(_keyboard!.value));
    _textInputConnection!.show();
    _reportAutofill();
  }

  PageTextReport _reportedFieldText() {
    final text = widget.controller.focusedFieldText();
    return PageTextReport(
      before: text.before,
      after: text.after,
      selectionOffset: text.selectionOffset,
    );
  }

  static TextEditingValue _editingValue(KeyboardValue value) =>
      TextEditingValue(
        text: value.text,
        selection: TextSelection(
          baseOffset: value.base,
          extentOffset: value.extent,
        ),
        composing: value.isComposing
            ? TextRange(start: value.composingStart, end: value.composingEnd)
            : TextRange.empty,
      );

  // The engine said something of the focused field.
  void _onFieldReported() {
    if (!mounted) return;
    _reportAutofill();
    final keyboard = _keyboard;
    if (keyboard == null || _textInputConnection == null) return;

    // The focus may have moved to another field without the caret moving.
    final field = PageField.parse(widget.controller.focusedFieldJson());
    if (field.id != null && field != _pageField) {
      _ensureTextInputConnectionAttached();
      return;
    }

    _keyboardReconciliation?.cancel();
    if (keyboard.matches(_reportedFieldText())) return;
    _keyboardReconciliation = Timer(_reportsSettleIn, _reconcileKeyboard);
  }

  // The page changed the field by itself: the keyboard is told what it holds.
  void _reconcileKeyboard() {
    final keyboard = _keyboard;
    if (!mounted || keyboard == null) return;
    final outcome = keyboard.reconcile(_reportedFieldText());
    if (!outcome.changed) return;
    outcome.edits.forEach(_editPage);
    _textInputConnection?.setEditingState(_editingValue(keyboard.value));
  }

  void _editPage(PageEdit edit) {
    final controller = widget.controller;
    switch (edit) {
      case CommitText(:final text, :final start, :final length):
        if (start == 0 && length == 0) {
          controller.commitTextFromInputMethod(text);
        } else {
          controller.commitTextReplacing(text, start, length);
        }
      case MarkText(:final text):
        controller.setMarkedTextFromInputMethod(text);
      case UnmarkText():
        controller.unmarkTextFromInputMethod();
      case MoveSelection(:final anchor, :final focus):
        controller.setSelectionFromInputMethod(anchor, focus);
      // As keys, since pages have their own uses for these.
      case PressKey(:final key):
        switch (key) {
          case EditingKey.backspace:
            _pressKey(LogicalKeyboardKey.backspace, 0);
          case EditingKey.delete:
            _pressKey(LogicalKeyboardKey.delete, 0);
          case EditingKey.enter:
            _pressKey(LogicalKeyboardKey.enter, 0x0D);
        }
    }
  }

  // NB: Suggestions are never turned off for what is not a password. Android's
  //     way of turning them off, as Flutter does it, is to call the field a
  //     visible password, which the keyboard and password managers believe.
  static TextInputConfiguration _keyboardFor(PageField field, int viewId) {
    // A keyboard for several lines has no key but a new line's.
    final takesNewLines =
        field.keyboard == FieldKeyboard.multiline &&
        field.action == FieldAction.newline;
    return TextInputConfiguration(
      // Which window the keyboard is typing into. Left out, macOS assumes the
      // app's main view, which an app with several windows does not have.
      viewId: viewId,
      inputType: switch (field.keyboard) {
        FieldKeyboard.multiline =>
          takesNewLines ? TextInputType.multiline : TextInputType.text,
        FieldKeyboard.text => TextInputType.text,
        FieldKeyboard.email => TextInputType.emailAddress,
        FieldKeyboard.url => TextInputType.url,
        FieldKeyboard.phone => TextInputType.phone,
        FieldKeyboard.signedDecimal => const TextInputType.numberWithOptions(
          signed: true,
          decimal: true,
        ),
        FieldKeyboard.decimal => const TextInputType.numberWithOptions(
          decimal: true,
        ),
        FieldKeyboard.digits => TextInputType.number,
        FieldKeyboard.none => TextInputType.none,
      },
      inputAction: switch (field.action) {
        FieldAction.done => TextInputAction.done,
        FieldAction.go => TextInputAction.go,
        FieldAction.next => TextInputAction.next,
        FieldAction.previous => TextInputAction.previous,
        FieldAction.search => TextInputAction.search,
        FieldAction.send => TextInputAction.send,
        FieldAction.newline => TextInputAction.newline,
      },
      textCapitalization: switch (field.capitals) {
        FieldCapitals.none => TextCapitalization.none,
        FieldCapitals.sentences => TextCapitalization.sentences,
        FieldCapitals.words => TextCapitalization.words,
        FieldCapitals.characters => TextCapitalization.characters,
      },
      obscureText: field.secret,
      autocorrect: field.autocorrect,
      enableSuggestions: !field.secret,
      enableIMEPersonalizedLearning: !field.secret,
      enableDeltaModel: true,
    );
  }

  // Presses and releases a key in the page.
  void _pressKey(LogicalKeyboardKey key, int codePoint, {bool shift = false}) {
    final keycode = getLadybirdKeyCode(key);
    final modifiers = getModifiersForEvent({
      ...HardwareKeyboard.instance.logicalKeysPressed,
      if (shift) LogicalKeyboardKey.shiftLeft,
    });
    for (final type in const [0, 1]) {
      widget.controller.dispatchKeyEvent(
        type: type,
        keycode: keycode,
        modifiers: modifiers,
        codePoint: codePoint,
        repeat: false,
      );
    }
  }

  // Tells a password manager of the form being typed into.
  void _reportAutofill() {
    if (!_focusNode.hasFocus || _textInputConnection == null) return;
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return;
    LadybirdAutofill.instance.show(
      widget.controller,
      widget.controller.focusedFieldJson(),
      box.localToGlobal(Offset.zero) * MediaQuery.devicePixelRatioOf(context),
    );
  }

  void _detachTextInputConnection() {
    LadybirdAutofill.instance.hide(widget.controller);
    _keyboardReconciliation?.cancel();
    _keyboard = null;
    if (_textInputConnection == null) return;
    _textInputConnection!.close();
    _textInputConnection = null;
  }

  void _keyboardChanged(TextChange? change, TextEditingValue next) {
    final keyboard = _keyboard;
    if (keyboard == null) return;
    keyboard
        .apply(
          change,
          KeyboardValue(
            text: next.text,
            base: next.selection.baseOffset,
            extent: next.selection.extentOffset,
            composingStart: next.composing.isValid ? next.composing.start : -1,
            composingEnd: next.composing.isValid ? next.composing.end : -1,
          ),
        )
        .forEach(_editPage);
    if (keyboard.lostLineStart) {
      keyboard.restoreLineStart();
      _textInputConnection?.setEditingState(_editingValue(keyboard.value));
    }
    // Typing puts off taking up anything the page changed meanwhile.
    if (_keyboardReconciliation?.isActive ?? false) {
      _keyboardReconciliation!.cancel();
      _keyboardReconciliation = Timer(_reportsSettleIn, _reconcileKeyboard);
    }
  }

  @override
  TextEditingValue? get currentTextEditingValue {
    final keyboard = _keyboard;
    return keyboard == null ? null : _editingValue(keyboard.value);
  }

  @override
  AutofillScope? get currentAutofillScope => null;

  @override
  void updateEditingValue(TextEditingValue value) {
    // Only reached where the platform does not say what changed.
    final keyboard = _keyboard;
    if (keyboard == null) return;
    _keyboardChanged(
      TextChange.between(keyboard.value.text, value.text),
      value,
    );
  }

  @override
  void updateEditingValueWithDeltas(List<TextEditingDelta> textEditingDeltas) {
    for (final delta in textEditingDeltas) {
      final keyboard = _keyboard;
      if (keyboard == null) return;
      // A change to what the keyboard held before it was given something else.
      if (delta.oldText != keyboard.value.text) {
        _textInputConnection?.setEditingState(_editingValue(keyboard.value));
        return;
      }
      final change = switch (delta) {
        TextEditingDeltaInsertion() => TextChange(
          delta.insertionOffset,
          delta.insertionOffset,
          delta.textInserted,
        ),
        TextEditingDeltaDeletion() => TextChange(
          delta.deletedRange.start,
          delta.deletedRange.end,
          '',
        ),
        TextEditingDeltaReplacement() => TextChange(
          delta.replacedRange.start,
          delta.replacedRange.end,
          delta.replacementText,
        ),
        _ => null,
      };
      _keyboardChanged(change, delta.apply(_editingValue(keyboard.value)));
    }
  }

  @override
  void performAction(TextInputAction action) {
    switch (action) {
      // To the next field or the one before, as Tab goes.
      case TextInputAction.next:
        _pressKey(LogicalKeyboardKey.tab, 0x09);
      case TextInputAction.previous:
        _pressKey(LogicalKeyboardKey.tab, 0x09, shift: true);
      // Where several lines are typed, the new line arrives as text too, and is
      // taken from there.
      case TextInputAction.newline
          when _pageField.keyboard == FieldKeyboard.multiline:
        break;
      default:
        _pressKey(LogicalKeyboardKey.enter, 0x0D);
    }
  }

  @override
  void performPrivateCommand(String action, Map<String, dynamic> data) {}

  @override
  void updateFloatingCursor(RawFloatingCursorPoint point) {}

  @override
  void showAutocorrectionPromptRect(int start, int end) {}

  @override
  void connectionClosed() {
    _textInputConnection = null;
    _keyboardReconciliation?.cancel();
    _keyboard = null;
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _momentumTicker = createTicker(_onMomentumTick);
    if (NativeMomentum.isAvailable) {
      _nativeMomentumEvents = NativeMomentum.instance.events.listen(
        _onNativeMomentum,
      );
    }
    _attachControllerListeners(widget.controller);
    _resolvePreviousFrame(widget.controller);
    _focusNode.addListener(_onFocusChanged);
    LadybirdView.showFrameStatistics.addListener(_onFrameStatisticsToggled);
    // This view is mounted because its tab is the one being shown, so it holds
    // focus until the node says otherwise.
    widget.controller.setViewFocused(true, owner: this);
    _appOnScreen = _isOnScreen(WidgetsBinding.instance.lifecycleState);

    _textureId = widget.controller.textureId;
    _canvasPhysicalSize = widget.controller.textureCanvasSize;
    if (_textureId == null) _recreateTexture();
  }

  // Whether this view can be seen: the app is on screen, and nothing covers the
  // route the view is on, which is when its tickers are turned off.
  bool _appOnScreen = true;
  bool _tickersEnabled = true;

  // Not being the app in use, as behind a system dialog, is still being seen.
  static bool _isOnScreen(AppLifecycleState? state) =>
      state == null ||
      state == AppLifecycleState.resumed ||
      state == AppLifecycleState.inactive;

  void _reportShown() {
    widget.controller.setShownBy(this, _appOnScreen && _tickersEnabled);
    if (!_appOnScreen || !_tickersEnabled) _releasePointer(widget.controller);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _tickersEnabled = TickerMode.valuesOf(context).enabled;
    _reportShown();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _appOnScreen = _isOnScreen(state);
    _reportShown();
  }

  void _onFocusChanged() {
    widget.controller.setViewFocused(_focusNode.hasFocus, owner: this);
    if (!_focusNode.hasFocus) _releasePointer(widget.controller);
  }

  @override
  void didUpdateWidget(LadybirdView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      _forgetTouches(oldWidget.controller);
      // Momentum belongs to the page it was started on.
      _momentumTicker?.stop();
      _endTrackpadScroll(oldWidget.controller);
      oldWidget.controller.setShownBy(this, false);
      _reportShown();
      _detachControllerListeners(oldWidget.controller);
      LadybirdAutofill.instance.hide(oldWidget.controller);
      _detachTextInputConnection();

      _textureId = null;
      _stopFrameDiagnostics();

      _attachControllerListeners(widget.controller);
      _resolvePreviousFrame(widget.controller);

      _textureId = widget.controller.textureId;
      _canvasPhysicalSize = widget.controller.textureCanvasSize;
      if (_textureId == null) _recreateTexture();
    }
  }

  // The physical size of the window this view is in, which no box the view is
  // laid out in is larger than (in the orientation it has now).
  Size? _windowPhysicalSize() {
    final dispatcher = WidgetsBinding.instance.platformDispatcher;
    final view =
        dispatcher.implicitView ??
        (dispatcher.views.isEmpty ? null : dispatcher.views.first);
    return view?.physicalSize;
  }

  // Set while a texture could not be asked for because the window had no size,
  // as it may not yet as the app starts.
  bool _awaitingWindowSize = false;

  Future<void> _recreateTexture() async {
    // Where a texture is a canvas, it is made as large as the window: the page
    // is then never laid out in a box that does not fit it, whatever the soft
    // keyboard or anything else does to the box.
    final canvasSize = LadybirdController.usesFixedCanvasTextures
        ? _windowPhysicalSize()
        : null;
    _awaitingWindowSize = canvasSize != null && canvasSize.isEmpty;
    if (_awaitingWindowSize) return;
    final textureId = await widget.controller.acquireTexture(
      canvasSize: canvasSize,
    );
    if (!mounted) return;

    setState(() {
      _textureId = textureId;
      _canvasPhysicalSize = widget.controller.textureCanvasSize;
    });
    _startFrameDiagnosticsIfNeeded();
  }

  // A texture is never resized (a texture that follows the page's size is what
  // makes a page stretch while its size changes), so a box that outgrows the
  // canvas, which takes a change of orientation or of the window, gets a new
  // texture with a canvas that fits it. The old one goes on showing until the
  // new one is in place, and is released after.
  void _ensureCanvasFits(Size physicalSize) {
    final canvas = _canvasPhysicalSize;
    if (canvas == null || _replacingTexture) return;
    if (physicalSize.width <= canvas.width + 0.5 &&
        physicalSize.height <= canvas.height + 0.5) {
      return;
    }

    final window = _windowPhysicalSize() ?? Size.zero;
    _replaceTexture(
      Size(
        physicalSize.width > window.width ? physicalSize.width : window.width,
        physicalSize.height > window.height
            ? physicalSize.height
            : window.height,
      ),
    );
  }

  Future<void> _replaceTexture(Size canvasSize) async {
    _replacingTexture = true;
    try {
      final controller = widget.controller;
      final replaced = await controller.replaceTexture(canvasSize);
      final previous = replaced.previousTextureId;
      if (mounted && identical(controller, widget.controller)) {
        setState(() {
          _textureId = replaced.textureId;
          _canvasPhysicalSize = controller.textureCanvasSize;
        });
        _startFrameDiagnosticsIfNeeded();
      }
      if (previous != null) {
        // After the frames that still show it have gone out.
        Future<void>.delayed(
          const Duration(milliseconds: 250),
          () => controller.unregisterTexture(previous).ignore(),
        );
      }
    } catch (error) {
      debugPrint('LadybirdView: could not make a larger texture: $error');
    } finally {
      _replacingTexture = false;
    }
  }

  // A window moving to a display of the same size and density rebuilds nothing,
  // but does change the window's metrics.
  @override
  void didChangeMetrics() => _followDisplay();

  void _followDisplay() {
    if (!mounted) return;
    final view = View.maybeOf(context);
    if (view == null) return;
    final ui.Display display;
    try {
      display = view.display;
    } catch (_) {
      // The window's display is one Flutter has not been told about yet.
      return;
    }
    widget.controller.followDisplay(display);
  }

  // Pushes this view's viewport to the engine, called from build -- before the
  // frame that draws at this size is rasterized -- rather than post-frame, so
  // the engine starts relaying out at this size a frame earlier. Only the view
  // being laid out is ever resized here: a tab that becomes visible does this
  // on its own first build, which is all a hidden tab needs (its engine keeps
  // the size it had while it was shown until then).
  void _onSizeChanged(Size size, double density) {
    if (size.width <= 0 || size.height <= 0 || density <= 0) return;
    final physicalSize = Size(size.width * density, size.height * density);

    _followDisplay();
    widget.controller.updateDevicePixelRatio(density);
    widget.controller.resizeWindow(physicalSize);
    // Laid out in a size, so the window has one now.
    if (_awaitingWindowSize && mounted) _recreateTexture();
    _ensureCanvasFits(physicalSize);

    _onLayoutSettled();
  }

  // The half of layout-time work that talks to notifiers and navigation, kept
  // out of build: it can notify listeners that rebuild widgets, which is not
  // allowed while a frame is being built.
  void _onLayoutSettled() {
    if (!mounted) return;

    if (widget.controller.hasStartedNavigation &&
        widget.controller.urlNotifier.value.trim().isEmpty) {
      widget.controller.syncUrlFromEngine();
    }

    if (!widget.controller.hasNavigatedInitial) {
      widget.controller.hasNavigatedInitial = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final currentUrl = widget.controller.urlNotifier.value.trim();
        // A fresh engine tab reports its initial empty document as about:blank
        // (new_tab_page_url's default). That is still an untouched tab, so the
        // first navigation below replaces it with the new tab page.
        final isUntouchedBlankTab =
            currentUrl.isEmpty || currentUrl == 'about:blank';
        if (widget.controller.hasStartedNavigation || !isUntouchedBlankTab) {
          return;
        }
        widget.controller.navigate(
          widget.controller.initialUrl ?? widget.controller.newTabUrl,
        );
      });
    }
  }

  // The engine reports the frame it last presented in physical pixels.
  Size? _engineSurfaceSize(double density) {
    if (density <= 0) return null;
    final width = widget.controller.getSurfaceWidth() / density;
    final height = widget.controller.getSurfaceHeight() / density;
    if (width <= 0 || height <= 0) return null;
    return Size(width, height);
  }

  void _resolvePreviousFrame(LadybirdController controller) {
    _previousFrame?.dispose();
    _previousFrame = LadybirdView.lastFrameProvider?.call(controller.viewId);
  }

  // The mouse button that last went down for each pointer: a release no longer
  // says which one it was.
  final Map<int, int> _pressedMouseButtons = {};

  // The engine numbers the buttons as Flutter does: primary 1, secondary 2,
  // middle 4, back 8, forward 16.
  static int _buttonOf(int buttons) => buttons == 0 ? 0 : buttons & -buttons;

  void _onPointerEvent(PointerEvent event, int type) {
    int button = _buttonOf(event.buttons);
    if (event is PointerDownEvent) {
      _pressedMouseButtons[event.pointer] = button;
    } else if (event is PointerUpEvent) {
      button =
          _pressedMouseButtons.remove(event.pointer) ?? kPrimaryMouseButton;
    }
    if (button == 0) button = kPrimaryMouseButton;

    final density = MediaQuery.devicePixelRatioOf(context);
    widget.controller.dispatchMouseEvent(
      type: type,
      x: (event.localPosition.dx * density).toInt(),
      y: (event.localPosition.dy * density).toInt(),
      button: button,
      buttons: event.buttons,
      modifiers: getModifiersForEvent(
        HardwareKeyboard.instance.logicalKeysPressed,
      ),
      wheelDeltaX: 0,
      wheelDeltaY: 0,
    );
  }

  bool _shouldDispatchAsMousePointer(PointerEvent event) {
    return event.kind != PointerDeviceKind.touch;
  }

  // Whether a finger is given to the page as a finger, as it moves and not just
  // as the taps and scrolling it amounts to.
  bool _isPageTouch(PointerEvent event) =>
      event.kind == PointerDeviceKind.touch && widget.controller.hasTouchInput;

  void _onFingerDown(PointerDownEvent event) {
    // A finger put down on a page that is still moving stops it, and does no
    // more than that.
    var stopsPage = _momentumTicker?.isActive ?? false;
    _stopMomentum();
    if (_compositorFlingIsRunning) {
      // The compositor's fling is not this widget's to stop, and a step of
      // the touchpad's kind is what tells it to.
      _stopCompositorFling(event.localPosition);
      stopsPage = true;
    }
    _focusNode.requestFocus();
    widget.controller.onTouchResult = _onTouchResult;
    _lastPointerPos = event.localPosition;
    _fingers[event.pointer] = event;
    if (_touch.down(event.pointer, forBrowser: stopsPage)) {
      _sendTouch(LadybirdController.touchDown, event);
    }
    if (!_touch.isWaiting) _stopWaitingForPage();
  }

  void _onFingerMove(PointerMoveEvent event) {
    _fingers[event.pointer] = event;
    if (_touch.moves(event.pointer)) {
      _sendTouch(LadybirdController.touchMove, event);
    }
  }

  void _onFingerGone(PointerEvent event, int phase) {
    if (_touch.lift(event.pointer)) _sendTouch(phase, event);
    _fingers.remove(event.pointer);
    // A finger that stopped a fling and did not go on to scroll closes the
    // gesture that stopping it opened. One that scrolls closes it itself.
    if (_compositorFlings && _trackpadScrolling && !_touchPanning) {
      _endTrackpadScroll(widget.controller);
    }
  }

  // When the fling the compositor was handed will have run out, by the same
  // reckoning as the system's.
  DateTime? _compositorFlingEndsAt;
  bool _touchPanning = false;

  bool get _compositorFlingIsRunning {
    final endsAt = _compositorFlingEndsAt;
    if (!_compositorFlings || endsAt == null) return false;
    if (DateTime.now().isAfter(endsAt)) {
      _compositorFlingEndsAt = null;
      return false;
    }
    return true;
  }

  void _noteCompositorFling(double speed) {
    // Android's OverScroller, as ClampingScrollSimulation puts it.
    final rate = math.log(0.78) / math.log(0.9);
    final reference = 0.015 * (9.80665 * 39.37 * 160.0 * 0.84) / 0.35;
    final seconds =
        rate * 0.35 * math.pow(speed / reference, 1 / (rate - 1)).toDouble();
    // The compositor's fling is started from its own reading of the finger, which is faster than this one, and
    // lasts longer than what this speed gives; frames that stop before it does leave the page to skip refreshes.
    _compositorFlingEndsAt = DateTime.now().add(
      Duration(milliseconds: (seconds * 1000 * 1.6).round() + 400),
    );
    _keepFramesFlowing();
  }

  // A step with no distance, of the kind that interrupts a fling there.
  void _stopCompositorFling(Offset localPosition) {
    _compositorFlingEndsAt = null;
    _trackpadScrolling = true;
    _trackpadScrollPosition =
        localPosition * MediaQuery.devicePixelRatioOf(context);
    widget.controller.dispatchMouseEvent(
      type: LadybirdController.mouseWheel,
      x: _trackpadScrollPosition.dx.toInt(),
      y: _trackpadScrollPosition.dy.toInt(),
      button: 0,
      buttons: 0,
      modifiers: getModifiersForEvent(
        HardwareKeyboard.instance.logicalKeysPressed,
      ),
      wheelDeltaX: 0,
      wheelDeltaY: 0,
      wheelDeltaPrecision: LadybirdController.wheelPrecise,
      scrollGesturePhase: LadybirdController.scrollPhaseOngoing,
    );
  }

  void _sendTouch(int phase, PointerEvent event) {
    final density = MediaQuery.devicePixelRatioOf(context);
    final size = math.max(1.0, event.radiusMajor * 2);
    final range = event.pressureMax - event.pressureMin;
    final pressure = range > 0
        ? ((event.pressure - event.pressureMin) / range).clamp(0.0, 1.0)
        : 0.0;
    widget.controller.dispatchTouchEvent(
      phase: phase,
      pointer: event.pointer,
      x: (event.localPosition.dx * density).toInt(),
      y: (event.localPosition.dy * density).toInt(),
      width: size,
      height: size,
      // What a screen that cannot tell is to report while touched.
      pressure: pressure > 0 ? pressure : 0.5,
    );
  }

  void _onTouchResult(int pointer, int phase, bool claimed) {
    if (!mounted || phase == LadybirdController.touchCancel) return;
    _applyTouch(
      _touch.answer(
        pointer,
        isMove: phase == LadybirdController.touchMove,
        claimed: claimed,
      ),
    );
  }

  void _applyTouch(TouchStep step) {
    for (final pointer in step.cancel) {
      final last = _fingers[pointer];
      if (last != null) _sendTouch(LadybirdController.touchCancel, last);
    }
    if (step.dx != 0 || step.dy != 0) {
      if (_compositorFlings) _trackpadScrolling = true;
      if (_compositorFlings) {
        _trackpadScrollPosition =
            _lastPointerPos * MediaQuery.devicePixelRatioOf(context);
      }
      _dispatchWheelDelta(
        _lastPointerPos,
        -step.dx,
        -step.dy,
        precision: LadybirdController.wheelPrecise,
        phase: _compositorFlings ? LadybirdController.scrollPhaseOngoing : null,
      );
    }
    if (step.fling case final velocity?) {
      if (_compositorFlings) {
        // The compositor carries the flick on once its gesture ends.
        _noteCompositorFling(math.sqrt(velocity.x * velocity.x + velocity.y * velocity.y));
        _endTrackpadScroll(widget.controller);
      } else {
        _startFling(Offset(velocity.x, velocity.y));
      }
    }
    if (!_touch.isWaiting) {
      _stopWaitingForPage();
      return;
    }
    _touchAnswerTimer ??= Timer(_touchAnswerPatience, () {
      _touchAnswerTimer = null;
      if (mounted) _applyTouch(_touch.timeOut());
    });
  }

  void _stopWaitingForPage() {
    _touchAnswerTimer?.cancel();
    _touchAnswerTimer = null;
  }

  void _forgetTouches(LadybirdController controller) {
    _stopWaitingForPage();
    if (controller.onTouchResult == _onTouchResult) {
      controller.onTouchResult = null;
    }
    _fingers.clear();
    _touch = TouchArbiter();
  }

  void _dispatchPrimaryTap(Offset localPosition) {
    final density = MediaQuery.devicePixelRatioOf(context);
    final x = (localPosition.dx * density).toInt();
    final y = (localPosition.dy * density).toInt();
    final modifiers = getModifiersForEvent(
      HardwareKeyboard.instance.logicalKeysPressed,
    );

    widget.controller.dispatchMouseEvent(
      type: 0,
      x: x,
      y: y,
      button: 1,
      buttons: kPrimaryMouseButton,
      modifiers: modifiers,
      wheelDeltaX: 0,
      wheelDeltaY: 0,
    );
    widget.controller.dispatchMouseEvent(
      type: 1,
      x: x,
      y: y,
      button: 1,
      buttons: 0,
      modifiers: modifiers,
      wheelDeltaX: 0,
      wheelDeltaY: 0,
    );
  }

  // `precision` and `phase` say what produced these deltas and where they sit
  // in their gesture; the engine needs both to latch a gesture to a scroller,
  // to stretch one at its edge, and to know when a stretch springs back. A
  // trackpad's pan steps are ongoing, the momentum that carries them on is
  // momentum, and [_endTrackpadScroll] ends both. A mouse wheel's notches and
  // a finger's pan have no phase.
  void _dispatchWheelDelta(
    Offset localPosition,
    double deltaX,
    double deltaY, {
    int precision = LadybirdController.wheelDiscrete,
    int? phase,
  }) {
    final density = MediaQuery.devicePixelRatioOf(context);

    _accumulatedWheelX += deltaX;
    _accumulatedWheelY += deltaY;

    double wheelX = _accumulatedWheelX;
    double wheelY = _accumulatedWheelY;

    if (wheelX == 0 && wheelY == 0) return;

    _accumulatedWheelX -= wheelX;
    _accumulatedWheelY -= wheelY;

    widget.controller.dispatchMouseEvent(
      type: LadybirdController.mouseWheel,
      x: (localPosition.dx * density).toInt(),
      y: (localPosition.dy * density).toInt(),
      button: 0,
      buttons: 0,
      modifiers: getModifiersForEvent(
        HardwareKeyboard.instance.logicalKeysPressed,
      ),
      wheelDeltaX: wheelX,
      wheelDeltaY: wheelY,
      wheelDeltaPrecision: precision,
      scrollGesturePhase: phase ?? LadybirdController.scrollPhaseNone,
    );
  }

  Simulation? _getPlatformSimulation(double velocity, Axis axis) {
    final ScrollPhysics physics = ScrollConfiguration.of(
      context,
    ).getScrollPhysics(context);

    /*
    This is where flutter sort of clutches out. Scrolling is one of those things that doesn't
    seem major, but when the scrolling in an app is wrong, you definitely notice. It's not 
    "real" native scroll physics as implemented by the native platform, but the flutter team
    has put a lot of work into making it closer
    */

    final ScrollMetrics metrics = FixedScrollMetrics(
      minScrollExtent: double.negativeInfinity,
      maxScrollExtent: double.infinity,
      pixels: 0.0,
      viewportDimension: axis == Axis.vertical
          ? MediaQuery.sizeOf(context).height
          : MediaQuery.sizeOf(context).width,
      axisDirection: axis == Axis.vertical
          ? AxisDirection.down
          : AxisDirection.right,
      devicePixelRatio: MediaQuery.devicePixelRatioOf(context),
    );

    return physics.createBallisticSimulation(metrics, velocity);
  }

  void _onMomentumTick(Duration elapsed) {
    if (_simulationX == null && _simulationY == null) {
      _stopMomentum();
      return;
    }

    final timeInSeconds = elapsed.inMicroseconds / 1000000.0;

    final currentX = _simulationX?.x(timeInSeconds) ?? _lastSimX;
    final currentY = _simulationY?.x(timeInSeconds) ?? _lastSimY;

    final deltaX = currentX - _lastSimX;
    final deltaY = currentY - _lastSimY;

    _lastSimX = currentX;
    _lastSimY = currentY;

    _dispatchWheelDelta(
      _lastPointerPos,
      -deltaX,
      -deltaY,
      precision: LadybirdController.wheelPrecise,
      // A finger's fling is not part of a gesture the engine was told of.
      phase: _trackpadScrolling ? LadybirdController.scrollPhaseMomentum : null,
    );

    final doneX = _simulationX?.isDone(timeInSeconds) ?? true;
    final doneY = _simulationY?.isDone(timeInSeconds) ?? true;

    if (doneX && doneY) {
      _stopMomentum();
    }
  }

  // A wheel's notches carry no phase. They are sent as precise deltas, which is
  // the encoding this plugin has always used for them and which the engine
  // scrolls, rather than as discrete steps: a discrete step is routed through
  // the compositor's smooth-scroll path, which found no scroll target for a
  // plain document in the smoke check (see tool/engine_smoke_check.dart), so a
  // wheel would stop scrolling on such pages.
  void _onPointerScroll(PointerScrollEvent event) {
    _dispatchWheelDelta(
      event.localPosition,
      event.scrollDelta.dx,
      event.scrollDelta.dy,
      precision: LadybirdController.wheelPrecise,
    );
  }

  void _onPointerPanZoomStart(PointerPanZoomStartEvent event) {
    _panZoomActive = true;
    _nativeMomentumWait?.cancel();
    if (_nativeMomentumRunning) {
      // The fingers are back: the glide is over.
      _nativeMomentumRunning = false;
      _endTrackpadScroll(widget.controller);
    }
    _stopMomentum();
    _lastPointerPos = event.localPosition;
    _panZoomVelocityTracker = VelocityTracker.withKind(
      PointerDeviceKind.trackpad,
    )..addPosition(event.timeStamp, Offset.zero);
  }

  void _onPointerPanZoomUpdate(PointerPanZoomUpdateEvent event) {
    _stopMomentum();
    _lastPointerPos = event.localPosition;
    _panZoomVelocityTracker?.addPosition(event.timeStamp, event.pan);

    if (event.panDelta == Offset.zero) return;
    _trackpadScrolling = true;
    _trackpadScrollPosition =
        event.localPosition * MediaQuery.devicePixelRatioOf(context);
    _dispatchWheelDelta(
      event.localPosition,
      -event.panDelta.dx,
      -event.panDelta.dy,
      precision: LadybirdController.wheelPrecise,
      phase: LadybirdController.scrollPhaseOngoing,
    );
  }

  void _onPointerPanZoomEnd(PointerPanZoomEndEvent event) {
    _panZoomActive = false;
    if (_logMomentum) {
      final lift =
          _panZoomVelocityTracker?.getVelocity().pixelsPerSecond ?? Offset.zero;
      debugPrint(
        '[momentum] lift vx=${lift.dx.toStringAsFixed(1)} vy=${lift.dy.toStringAsFixed(1)}',
      );
    }
    if (NativeMomentum.isAvailable) {
      // What glides on is the system's, which comes as its own events.
      _panZoomVelocityTracker = null;
      _nativeMomentumWait?.cancel();
      _nativeMomentumWait = Timer(const Duration(milliseconds: 120), () {
        if (!_nativeMomentumRunning) _endTrackpadScroll(widget.controller);
      });
      return;
    }
    final Offset velocity =
        _panZoomVelocityTracker?.getVelocity().pixelsPerSecond ?? Offset.zero;
    _panZoomVelocityTracker = null;

    _simulationX = _getPlatformSimulation(velocity.dx, Axis.horizontal);
    _simulationY = _getPlatformSimulation(velocity.dy, Axis.vertical);
    _lastSimX = 0;
    _lastSimY = 0;

    if (_simulationX != null || _simulationY != null) {
      _momentumTicker?.start();
    } else {
      _endTrackpadScroll(widget.controller);
    }
  }

  void _onNativeMomentum(NativeMomentumEvent event) {
    // A glide of a scroll this view did not see, or one the fingers have
    // already cut short.
    if (!_trackpadScrolling || _panZoomActive) return;
    if (_logMomentum) {
      debugPrint(
        '[momentum] t=${event.time.toStringAsFixed(4)} phase=${event.phase} dx=${event.dx} dy=${event.dy}',
      );
    }
    _nativeMomentumWait?.cancel();
    if (event.phase == NativeMomentumEvent.ended ||
        event.phase == NativeMomentumEvent.cancelled) {
      _nativeMomentumRunning = false;
      _endTrackpadScroll(widget.controller);
      return;
    }
    _nativeMomentumRunning = true;
    if (event.dx == 0 && event.dy == 0) return;
    _dispatchWheelDelta(
      _lastPointerPos,
      -event.dx,
      -event.dy,
      precision: LadybirdController.wheelPrecise,
      phase: LadybirdController.scrollPhaseMomentum,
    );
  }

  // Stops momentum that is running, which is also the end of its gesture.
  void _stopMomentum() {
    if (!(_momentumTicker?.isActive ?? false)) return;
    _momentumTicker?.stop();
    _endTrackpadScroll(widget.controller);
  }

  // Tells the engine that a trackpad gesture is over, momentum included. A
  // page stretched past its edge springs back on this.
  void _endTrackpadScroll(LadybirdController controller) {
    if (!_trackpadScrolling) return;
    _trackpadScrolling = false;
    controller.dispatchMouseEvent(
      type: LadybirdController.mouseWheel,
      x: _trackpadScrollPosition.dx.toInt(),
      y: _trackpadScrollPosition.dy.toInt(),
      button: 0,
      buttons: 0,
      modifiers: getModifiersForEvent(
        HardwareKeyboard.instance.logicalKeysPressed,
      ),
      wheelDeltaX: 0,
      wheelDeltaY: 0,
      wheelDeltaPrecision: LadybirdController.wheelPrecise,
      scrollGesturePhase: LadybirdController.scrollPhaseEnded,
    );
  }

  void _onTouchTapDown(TapDownDetails details) {
    _focusNode.requestFocus();
    _stopMomentum();
    _lastPointerPos = details.localPosition;
  }

  void _onTouchTapUp(TapUpDetails details) {
    _focusNode.requestFocus();
    _stopMomentum();
    _lastPointerPos = details.localPosition;
    // A tap sent as a touch brings the page its click by itself.
    if (!widget.controller.hasTouchInput) {
      _dispatchPrimaryTap(details.localPosition);
    }

    // A tap on a field that was already focused before this tap (e.g. the
    // user manually dismissed the platform keyboard, then tapped the same
    // field again) doesn't produce a fresh focus-change event from the
    // engine, so inputCaretRectNotifier never fires -- nothing would tell us
    // to reattach. Re-request the keyboard directly off of the last-known
    // state instead of waiting for a change notification: if the engine
    // still considers a field focused, that's reason enough to ensure the
    // keyboard is up.
    if (widget.controller.inputCaretRectNotifier.value != null) {
      _ensureTextInputConnectionAttached();
    }
  }

  // A finger held still asks for what a right click asks a mouse for: the
  // engine answers with a context menu, and selects the word under a finger
  // held on text.
  void _onTouchLongPressStart(LongPressStartDetails details) {
    _focusNode.requestFocus();
    _stopMomentum();
    _lastPointerPos = details.localPosition;

    if (widget.controller.hasTouchInput) {
      // Where the page keeps the touch, holding it still is the page's too.
      final taken = _touch.hold();
      if (taken == null) return;
      _applyTouch(TouchStep(cancel: taken));
    }

    final density = MediaQuery.devicePixelRatioOf(context);
    final x = (details.localPosition.dx * density).toInt();
    final y = (details.localPosition.dy * density).toInt();
    for (final (type, buttons) in const [
      (LadybirdController.mouseDown, kSecondaryMouseButton),
      (LadybirdController.mouseUp, 0),
    ]) {
      widget.controller.dispatchMouseEvent(
        type: type,
        x: x,
        y: y,
        button: kSecondaryMouseButton,
        buttons: buttons,
        modifiers: 0,
        wheelDeltaX: 0,
        wheelDeltaY: 0,
      );
    }
  }

  // Linux too: it runs phones (Rubisco OS's) and touchscreen laptops, where a
  // finger has no other way to a page's context menu.
  static bool get _hasLongPressMenu =>
      defaultTargetPlatform == TargetPlatform.android ||
      defaultTargetPlatform == TargetPlatform.iOS ||
      defaultTargetPlatform == TargetPlatform.linux;

  void _onTouchPanStart(DragStartDetails details) {
    _touchPanning = true;
    _keepFramesFlowing();
    _focusNode.requestFocus();
    _stopMomentum();
    _lastPointerPos = details.localPosition;
  }

  void _onTouchPanUpdate(DragUpdateDetails details) {
    _stopMomentum();
    _lastPointerPos = details.localPosition;

    if (widget.controller.hasTouchInput) {
      _applyTouch(_touch.pan(details.delta.dx, details.delta.dy));
      return;
    }
    if (_compositorFlings) {
      // A finger's drag is sent as a touchpad's is, in a gesture that it ends,
      // and the compositor carries it on from there at its own pace: a fling
      // stepped from here reaches it at whatever moment this thread gets to
      // it, which is not the moment the compositor draws a frame, and now and
      // then the one that was to bring a step brings none.
      _trackpadScrolling = true;
      _trackpadScrollPosition =
          details.localPosition * MediaQuery.devicePixelRatioOf(context);
      _dispatchWheelDelta(
        details.localPosition,
        -details.delta.dx,
        -details.delta.dy,
        precision: LadybirdController.wheelPrecise,
        phase: LadybirdController.scrollPhaseOngoing,
      );
      return;
    }
    _dispatchWheelDelta(
      details.localPosition,
      -details.delta.dx,
      -details.delta.dy,
      precision: LadybirdController.wheelPrecise,
    );
  }

  // Where the compositor's own momentum is used for a finger's fling.
  static bool get _compositorFlings =>
      defaultTargetPlatform == TargetPlatform.android;

  void _onTouchPanCancel() {
    _touchPanning = false;
    if (_compositorFlings) _endTrackpadScroll(widget.controller);
  }

  void _onTouchPanEnd(DragEndDetails details) {
    _touchPanning = false;
    final velocity = details.velocity.pixelsPerSecond;
    if (widget.controller.hasTouchInput) {
      _applyTouch(_touch.panEnd((x: velocity.dx, y: velocity.dy)));
      if (_compositorFlings) _endTrackpadScroll(widget.controller);
      return;
    }
    if (_compositorFlings) {
      // Ending the gesture is what starts the fling, if it was a flick.
      _endTrackpadScroll(widget.controller);
      return;
    }
    _startFling(velocity);
  }

  // Carries a pan on by itself from the speed the finger left at.
  void _startFling(Offset velocity) {
    _dispatchWheelDelta(
      _lastPointerPos,
      0,
      0,
      precision: LadybirdController.wheelPrecise,
    );

    _stopMomentum();
    _simulationX = _getPlatformSimulation(velocity.dx, Axis.horizontal);
    _simulationY = _getPlatformSimulation(velocity.dy, Axis.vertical);
    _lastSimX = 0;
    _lastSimY = 0;

    if (_simulationX != null || _simulationY != null) {
      _momentumTicker?.start();
    } else {
      _stopMomentum();
    }
  }

  bool _isPlatformShortcutPressed() {
    return switch (defaultTargetPlatform) {
      TargetPlatform.iOS ||
      TargetPlatform.macOS => HardwareKeyboard.instance.isMetaPressed,
      _ => HardwareKeyboard.instance.isControlPressed,
    };
  }

  bool _handleClipboardShortcut(KeyEvent event) {
    if (event is! KeyDownEvent) {
      return false;
    }

    if (!_isPlatformShortcutPressed()) {
      return false;
    }

    if (event.logicalKey == LogicalKeyboardKey.keyC) {
      widget.controller.copySelection();
      return true;
    }

    if (event.logicalKey == LogicalKeyboardKey.keyV) {
      widget.controller.pasteFromClipboard();
      return true;
    }

    if (event.logicalKey == LogicalKeyboardKey.keyA) {
      widget.controller.selectAll();
      return true;
    }

    return false;
  }

  static final _systemMediaKeys = {
    LogicalKeyboardKey.audioVolumeUp,
    LogicalKeyboardKey.audioVolumeDown,
    LogicalKeyboardKey.audioVolumeMute,
  };

  // The reserved keys that are down, whose release the page is not to hear of
  // either.
  final Set<PhysicalKeyboardKey> _reservedKeysDown = {};

  // Quitting, hiding, minimizing, full screen and going between windows are the
  // Mac's: left alone, they reach the app's menu.
  static bool _isMacMenuShortcut(KeyEvent event) {
    if (defaultTargetPlatform != TargetPlatform.macOS ||
        !HardwareKeyboard.instance.isMetaPressed) {
      return false;
    }
    final key = event.logicalKey;
    return key == LogicalKeyboardKey.keyQ ||
        key == LogicalKeyboardKey.keyH ||
        key == LogicalKeyboardKey.keyM ||
        key == LogicalKeyboardKey.backquote ||
        (key == LogicalKeyboardKey.keyF &&
            HardwareKeyboard.instance.isControlPressed);
  }

  KeyEventResult _onKeyEvent(FocusNode node, KeyEvent event) {
    if (_systemMediaKeys.contains(event.logicalKey) ||
        _isMacMenuShortcut(event)) {
      return KeyEventResult.ignored;
    }

    if (event is KeyDownEvent &&
        (LadybirdView.isReservedKey?.call(event) ?? false)) {
      _reservedKeysDown.add(event.physicalKey);
      return KeyEventResult.handled;
    }
    if (_reservedKeysDown.contains(event.physicalKey)) {
      if (event is KeyUpEvent) _reservedKeysDown.remove(event.physicalKey);
      return KeyEventResult.handled;
    }

    if (_handleClipboardShortcut(event)) {
      return KeyEventResult.handled;
    }

    int type = event is KeyDownEvent ? 0 : 1;
    if (event is KeyRepeatEvent) type = 0;

    final keycode = getLadybirdKeyCode(event.logicalKey);
    // A code point, not a UTF-16 unit: half of a surrogate pair is no character.
    final character = event.character;
    final codePoint = character == null || character.isEmpty
        ? 0
        : character.runes.first;

    widget.controller.dispatchKeyEvent(
      type: type,
      keycode: keycode,
      modifiers: getModifiersForEvent(
        HardwareKeyboard.instance.logicalKeysPressed,
      ),
      codePoint: codePoint,
      repeat: event is KeyRepeatEvent,
    );
    return KeyEventResult.handled;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _detachControllerListeners(widget.controller);
    _detachTextInputConnection();
    _nativeMomentumEvents?.cancel();
    _nativeMomentumWait?.cancel();
    _momentumTicker?.stop();
    _frameKeeper?.dispose();
    _endTrackpadScroll(widget.controller);
    _momentumTicker?.dispose();
    _focusNode.dispose();
    LadybirdView.showFrameStatistics.removeListener(_onFrameStatisticsToggled);
    _stopFrameDiagnostics();
    _frameDiagnosticsNotifier.dispose();
    _previousFrame?.dispose();
    _previousFrame = null;
    _focusNode.removeListener(_onFocusChanged);
    widget.controller.setViewFocused(false, owner: this);
    widget.controller.setShownBy(this, false);
    _forgetTouches(widget.controller);
    super.dispose();
  }

  void _startFrameDiagnosticsIfNeeded() {
    _frameDiagnosticsTimer?.cancel();
    _frameDiagnosticsTimer = null;
    _frameDiagnosticsPollInFlight = false;
    _frameDiagnosticsNotifier.value = null;
    _lastFrameDiagnosticsRaw = null;

    if (!_showFrameDiagnostics || _textureId == null) {
      return;
    }

    _pollFrameDiagnostics();
    _frameDiagnosticsTimer = Timer.periodic(
      const Duration(milliseconds: 250),
      (_) => _pollFrameDiagnostics(),
    );
  }

  void _stopFrameDiagnostics() {
    _frameDiagnosticsTimer?.cancel();
    _frameDiagnosticsTimer = null;
    _frameDiagnosticsPollInFlight = false;
    _frameDiagnosticsNotifier.value = null;
    _lastFrameDiagnosticsRaw = null;
  }

  Future<void> _pollFrameDiagnostics() async {
    final textureId = _textureId;
    if (!_showFrameDiagnostics ||
        textureId == null ||
        _frameDiagnosticsPollInFlight) {
      return;
    }

    _frameDiagnosticsPollInFlight = true;
    try {
      final raw = await widget.controller.getTextureDiagnostics(textureId);
      if (!mounted || textureId != _textureId || raw == null) {
        return;
      }

      final next = _RawFrameDiagnostics.fromMap(raw, sampledAt: DateTime.now());
      final snapshot = _FrameDiagnosticsSnapshot.fromRaw(
        next,
        previous: _lastFrameDiagnosticsRaw,
      );

      _lastFrameDiagnosticsRaw = next;
      _frameDiagnosticsNotifier.value = snapshot;
    } finally {
      _frameDiagnosticsPollInFlight = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        _buildPage(context),
        // Over the page and outside what takes its input, so that its button
        // is not the page's to claim.
        ValueListenableBuilder<PageCrash?>(
          valueListenable: widget.controller.crashNotifier,
          builder: (context, crash, _) {
            if (crash == null) return const SizedBox.shrink();
            return PageCrashScreen(
              crash: crash,
              brightness:
                  LadybirdView.interfaceBrightnessProvider?.call(context) ??
                  MediaQuery.platformBrightnessOf(context),
              onReload: widget.controller.reload,
            );
          },
        ),
      ],
    );
  }

  Widget _buildPage(BuildContext context) {
    return SizedBox.expand(
      child: LayoutBuilder(
        builder: (context, constraints) {
          final density = MediaQuery.devicePixelRatioOf(context);
          final contentBox = constraints.biggest;

          WidgetsBinding.instance.addPostFrameCallback((_) {
            _onSizeChanged(contentBox, density);
          });

          // Where a texture is a fixed canvas, the box it is shown in is that
          // canvas, always: the texture, the box and the frames drawn into it
          // never have to agree about a size that changes, so the page cannot be
          // stretched to make them agree. The viewport is a window onto it,
          // cropped by the clip below.
          //
          // Elsewhere the texture follows the page: the engine's surface is drawn
          // at the size it was presented at, which can be larger than the
          // viewport (the engine pads while a window is being resized), and the
          // clip crops it.
          final canvas = _canvasPhysicalSize;
          final engineSurface = canvas == null
              ? _engineSurfaceSize(density)
              : Size(canvas.width / density, canvas.height / density);
          final textureId = _textureId;
          final paddedWidth = engineSurface?.width ?? contentBox.width;
          final paddedHeight = engineSurface?.height ?? contentBox.height;

          // Until a texture exists there is nothing to paint, so the frame this
          // tab last presented stands in for it rather than the background.
          final previousFrame = _previousFrame;
          final previousFrameCoversView =
              textureId == null && previousFrame != null;

          return ClipRect(
            child: OverflowBox(
              alignment: Alignment.topLeft,
              minWidth: paddedWidth,
              minHeight: paddedHeight,
              maxWidth: paddedWidth,
              maxHeight: paddedHeight,
              child: SizedBox(
                width: paddedWidth,
                height: paddedHeight,
                child: MouseRegion(
                  cursor: widget.controller.mouseCursorNotifier.value,
                  child: Focus(
                    focusNode: _focusNode,
                    autofocus: widget.autofocus,
                    onKeyEvent: _onKeyEvent,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      supportedDevices: const <PointerDeviceKind>{
                        PointerDeviceKind.touch,
                      },
                      onTapDown: _onTouchTapDown,
                      onTapUp: _onTouchTapUp,
                      onLongPressStart: _hasLongPressMenu
                          ? _onTouchLongPressStart
                          : null,
                      onPanStart: _onTouchPanStart,
                      onPanUpdate: _onTouchPanUpdate,
                      onPanEnd: _onTouchPanEnd,
                      onPanCancel: _onTouchPanCancel,
                      child: Listener(
                        onPointerDown: (e) {
                          if (_isPageTouch(e)) {
                            _onFingerDown(e);
                          } else if (_shouldDispatchAsMousePointer(e)) {
                            _focusNode.requestFocus();
                            _onPointerEvent(e, 0);
                          }
                        },
                        onPointerUp: (e) {
                          if (_isPageTouch(e)) {
                            _onFingerGone(e, LadybirdController.touchUp);
                          } else if (_shouldDispatchAsMousePointer(e)) {
                            _onPointerEvent(e, 1);
                          }
                        },
                        onPointerCancel: (e) {
                          if (_isPageTouch(e)) {
                            _onFingerGone(e, LadybirdController.touchCancel);
                          }
                        },
                        onPointerMove: (e) {
                          if (_isPageTouch(e)) {
                            _onFingerMove(e);
                          } else if (_shouldDispatchAsMousePointer(e)) {
                            _onPointerEvent(e, 2);
                          }
                        },
                        onPointerHover: (e) {
                          if (_shouldDispatchAsMousePointer(e)) {
                            _onPointerEvent(e, 2);
                          }
                        },
                        onPointerPanZoomStart: _onPointerPanZoomStart,
                        onPointerPanZoomUpdate: _onPointerPanZoomUpdate,
                        onPointerPanZoomEnd: _onPointerPanZoomEnd,
                        onPointerSignal: (e) {
                          if (e is PointerScrollEvent) {
                            _onPointerScroll(e);
                          }
                        },
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            if (textureId != null)
                              Texture(
                                key: ValueKey(textureId),
                                textureId: textureId,
                              ),
                            // This tab's last presented frame, standing in for
                            // a texture that has nothing to paint yet or holds
                            // a frame at another size. Sized to the box it
                            // covers rather than to the engine's surface, so
                            // the first thing shown for a tab is its page at
                            // the size it is actually being laid out at.
                            if (previousFrameCoversView)
                              Positioned.fill(
                                child: RawImage(
                                  image: previousFrame,
                                  fit: BoxFit.cover,
                                  alignment: Alignment.topLeft,
                                  filterQuality: FilterQuality.low,
                                ),
                              ),
                            if (textureId == null && previousFrame == null)
                              const Center(child: CircularProgressIndicator()),
                            if (_showFrameDiagnostics)
                              ValueListenableBuilder<
                                _FrameDiagnosticsSnapshot?
                              >(
                                valueListenable: _frameDiagnosticsNotifier,
                                builder: (context, snapshot, child) {
                                  if (snapshot == null) {
                                    return const SizedBox.shrink();
                                  }
                                  return _FrameDiagnosticsOverlay(
                                    snapshot: snapshot,
                                  );
                                },
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

class _RawFrameDiagnostics {
  const _RawFrameDiagnostics({
    required this.sampledAt,
    required this.lastFrameGeneration,
    required this.nativeFrameCallbacks,
    required this.deliveredFrames,
    required this.queuedDrops,
    required this.displayLinkTicks,
    required this.pumpRequests,
    required this.pumpExecutions,
    required this.heldNanos,
    required this.holds,
    required this.hasDisplayLink,
    required this.frameNotifyQueued,
  });

  final DateTime sampledAt;
  final int lastFrameGeneration;
  final int nativeFrameCallbacks;
  final int deliveredFrames;
  final int queuedDrops;
  final int displayLinkTicks;
  final int pumpRequests;
  final int pumpExecutions;
  final int heldNanos;
  final int holds;
  final bool hasDisplayLink;
  final bool frameNotifyQueued;

  factory _RawFrameDiagnostics.fromMap(
    Map<String, Object?> map, {
    required DateTime sampledAt,
  }) {
    int readInt(String key) => (map[key] as num?)?.toInt() ?? 0;

    return _RawFrameDiagnostics(
      sampledAt: sampledAt,
      lastFrameGeneration: readInt('lastFrameGeneration'),
      nativeFrameCallbacks: readInt('nativeFrameCallbacks'),
      deliveredFrames: readInt('deliveredFrames'),
      queuedDrops: readInt('queuedDrops'),
      displayLinkTicks: readInt('displayLinkTicks'),
      pumpRequests: readInt('pumpRequests'),
      pumpExecutions: readInt('pumpExecutions'),
      heldNanos: readInt('heldNanos'),
      holds: readInt('holds'),
      hasDisplayLink: map['hasDisplayLink'] as bool? ?? false,
      frameNotifyQueued: map['frameNotifyQueued'] as bool? ?? false,
    );
  }
}

class _FrameDiagnosticsSnapshot {
  const _FrameDiagnosticsSnapshot({
    required this.lastFrameGeneration,
    this.engineFramesPerSecond = 0,
    this.heldMillisecondsPerFrame = 0,
    required this.nativeCallbacksPerSecond,
    required this.deliveredFramesPerSecond,
    required this.queuedDropsPerSecond,
    required this.displayLinkTicksPerSecond,
    required this.pumpRequestsPerSecond,
    required this.pumpExecutionsPerSecond,
    required this.deliveryRatio,
    required this.hasDisplayLink,
    required this.frameNotifyQueued,
  });

  final int lastFrameGeneration;

  /// Frames the engine finished, whether or not they reached the screen.
  final double engineFramesPerSecond;

  /// How long the engine waits for each frame to be drawn to the screen.
  final double heldMillisecondsPerFrame;
  final double nativeCallbacksPerSecond;
  final double deliveredFramesPerSecond;
  final double queuedDropsPerSecond;
  final double displayLinkTicksPerSecond;
  final double pumpRequestsPerSecond;
  final double pumpExecutionsPerSecond;
  final double deliveryRatio;
  final bool hasDisplayLink;
  final bool frameNotifyQueued;

  factory _FrameDiagnosticsSnapshot.fromRaw(
    _RawFrameDiagnostics current, {
    _RawFrameDiagnostics? previous,
  }) {
    double perSecond(int currentValue, int previousValue, double seconds) {
      if (seconds <= 0) return 0;
      final delta = currentValue >= previousValue
          ? currentValue - previousValue
          : 0;
      return delta / seconds;
    }

    if (previous == null) {
      return _FrameDiagnosticsSnapshot(
        lastFrameGeneration: current.lastFrameGeneration,
        nativeCallbacksPerSecond: 0,
        deliveredFramesPerSecond: 0,
        queuedDropsPerSecond: 0,
        displayLinkTicksPerSecond: 0,
        pumpRequestsPerSecond: 0,
        pumpExecutionsPerSecond: 0,
        deliveryRatio: 0,
        hasDisplayLink: current.hasDisplayLink,
        frameNotifyQueued: current.frameNotifyQueued,
      );
    }

    final elapsedMicroseconds = current.sampledAt
        .difference(previous.sampledAt)
        .inMicroseconds;
    final seconds = elapsedMicroseconds > 0
        ? elapsedMicroseconds / Duration.microsecondsPerSecond
        : 0.0;

    final nativePerSecond = perSecond(
      current.nativeFrameCallbacks,
      previous.nativeFrameCallbacks,
      seconds,
    );
    final deliveredPerSecond = perSecond(
      current.deliveredFrames,
      previous.deliveredFrames,
      seconds,
    );
    final nativeDelta =
        current.nativeFrameCallbacks >= previous.nativeFrameCallbacks
        ? current.nativeFrameCallbacks - previous.nativeFrameCallbacks
        : 0;
    final deliveredDelta = current.deliveredFrames >= previous.deliveredFrames
        ? current.deliveredFrames - previous.deliveredFrames
        : 0;

    final holds = current.holds - previous.holds;
    return _FrameDiagnosticsSnapshot(
      lastFrameGeneration: current.lastFrameGeneration,
      engineFramesPerSecond: perSecond(
        current.lastFrameGeneration,
        previous.lastFrameGeneration,
        seconds,
      ),
      heldMillisecondsPerFrame: holds > 0
          ? (current.heldNanos - previous.heldNanos) / holds / 1e6
          : 0,
      nativeCallbacksPerSecond: nativePerSecond,
      deliveredFramesPerSecond: deliveredPerSecond,
      queuedDropsPerSecond: perSecond(
        current.queuedDrops,
        previous.queuedDrops,
        seconds,
      ),
      displayLinkTicksPerSecond: perSecond(
        current.displayLinkTicks,
        previous.displayLinkTicks,
        seconds,
      ),
      pumpRequestsPerSecond: perSecond(
        current.pumpRequests,
        previous.pumpRequests,
        seconds,
      ),
      pumpExecutionsPerSecond: perSecond(
        current.pumpExecutions,
        previous.pumpExecutions,
        seconds,
      ),
      deliveryRatio: nativeDelta > 0 ? deliveredDelta / nativeDelta : 0,
      hasDisplayLink: current.hasDisplayLink,
      frameNotifyQueued: current.frameNotifyQueued,
    );
  }
}

class _FrameDiagnosticsOverlay extends StatelessWidget {
  const _FrameDiagnosticsOverlay({required this.snapshot});

  final _FrameDiagnosticsSnapshot snapshot;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final textStyle = theme.textTheme.labelSmall?.copyWith(
      color: Colors.white,
      fontFamily: 'monospace',
      height: 1.2,
    );

    final lines = <String>[
      'gen ${snapshot.lastFrameGeneration}',
      'engine ${snapshot.engineFramesPerSecond.toStringAsFixed(1)}/s',
      'copy ${snapshot.heldMillisecondsPerFrame.toStringAsFixed(1)} ms',
      'native ${snapshot.nativeCallbacksPerSecond.toStringAsFixed(1)}/s',
      'delivered ${snapshot.deliveredFramesPerSecond.toStringAsFixed(1)}/s',
      'coalesced ${snapshot.queuedDropsPerSecond.toStringAsFixed(1)}/s',
      'pump ${snapshot.pumpExecutionsPerSecond.toStringAsFixed(1)}/s',
      'vsync ${snapshot.displayLinkTicksPerSecond.toStringAsFixed(1)}/s ${snapshot.hasDisplayLink ? 'on' : 'off'}',
      'queued ${snapshot.frameNotifyQueued ? 'yes' : 'no'}',
      'delivery ${(snapshot.deliveryRatio * 100).toStringAsFixed(0)}%',
    ];

    return IgnorePointer(
      child: Align(
        alignment: Alignment.topLeft,
        child: Container(
          margin: const EdgeInsets.all(12),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(
            color: Colors.black.withOpacity(0.72),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: Colors.white24),
          ),
          child: Text(lines.join('\n'), style: textStyle),
        ),
      ),
    );
  }
}
