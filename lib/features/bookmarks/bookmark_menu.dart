import 'dart:async';

import 'package:bird_core/bird_core.dart';
import 'package:bird_ui/bird_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:rubisco_browser/features/bookmarks/bookmark_actions.dart';
import 'package:rubisco_browser/features/bookmarks/bookmark_drag.dart';
import 'package:rubisco_browser/features/bookmarks/bookmark_icon.dart';
import 'package:rubisco_browser/features/browser/state/omnibox_state.dart';

// Not BirdMenu: what is in these can be dragged, has menus of its own, and
// changes while they are open.

const double _menuWidth = 260;
const double _rowHeight = 26;

/// How long the pointer rests on a row before the folder beside changes, so
/// that it can cross other rows on its way into one.
const Duration _hoverDelay = Duration(milliseconds: 150);

class _Level {
  const _Level(this.folderId, this.anchor);

  final String folderId;

  /// What it hangs from, in global coordinates.
  final Rect anchor;
}

/// The folder menus that are open: the first hangs from the bar, and each one
/// after it from a folder in the one before.
class BookmarkMenuController extends ChangeNotifier {
  final OverlayPortalController portal = OverlayPortalController();
  final List<_Level> _levels = [];
  Timer? _hover;
  FocusNode? _previousFocus;
  bool _overflow = false;
  bool _disposed = false;

  int _visibleOnBar = 0;

  bool get isOpen => _levels.isNotEmpty;

  /// The folder whose menu hangs from the bar. Null for the overflow's.
  String? get openFolderId =>
      _levels.isEmpty || _overflow ? null : _levels.first.folderId;

  bool get isOverflowOpen => _levels.isNotEmpty && _overflow;

  void open(String folderId, Rect anchor) =>
      _show(_Level(folderId, anchor), overflow: false);

  void openOverflow(Rect anchor) =>
      _show(_Level(kBookmarkRootId, anchor), overflow: true);

  /// The bar says how many of the root's items it has room for; the overflow
  /// menu holds the rest. Said while the bar is being laid out, after an open
  /// menu has been built, so a change is passed on once the frame is done.
  void barLaidOut({required int visible, required int total}) {
    final changed = visible != _visibleOnBar;
    _visibleOnBar = visible;
    if (!changed || !isOverflowOpen) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_disposed) return;
      visible < total ? notifyListeners() : close();
    });
  }

  void _show(_Level level, {required bool overflow}) {
    _hover?.cancel();
    if (_levels.isEmpty) _previousFocus = FocusManager.instance.primaryFocus;
    _overflow = overflow;
    _levels
      ..clear()
      ..add(level);
    portal.show();
    notifyListeners();
  }

  void _openSubmenu(int depth, String folderId, Rect anchor) {
    _hover?.cancel();
    if (depth >= _levels.length) return;
    if (_levels.length > depth + 1 && _levels[depth + 1].folderId == folderId) {
      return;
    }
    _levels
      ..removeRange(depth + 1, _levels.length)
      ..add(_Level(folderId, anchor));
    notifyListeners();
  }

  void _closeAfter(int depth) {
    if (_levels.length <= depth + 1) return;
    _levels.removeRange(depth + 1, _levels.length);
    notifyListeners();
  }

  void _afterDelay(VoidCallback run) {
    _hover?.cancel();
    _hover = Timer(_hoverDelay, run);
  }

  void close() {
    _hover?.cancel();
    if (_levels.isEmpty) return;
    _levels.clear();
    portal.hide();
    _previousFocus?.requestFocus();
    _previousFocus = null;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _hover?.cancel();
    super.dispose();
  }
}

/// What [BookmarkMenuController]'s portal shows.
class BookmarkMenuLayer extends ConsumerStatefulWidget {
  const BookmarkMenuLayer({
    super.key,
    required this.controller,
    required this.actions,
    required this.barKey,
  });

  final BookmarkMenuController controller;
  final BookmarkActions actions;

  /// The bar, which stays within reach while a menu is open.
  final GlobalKey barKey;

  @override
  ConsumerState<BookmarkMenuLayer> createState() => _BookmarkMenuLayerState();
}

class _BookmarkMenuLayerState extends ConsumerState<BookmarkMenuLayer> {
  final FocusScopeNode _focus = FocusScopeNode(debugLabel: 'bookmark menu');

  BookmarkMenuController get _controller => widget.controller;

