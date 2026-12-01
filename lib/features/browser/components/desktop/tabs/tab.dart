import 'package:bird_core/bird_core.dart';
import 'package:bird_ui/bird_ui.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:rubisco_browser/features/browser/components/desktop/tabs/tab_preview_popup.dart';
import 'package:rubisco_browser/features/browser/state/tab_actions.dart';
import 'package:ladybird/ladybird.dart';

enum BrowserTabVariant { horizontal, arcSidebar }

class BrowserTab extends ConsumerStatefulWidget {
  final int viewId;
  final bool selected;
  final void Function() onTabClosed;
  final BrowserTabVariant variant;
  final double minWidth;
  final double? width;
  final double? minHeight;

  const BrowserTab({
    super.key,
    required this.viewId,
    required this.selected,
    required this.onTabClosed,
    this.variant = BrowserTabVariant.horizontal,
    this.minWidth = 170,
    this.width,
    this.minHeight,
  });

  @override
  ConsumerState<BrowserTab> createState() => _BrowserTabState();
}

class _BrowserTabState extends ConsumerState<BrowserTab> {
  bool _isHovering = false;
  final GlobalKey _closeButtonKey = GlobalKey();
  final GlobalKey _audioButtonKey = GlobalKey();

  Widget _buildTabLeadingIcon(LadybirdController browserTab) {
    return ValueListenableBuilder<bool>(
      valueListenable: browserTab.isLoadingNotifier,
      builder: (context, isLoading, child) {
        if (isLoading) {
          return const Center(widthFactor: 1, child: BirdSpinner(size: 15));
        }

        return ValueListenableBuilder<dynamic>(
          valueListenable: browserTab.faviconNotifier,
          builder: (context, image, child) {
            if (image != null) {
              return RawImage(
                image: image,
                width: 16,
                height: 16,
                filterQuality: FilterQuality.high,
              );
            }
            return BirdIcon(
              BirdGlyph.globe,
              size: 16,
              color: context.bird.textSecondary,
            );
          },
        );
      },
    );
  }

  // The title runs out into the tab's own colour, as it does in Chrome and
  // Firefox, rather than ending in dots. A title that fits is not touched: the
  // fade is over the last stretch of the box only.
  static const double _titleFade = 22;

  Widget _buildTabTitle(LadybirdController browserTab) {
    return ValueListenableBuilder<String>(
      valueListenable: browserTab.titleNotifier,
      builder: (context, title, child) {
        return ShaderMask(
          blendMode: BlendMode.dstIn,
          shaderCallback: (bounds) {
            final fade = (_titleFade / bounds.width).clamp(0.0, 1.0);
            return LinearGradient(
              colors: const [
                Color(0xFFFFFFFF),
                Color(0xFFFFFFFF),
                Color(0x00FFFFFF),
              ],
              stops: [0, 1 - fade, 1],
            ).createShader(bounds);
          },
          child: Text(
            title,
            style: context.birdText(size: BirdTextSize.small),
            maxLines: 1,
            softWrap: false,
            overflow: TextOverflow.clip,
          ),
        );
      },
    );
  }

