import 'dart:async';

import 'package:bird_core/bird_core.dart';
import 'package:bird_ui/bird_ui.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:rubisco_browser/features/bookmarks/bookmark_icon.dart';

/// How far the pointer goes before a press is a drag and not a click.
const double _dragSlop = 6;

/// How long a drag rests on a folder before the folder opens.
const Duration _springDelay = Duration(milliseconds: 450);

/// A bookmark or folder on its way somewhere.
class BookmarkDragData {
  const BookmarkDragData(this.id);

  final String id;
}

/// Whether something is being dragged, which menus have to know: what the
/// pointer passes over then is not being pointed at.
final ValueNotifier<String?> draggedBookmark = ValueNotifier(null);

/// Lets [child] be picked up. A click stays a click: see [_dragSlop].
class BookmarkDraggable extends StatelessWidget {
  const BookmarkDraggable({super.key, required this.node, required this.child});

  final BookmarkNode node;
  final Widget child;

  void _finished() => draggedBookmark.value = null;

  @override
  Widget build(BuildContext context) {
    final colors = context.bird;
    return _Draggable(
      data: BookmarkDragData(node.id),
      rootOverlay: true,
      dragAnchorStrategy: pointerDragAnchorStrategy,
      onDragStarted: () => draggedBookmark.value = node.id,
      onDragCompleted: _finished,
      onDraggableCanceled: (_, _) => _finished(),
      childWhenDragging: Opacity(opacity: 0.4, child: child),
      feedback: BirdTheme(
        colors: colors,
        // Clear of the pointer, so that what is under it can be seen.
        child: Padding(
          padding: const EdgeInsets.only(left: 12, top: 8),
          child: _DragChip(node),
        ),
      ),
      child: child,
    );
  }
}

class _DragChip extends StatelessWidget {
  const _DragChip(this.node);

  final BookmarkNode node;

  @override
  Widget build(BuildContext context) {
    final colors = context.bird;
    return Container(
      height: 24,
      constraints: const BoxConstraints(maxWidth: 220),
      padding: const EdgeInsets.symmetric(horizontal: 8),
      decoration: BoxDecoration(
        color: colors.panel,
        border: Border.all(color: colors.panelBorder),
        borderRadius: BorderRadius.circular(BirdRadius.control),
        boxShadow: [
          BoxShadow(
            color: colors.shadow,
            blurRadius: 8,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          BookmarkIcon(node),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              node.label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: context.birdText(size: BirdTextSize.small),
            ),
          ),
        ],
      ),
    );
  }
}

// Flutter's own starts a drag from a mouse that has moved a single point, which
// makes clicks go missing.
class _Draggable extends Draggable<BookmarkDragData> {
  const _Draggable({
    required super.child,
    required super.feedback,
    super.data,
    super.rootOverlay,
    super.dragAnchorStrategy,
    super.onDragStarted,
    super.onDragCompleted,
    super.onDraggableCanceled,
    super.childWhenDragging,
  });

  @override
  MultiDragGestureRecognizer createRecognizer(
    GestureMultiDragStartCallback onStart,
  ) => _SlopDragRecognizer(
    allowedButtonsFilter: (buttons) => buttons == kPrimaryButton,
  )..onStart = onStart;
}

class _SlopDragRecognizer extends MultiDragGestureRecognizer {
  _SlopDragRecognizer({super.allowedButtonsFilter}) : super(debugOwner: null);

  @override
  MultiDragPointerState createNewPointerState(PointerDownEvent event) =>
      _SlopPointerState(event.position, event.kind, gestureSettings);

  @override
  String get debugDescription => 'bookmark drag';
}

class _SlopPointerState extends MultiDragPointerState {
  _SlopPointerState(super.initialPosition, super.kind, super.gestureSettings);

  @override
  void checkForResolutionAfterMove() {
    if (pendingDelta!.distance > _dragSlop) {
      resolve(GestureDisposition.accepted);
    }
  }