  @override
  void initState() {
    super.initState();
    // Once it is in the tree: asked before then, it does not get the keyboard.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focus.requestFocus();
    });
  }

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent ||
        event.logicalKey != LogicalKeyboardKey.escape) {
      return KeyEventResult.ignored;
    }
    _controller.close();
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final tree = ref.watch(
      browserOmniboxProvider.select((state) => state.bookmarkTree),
    );
    final overlay =
        Overlay.of(context).context.findRenderObject() as RenderBox?;
    if (overlay == null) return const SizedBox.shrink();

    Rect local(Rect global) =>
        overlay.globalToLocal(global.topLeft) & global.size;

    var hole = Rect.zero;
    final bar = widget.barKey.currentContext?.findRenderObject();
    if (bar is RenderBox && bar.hasSize) {
      hole = local(bar.localToGlobal(Offset.zero) & bar.size);
    }

    return Positioned.fill(
      child: FocusScope(
        node: _focus,
        onKeyEvent: _onKey,
        child: ListenableBuilder(
          listenable: _controller,
          builder: (context, _) {
            final menus = <Widget>[];
            for (final (depth, level) in _controller._levels.indexed) {
              final folder = tree.folder(level.folderId);
              // It was deleted while open, and what hung from it goes too.
              if (folder == null) break;
              var children = folder.children;
              if (depth == 0 && _controller.isOverflowOpen) {
                children = children
                    .skip(_controller._visibleOnBar)
                    .toList(growable: false);
              }
              menus.add(
                Positioned.fill(
                  key: ValueKey((depth, level.folderId)),
                  child: CustomSingleChildLayout(
                    delegate: _MenuLayout(local(level.anchor), depth > 0),
                    child: _MenuPanel(
                      controller: _controller,
                      actions: widget.actions,
                      tree: tree,
                      folder: folder,
                      children: children,
                      depth: depth,
                      openChildId: depth + 1 < _controller._levels.length
                          ? _controller._levels[depth + 1].folderId
                          : null,
                    ),
                  ),
                ),
              );
            }
            return Stack(
              children: [
                Positioned.fill(
                  child: _Barrier(hole: hole, onPressed: _controller.close),
                ),
                ...menus,
              ],
            );
          },
        ),
      ),
    );
  }
}

class _MenuLayout extends SingleChildLayoutDelegate {
  _MenuLayout(this.anchor, this.beside);

  final Rect anchor;

  /// Beside a row of another menu, rather than under a button.
  final bool beside;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) {
    final room = beside
        ? constraints.maxHeight - 8
        : constraints.maxHeight - anchor.bottom - 8;
    return BoxConstraints(
      minWidth: _menuWidth,
      maxWidth: _menuWidth,
      maxHeight: room.clamp(0, constraints.maxHeight),
    );
  }

  @override
  Offset getPositionForChild(Size size, Size child) {
    double x;
    double y;
    if (beside) {
      x = anchor.right + 1;
      if (x + child.width > size.width - 4) x = anchor.left - child.width - 1;
      y = anchor.top - 5;
      if (y + child.height > size.height - 4) {
        y = size.height - child.height - 4;
      }
    } else {
      x = anchor.left;
      if (x + child.width > size.width - 4) x = anchor.right - child.width;
      y = anchor.bottom + 2;
    }
    return Offset(x < 2 ? 2 : x, y < 2 ? 2 : y);
  }

  @override
  bool shouldRelayout(_MenuLayout old) =>
      old.anchor != anchor || old.beside != beside;
}

class _MenuPanel extends StatelessWidget {
  const _MenuPanel({
    required this.controller,
    required this.actions,
    required this.tree,
    required this.folder,
    required this.children,
    required this.depth,
    required this.openChildId,
  });

  final BookmarkMenuController controller;
  final BookmarkActions actions;
  final BookmarkTree tree;
  final BookmarkFolder folder;
  final List<BookmarkNode> children;
  final int depth;
  final String? openChildId;

