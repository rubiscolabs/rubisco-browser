import 'dart:math' as math;

import 'package:bird_core/bird_core.dart';
import 'package:bird_ui/bird_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:ladybird/ladybird.dart';
import 'package:rubisco_browser/features/bookmarks/bookmark_actions.dart';
import 'package:rubisco_browser/features/bookmarks/bookmark_drag.dart';
import 'package:rubisco_browser/features/bookmarks/bookmark_icon.dart';
import 'package:rubisco_browser/features/bookmarks/bookmark_menu.dart';
import 'package:rubisco_browser/features/browser/state/omnibox_state.dart';

const double _barHeight = 24;
const double _gap = 2;
const double _maxItemWidth = 190;
const double _iconSize = 14;
const double _iconGap = 6;
const double _itemPadding = 6;
const double _overflowWidth = 24;

/// The row of bookmarks and folders under the address. What does not fit is in
/// the menu at its end.
class BookmarksBar extends ConsumerStatefulWidget {
  const BookmarksBar({super.key, required this.tab, required this.onNavigate});

  final LadybirdController tab;
  final ValueChanged<String> onNavigate;

  @override
  ConsumerState<BookmarksBar> createState() => _BookmarksBarState();
}

class _BookmarksBarState extends ConsumerState<BookmarksBar> {
  final BookmarkMenuController _menus = BookmarkMenuController();
  final GlobalKey _barKey = GlobalKey();

  late BookmarkActions _actions;