  @override
  void accepted(GestureMultiDragStartCallback starter) {
    starter(initialPosition);
  }
}

/// Where on something a drag would be dropped.
enum BookmarkDropZone { before, into, after }

/// Takes what is dragged onto [child], which shows [node]: beside it, or, for a
/// folder, into it.
class BookmarkDropTarget extends StatefulWidget {
  const BookmarkDropTarget({
    super.key,
    required this.tree,
    required this.node,
    required this.store,
    required this.child,
    this.axis = Axis.vertical,
    this.intoOnly = false,
    this.onSpring,
  });

  final BookmarkTree tree;
  final BookmarkNode node;
  final BookmarkStore store;
  final Widget child;

  /// Which way the things beside this one run.
  final Axis axis;

  /// For a folder shown where it cannot be reordered, as in a tree of them.
  final bool intoOnly;

  /// Called when a drag rests on a folder, to open it.
  final VoidCallback? onSpring;

  @override
  State<BookmarkDropTarget> createState() => _BookmarkDropTargetState();
}

class _BookmarkDropTargetState extends State<BookmarkDropTarget> {
  BookmarkDropZone? _zone;
  Timer? _spring;
  EdgeDraggingAutoScroller? _scroller;

  @override
  void dispose() {
    _spring?.cancel();
    _scroller?.stopAutoScroll();
    super.dispose();
  }

  BookmarkDropZone _zoneAt(Offset global) {
    final node = widget.node;
    if (widget.intoOnly) return BookmarkDropZone.into;
    final box = context.findRenderObject()! as RenderBox;
    final local = box.globalToLocal(global);
    final along = widget.axis == Axis.horizontal
        ? local.dx / box.size.width
        : local.dy / box.size.height;
    if (node is BookmarkFolder) {
      if (along < 0.25) return BookmarkDropZone.before;
      if (along > 0.75) return BookmarkDropZone.after;
      return BookmarkDropZone.into;
    }
    return along < 0.5 ? BookmarkDropZone.before : BookmarkDropZone.after;
  }

  /// Where a drop in [zone] would put [id], or null where it cannot go.
  ({String folderId, String? beforeId})? _destination(
    String id,
    BookmarkDropZone zone,
  ) {
    final tree = widget.tree;
    final node = widget.node;
    if (id == node.id) return null;
    if (zone == BookmarkDropZone.into) {
      return tree.canMove(id, node.id)
          ? (folderId: node.id, beforeId: null)
          : null;
    }
    final parent = tree.parentOf(node.id);
    if (parent == null || !tree.canMove(id, parent.id)) return null;
    return (
      folderId: parent.id,
      beforeId: zone == BookmarkDropZone.before
          ? node.id
          : tree.idAfter(parent.id, node.id, skipping: id),
    );
  }

  void _autoScroll(Offset global) {
    final scrollable = Scrollable.maybeOf(context);
    if (scrollable == null) return;
    if (_scroller?.scrollable != scrollable) {
      _scroller = EdgeDraggingAutoScroller(scrollable, velocityScalar: 20);
    }
    _scroller!.startAutoScrollIfNecessary(
      Rect.fromCenter(center: global, width: 1, height: 48),
    );
  }

  void _moved(DragTargetDetails<BookmarkDragData> details) {
    _autoScroll(details.offset);
    var zone = _zoneAt(details.offset) as BookmarkDropZone?;
    if (_destination(details.data.id, zone!) == null) zone = null;
    final springs = zone == BookmarkDropZone.into && widget.onSpring != null;
    if (!springs) {
      _spring?.cancel();
      _spring = null;
    } else {
      _spring ??= Timer(_springDelay, () {
        if (mounted) widget.onSpring!();
      });
    }
    if (zone != _zone) setState(() => _zone = zone);
  }

  void _left() {
    _spring?.cancel();
    _spring = null;
    _scroller?.stopAutoScroll();
    if (mounted && _zone != null) setState(() => _zone = null);
  }