  @override
  Widget build(BuildContext context) {
    final colors = context.bird;
    return MouseRegion(
      // Arriving keeps this menu, whatever was passed over on the way.
      onEnter: (_) => controller._hover?.cancel(),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onSecondaryTapDown: (details) => actions.showMenu(
          details.globalPosition,
          folderId: folder.id,
          beforeRun: controller.close,
        ),
        child: BirdPanel(
          radius: BirdRadius.menu,
          child: BookmarkDropArea(
            tree: tree,
            folderId: folder.id,
            store: actions.store,
            showLine: false,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const SizedBox(height: 4),
                  for (final node in children)
                    _MenuRow(
                      key: ValueKey(node.id),
                      controller: controller,
                      actions: actions,
                      tree: tree,
                      node: node,
                      depth: depth,
                      open: node.id == openChildId,
                    ),
                  if (children.isEmpty)
                    Container(
                      height: _rowHeight,
                      alignment: Alignment.center,
                      child: Text(
                        'Empty folder',
                        style: context.birdText(
                          color: colors.textSecondary,
                          size: BirdTextSize.small,
                        ),
                      ),
                    ),
                  // Room to drop something after the last row.
                  BookmarkDropArea(
                    tree: tree,
                    folderId: folder.id,
                    store: actions.store,
                    child: const SizedBox(height: 6),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _MenuRow extends StatelessWidget {
  const _MenuRow({
    super.key,
    required this.controller,
    required this.actions,
    required this.tree,
    required this.node,
    required this.depth,
    required this.open,
  });

  final BookmarkMenuController controller;
  final BookmarkActions actions;
  final BookmarkTree tree;
  final BookmarkNode node;
  final int depth;

  /// Whether this folder's menu is the one beside.
  final bool open;

  Rect _rect(BuildContext context) {
    final box = context.findRenderObject()! as RenderBox;
    return box.localToGlobal(Offset.zero) & box.size;
  }

  void _openFolder(BuildContext context) =>
      controller._openSubmenu(depth, node.id, _rect(context));

  void _hovered(BuildContext context) {
    if (draggedBookmark.value != null) return;
    controller._afterDelay(() {
      if (!context.mounted) return;
      if (node is BookmarkFolder) {
        _openFolder(context);
      } else {
        controller._closeAfter(depth);
      }
    });
  }

  void _activate(BuildContext context) {
    switch (node) {
      case BookmarkFolder():
        _openFolder(context);
      case final BookmarkLink link:
        // Read while the keys are still held.
        final where = bookmarkOpenInForClick();
        controller.close();
        actions.open(link, where);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.bird;
    final node = this.node;
    return BookmarkDraggable(
      node: node,
      child: BookmarkDropTarget(
        tree: tree,
        node: node,
        store: actions.store,
        onSpring: node is BookmarkFolder ? () => _openFolder(context) : null,
        child: MouseRegion(
          onEnter: (_) => _hovered(context),
          child: GestureDetector(
            onTertiaryTapUp: node is BookmarkLink
                ? (_) {
                    controller.close();
                    actions.open(node, BookmarkOpenIn.newBackgroundTab);
                  }
                : null,
            child: BirdPressable(
              onPressed: () => _activate(context),
              onSecondaryTapDown: (details) => actions.showMenu(
                details.globalPosition,
                node: node,
                beforeRun: controller.close,
              ),
              builder: (context, state) => BirdFocusRing(
                visible: state.focused,
                child: Container(
                  height: _rowHeight,
                  margin: const EdgeInsets.symmetric(horizontal: 4),
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  decoration: BoxDecoration(
                    color: state.pressed
                        ? colors.pressed
                        : (state.hovered || open ? colors.hover : null),
                    borderRadius: BorderRadius.circular(BirdRadius.control),
                  ),
                  child: Row(
                    children: [
                      BookmarkIcon(node),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          node.label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: context.birdText(size: BirdTextSize.small),
                        ),
                      ),
                      if (node is BookmarkFolder)
                        const BirdIcon(BirdGlyph.chevronRight, size: 10),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Closes the menus on a press outside them, and keeps it from what is under:
/// all but [hole], which stays live.
class _Barrier extends LeafRenderObjectWidget {
  const _Barrier({required this.hole, required this.onPressed});

  final Rect hole;
  final VoidCallback onPressed;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderBarrier(hole, onPressed);

  @override
  void updateRenderObject(BuildContext context, _RenderBarrier renderObject) {
    renderObject
      ..hole = hole
      ..onPressed = onPressed;
  }
}

class _RenderBarrier extends RenderBox {
  _RenderBarrier(this.hole, this.onPressed);

  Rect hole;
  VoidCallback onPressed;

  @override
  bool get sizedByParent => true;

  @override
  Size computeDryLayout(BoxConstraints constraints) => constraints.biggest;

  @override
  bool hitTestSelf(Offset position) => !hole.contains(position);

  @override
  void handleEvent(PointerEvent event, HitTestEntry entry) {
    if (event is PointerDownEvent) onPressed();
  }
}