  @override
  void didUpdateWidget(BookmarksBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.tab != widget.tab) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _menus.close();
      });
    }
  }

  @override
  void dispose() {
    _menus.dispose();
    super.dispose();
  }

  double _widthOf(BuildContext context, BookmarkNode node, TextStyle style) {
    final painter = TextPainter(
      text: TextSpan(text: node.label, style: style),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
    )..layout();
    final width = painter.width;
    painter.dispose();
    return math.min(
      _maxItemWidth,
      (width + _itemPadding * 2 + _iconSize + _iconGap).ceilToDouble() + 1,
    );
  }

  /// The widths of the first items that fit in [room].
  List<double> _fit(
    BuildContext context,
    List<BookmarkNode> nodes,
    double room,
  ) {
    final style = context.birdText(size: BirdTextSize.small);
    final widths = <double>[];
    var used = 0.0;
    for (final node in nodes) {
      final width = _widthOf(context, node, style);
      if (used + width + _gap > room) break;
      used += width + _gap;
      widths.add(width);
    }
    if (widths.length == nodes.length) return widths;
    // Something is left over, so the button that holds it needs room too.
    while (widths.isNotEmpty && used + _overflowWidth > room) {
      used -= widths.removeLast() + _gap;
    }
    return widths;
  }

  @override
  Widget build(BuildContext context) {
    final tree = ref.watch(
      browserOmniboxProvider.select((state) => state.bookmarkTree),
    );
    _actions = BookmarkActions(
      context: context,
      tab: widget.tab,
      navigate: widget.onNavigate,
    );
    final nodes = tree.root.children;

    return OverlayPortal(
      controller: _menus.portal,
      overlayChildBuilder: (_) => BookmarkMenuLayer(
        controller: _menus,
        actions: _actions,
        barKey: _barKey,
      ),
      child: SizedBox(
        key: _barKey,
        height: _barHeight,
        width: double.infinity,
        // A press on the bar's blank space puts the menus away; one on an
        // item is the item's to answer.
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: _menus.close,
          onSecondaryTapDown: (details) {
            _menus.close();
            _actions.showMenu(details.globalPosition);
          },
          child: LayoutBuilder(
            builder: (context, constraints) {
              final widths = _fit(context, nodes, constraints.maxWidth);
              _menus.barLaidOut(visible: widths.length, total: nodes.length);
              return ListenableBuilder(
                listenable: _menus,
                builder: (context, _) => Row(
                  children: [
                    for (var i = 0; i < widths.length; i++)
                      Padding(
                        key: ValueKey(nodes[i].id),
                        padding: const EdgeInsets.only(right: _gap),
                        child: SizedBox(
                          width: widths[i],
                          child: _BarItem(
                            tree: tree,
                            node: nodes[i],
                            menus: _menus,
                            actions: _actions,
                          ),
                        ),
                      ),
                    Expanded(
                      child: BookmarkDropArea(
                        tree: tree,
                        folderId: kBookmarkRootId,
                        store: _actions.store,
                        axis: Axis.horizontal,
                        child: const SizedBox.expand(),
                      ),
                    ),
                    if (widths.length < nodes.length)
                      _OverflowButton(
                        tree: tree,
                        menus: _menus,
                        actions: _actions,
                      ),
                  ],
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}

Rect _rectOf(BuildContext context) {
  final box = context.findRenderObject()! as RenderBox;
  return box.localToGlobal(Offset.zero) & box.size;
}

class _BarItem extends StatelessWidget {
  const _BarItem({
    required this.tree,
    required this.node,
    required this.menus,
    required this.actions,
  });

  final BookmarkTree tree;
  final BookmarkNode node;
  final BookmarkMenuController menus;
  final BookmarkActions actions;

  void _openFolder(BuildContext context) =>
      menus.open(node.id, _rectOf(context));

  void _activate(BuildContext context) {
    switch (node) {
      case BookmarkFolder():
        menus.openFolderId == node.id ? menus.close() : _openFolder(context);
      case final BookmarkLink link:
        // Read while the keys are still held.
        final where = bookmarkOpenInForClick();
        menus.close();
        actions.open(link, where);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.bird;
    final node = this.node;
    final open = menus.openFolderId == node.id;

    return BookmarkDraggable(
      node: node,
      child: BookmarkDropTarget(
        tree: tree,
        node: node,
        store: actions.store,
        axis: Axis.horizontal,
        onSpring: node is BookmarkFolder ? () => _openFolder(context) : null,
        child: MouseRegion(
          // With one menu open, passing over another folder opens it instead,
          // as along a menu bar.
          onEnter: (_) {
            if (node is BookmarkFolder &&
                menus.isOpen &&
                !open &&
                draggedBookmark.value == null) {
              _openFolder(context);
            }
          },
          child: GestureDetector(
            onTertiaryTapUp: node is BookmarkLink
                ? (_) {
                    menus.close();
                    actions.open(node, BookmarkOpenIn.newBackgroundTab);
                  }
                : null,
            child: BirdTooltip(
              message: node is BookmarkLink && !menus.isOpen ? node.url : '',
              child: BirdPressable(
                onPressed: () => _activate(context),
                onSecondaryTapDown: (details) {
                  menus.close();
                  actions.showMenu(details.globalPosition, node: node);
                },
                builder: (context, state) => BirdFocusRing(
                  visible: state.focused,
                  child: Container(
                    height: _barHeight,
                    padding: const EdgeInsets.symmetric(
                      horizontal: _itemPadding,
                    ),
                    decoration: BoxDecoration(
                      color: state.pressed || open
                          ? colors.pressed
                          : (state.hovered ? colors.hover : null),
                      borderRadius: BorderRadius.circular(BirdRadius.control),
                    ),
                    child: Row(
                      children: [
                        BookmarkIcon(node, size: _iconSize),
                        const SizedBox(width: _iconGap),
                        Expanded(
                          child: Text(
                            node.label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: context.birdText(size: BirdTextSize.small),
                          ),
                        ),
                      ],
                    ),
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

class _OverflowButton extends StatelessWidget {
  const _OverflowButton({
    required this.tree,
    required this.menus,
    required this.actions,
  });

  final BookmarkTree tree;
  final BookmarkMenuController menus;
  final BookmarkActions actions;

  @override
  Widget build(BuildContext context) {
    void open() => menus.openOverflow(_rectOf(context));

    return BookmarkDropArea(
      tree: tree,
      folderId: kBookmarkRootId,
      store: actions.store,
      showLine: false,
      onSpring: open,
      child: MouseRegion(
        onEnter: (_) {
          if (menus.isOpen &&
              !menus.isOverflowOpen &&
              draggedBookmark.value == null) {
            open();
          }
        },
        child: BirdToolbarButton(
          glyph: BirdGlyph.chevronsRight,
          size: _overflowWidth,
          iconSize: 12,
          active: menus.isOverflowOpen,
          tooltip: menus.isOpen ? '' : 'More bookmarks',
          onPressed: () => menus.isOverflowOpen ? menus.close() : open(),
        ),
      ),
    );
  }
}