  void _dropped(DragTargetDetails<BookmarkDragData> details) {
    final id = details.data.id;
    final to = _destination(id, _zoneAt(details.offset));
    _left();
    if (to != null) {
      widget.store.move(id, folderId: to.folderId, beforeId: to.beforeId);
    }
  }

  @override
  Widget build(BuildContext context) {
    return DragTarget<BookmarkDragData>(
      // Taken even where nothing would happen, or the blank space around would
      // take it instead, and a drop on itself would send it to the end.
      onWillAcceptWithDetails: (_) => true,
      onMove: _moved,
      onLeave: (_) => _left(),
      onAcceptWithDetails: _dropped,
      builder: (context, _, _) => CustomPaint(
        foregroundPainter: _zone == null
            ? null
            : _DropPainter(_zone!, widget.axis, context.bird.accent),
        child: widget.child,
      ),
    );
  }
}

/// The blank space of a folder, which takes what is dropped at its end.
class BookmarkDropArea extends StatefulWidget {
  const BookmarkDropArea({
    super.key,
    required this.tree,
    required this.folderId,
    required this.store,
    required this.child,
    this.axis = Axis.vertical,
    this.showLine = true,
    this.onSpring,
  });

  final BookmarkTree tree;
  final String folderId;
  final BookmarkStore store;
  final Widget child;
  final Axis axis;

  /// Whether to draw where it would go: at the start of this space.
  final bool showLine;

  /// Called when a drag rests here.
  final VoidCallback? onSpring;

  @override
  State<BookmarkDropArea> createState() => _BookmarkDropAreaState();
}

class _BookmarkDropAreaState extends State<BookmarkDropArea> {
  bool _over = false;
  Timer? _spring;

  @override
  void dispose() {
    _spring?.cancel();
    super.dispose();
  }

  void _set(bool over) {
    if (!over) {
      _spring?.cancel();
      _spring = null;
    } else if (widget.onSpring != null) {
      _spring ??= Timer(_springDelay, () {
        if (mounted) widget.onSpring!();
      });
    }
    if (mounted && _over != over) setState(() => _over = over);
  }

  @override
  Widget build(BuildContext context) {
    return DragTarget<BookmarkDragData>(
      onWillAcceptWithDetails: (details) =>
          widget.tree.canMove(details.data.id, widget.folderId),
      onMove: (_) => _set(true),
      onLeave: (_) => _set(false),
      onAcceptWithDetails: (details) {
        _set(false);
        widget.store.move(details.data.id, folderId: widget.folderId);
      },
      builder: (context, _, _) => CustomPaint(
        foregroundPainter: _over && widget.showLine
            ? _DropPainter(
                BookmarkDropZone.before,
                widget.axis,
                context.bird.accent,
              )
            : null,
        child: widget.child,
      ),
    );
  }
}

class _DropPainter extends CustomPainter {
  const _DropPainter(this.zone, this.axis, this.color);

  final BookmarkDropZone zone;
  final Axis axis;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = color;
    if (zone == BookmarkDropZone.into) {
      final shape = RRect.fromRectAndRadius(
        (Offset.zero & size).deflate(1),
        const Radius.circular(BirdRadius.control),
      );
      canvas
        ..drawRRect(shape, Paint()..color = color.withValues(alpha: 0.18))
        ..drawRRect(
          shape,
          paint
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.5,
        );
      return;
    }
    final after = zone == BookmarkDropZone.after;
    canvas.drawRect(
      axis == Axis.horizontal
          ? Rect.fromLTWH(after ? size.width - 2 : 0, 0, 2, size.height)
          : Rect.fromLTWH(0, after ? size.height - 2 : 0, size.width, 2),
      paint,
    );
  }

  @override
  bool shouldRepaint(_DropPainter old) =>
      old.zone != zone || old.axis != axis || old.color != color;
}