  // Whether the tab is playing audio, or has been silenced, with the switch
  // for it. Nothing shows while the tab is quiet and has not been muted.
  Widget _buildAudioIndicator(LadybirdController browserTab) {
    final indicators = LadybirdTabIndicators.instance;
    return ValueListenableBuilder<bool>(
      valueListenable: indicators.playingAudio(browserTab.viewId),
      builder: (context, playing, _) => ValueListenableBuilder<bool>(
        valueListenable: indicators.muted(browserTab.viewId),
        builder: (context, muted, _) {
          if (!playing && !muted) return const SizedBox.shrink();
          return Padding(
            key: _audioButtonKey,
            padding: const EdgeInsets.only(right: 2),
            child: BirdToolbarButton(
              glyph: muted ? BirdGlyph.speakerMuted : BirdGlyph.speaker,
              size: 22,
              iconSize: 13,
              tooltip: muted ? 'Unmute tab' : 'Mute tab',
              onPressed: () => indicators.toggleMuted(browserTab.viewId),
            ),
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final browserTab = ref.watch(browserTabProvider(widget.viewId));
    if (browserTab == null) return const SizedBox.shrink();

    final isSidebarVariant = widget.variant == BrowserTabVariant.arcSidebar;
    final showCloseButton = !isSidebarVariant || widget.selected || _isHovering;

    return TabPreviewHover(
      viewId: widget.viewId,
      selected: widget.selected,
      placement: isSidebarVariant
          ? TabPreviewPlacement.right
          : TabPreviewPlacement.below,
      child: _buildTab(context, browserTab, isSidebarVariant, showCloseButton),
    );
  }

  Widget _buildTab(
    BuildContext context,
    LadybirdController browserTab,
    bool isSidebarVariant,
    bool showCloseButton,
  ) {
    final colors = context.bird;

    return MouseRegion(
      onEnter: (_) {
        setState(() {
          _isHovering = true;
        });
      },
      onExit: (_) {
        setState(() {
          _isHovering = false;
        });
      },
      // Activate on press, not on release: the tab and its page then change on
      // the first frame after the button goes down, instead of on the first
      // frame after the click finishes (which is what made a switch feel a
      // frame behind -- the click's own duration, plus the up->frame hop).
      // Chrome behaves the same way; a drag that turns into a reorder simply
      // activates the tab it starts on.
      child: Listener(
        onPointerDown: (event) {
          if (event.buttons & kPrimaryMouseButton == 0) return;
          if (_isOverCloseButton(event.position)) return;
          _activate(context);
        },
        child: Semantics(
          button: true,
          selected: widget.selected,
          // For accessibility actions, which do not press a pointer.
          onTap: () => _activate(context),
          child: Container(
            width: widget.width,
            constraints: BoxConstraints(
              minWidth: widget.minWidth,
              minHeight: widget.minHeight ?? 32,
            ),
            // Room for the selected tab's shadow, which the strip would clip.
            margin: const EdgeInsets.all(1),
            decoration: BoxDecoration(
              color: widget.selected
                  ? colors.tabSelected
                  : (_isHovering ? colors.tabHover : null),
              borderRadius: BorderRadius.circular(BirdRadius.control),
              boxShadow: widget.selected
                  ? [BoxShadow(color: colors.tabShadow, blurRadius: 3)]
                  : null,
            ),
            child: Row(
              children: [
                const SizedBox(width: 9),
                _buildTabLeadingIcon(browserTab),
                const SizedBox(width: 8),
                Expanded(child: _buildTabTitle(browserTab)),
                const SizedBox(width: 4),
                _buildAudioIndicator(browserTab),
                IgnorePointer(
                  ignoring: !showCloseButton,
                  child: AnimatedOpacity(
                    duration: const Duration(milliseconds: 120),
                    curve: Curves.easeOut,
                    opacity: showCloseButton ? 1 : 0,
                    child: BirdToolbarButton(
                      key: _closeButtonKey,
                      glyph: BirdGlyph.close,
                      size: 22,
                      iconSize: 10,
                      onPressed: widget.onTabClosed,
                    ),
                  ),
                ),
                const SizedBox(width: 5),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // Whether a press landed on the close button, which is inside the tab and so
  // also inside the listener that activates the tab.
  bool _isOverCloseButton(Offset globalPosition) {
    // The mute switch is on the tab too, and switching it is not choosing the
    // tab.
    for (final key in [_closeButtonKey, _audioButtonKey]) {
      final box = key.currentContext?.findRenderObject();
      if (box is! RenderBox || !box.hasSize) continue;
      if ((box.localToGlobal(Offset.zero) & box.size).contains(
        globalPosition,
      )) {
        return true;
      }
    }
    return false;
  }

  void _activate(BuildContext context) {
    if (widget.selected) return;
    HapticFeedback.lightImpact();
    BrowserTabActions.showTab(context, widget.viewId);
  }
}
