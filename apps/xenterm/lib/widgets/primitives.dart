/// Shared UI primitives.
///
/// Every screen used to grow its own card, hover row, switch, dropdown, action
/// button or empty state. They looked almost-but-not-quite the same, and the
/// light theme broke wherever a widget had baked in a dark hex value. This file
/// is the single implementation for those patterns: screens compose these
/// widgets and read colours from [XtColors], so a change here reaches the whole
/// app at once.
library;

import 'dart:math' as math;

import 'package:flutter/services.dart'
    show HapticFeedback, KeyDownEvent, KeyRepeatEvent, LogicalKeyboardKey;
import 'package:shadcn_flutter/shadcn_flutter.dart';

import '../l10n/app_language.dart';
import '../platform/platform.dart';
import '../theme/app_theme.dart';

/// A surface card: theme surface fill, hairline border and [XtRadius.card].
///
/// [interactive] adds the shared hover wash and a click cursor; [onTap] alone
/// is enough to opt into that behaviour.
class XtCard extends StatefulWidget {
  final Widget child;
  final EdgeInsetsGeometry padding;
  final EdgeInsetsGeometry? margin;
  final double radius;
  final bool border;
  final bool interactive;
  final Color? color;
  final VoidCallback? onTap;

  const XtCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(16),
    this.margin,
    this.radius = XtRadius.card,
    this.border = true,
    this.interactive = false,
    this.color,
    this.onTap,
  });

  @override
  State<XtCard> createState() => _XtCardState();
}

class _XtCardState extends State<XtCard> {
  bool _hovering = false;

  @override
  Widget build(BuildContext context) {
    final fill = widget.color ?? XtColors.surface(context);
    final hovered = widget.onTap != null || widget.interactive;
    final background = hovered && _hovering
        ? Color.alphaBlend(XtColors.hover(context), fill)
        : fill;
    final card = Container(
      margin: widget.margin,
      padding: widget.padding,
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(widget.radius),
        border: widget.border
            ? Border.all(color: XtColors.hairline(context))
            : null,
      ),
      child: widget.child,
    );
    if (!hovered) return card;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovering = true),
      onExit: (_) => setState(() => _hovering = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: card,
      ),
    );
  }
}

/// A bold section title above a group of content.
class XtSectionTitle extends StatelessWidget {
  final String text;
  final EdgeInsetsGeometry padding;

  const XtSectionTitle(
    this.text, {
    super.key,
    this.padding = const EdgeInsets.fromLTRB(32, 16, 0, 12),
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: padding,
      child: Text(
        text,
        style: theme.typography.bold.copyWith(
          fontSize: 18,
          color: XtColors.textPrimary(context),
        ),
      ),
    );
  }
}

/// A panel/header strip: optional leading glyph, a 16px semibold title and
/// trailing actions, on a chrome surface with a hairline bottom border.
class XtPanelHeader extends StatelessWidget {
  final String title;
  final IconData? leading;
  final List<Widget> actions;
  final double height;
  final EdgeInsetsGeometry padding;

  const XtPanelHeader({
    super.key,
    required this.title,
    this.leading,
    this.actions = const [],
    this.height = XtMetrics.headerHeight,
    this.padding = const EdgeInsets.only(left: 15, right: 10),
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      height: height,
      padding: padding,
      decoration: BoxDecoration(
        color: XtColors.surface(context),
        border: Border(bottom: BorderSide(color: XtColors.hairline(context))),
      ),
      child: Row(
        children: [
          if (leading != null) ...[
            Icon(leading, size: 16, color: XtColors.textSecondary(context)),
            const SizedBox(width: 8),
          ],
          Expanded(
            child: Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.typography.semiBold.copyWith(
                fontSize: 16,
                color: XtColors.textPrimary(context),
              ),
            ),
          ),
          ...actions,
        ],
      ),
    );
  }
}

/// The visual weight of an [XtActionButton].
enum XtActionVariant {
  /// Accent fill: the one primary action on a surface.
  primary,

  /// Filled secondary action.
  secondary,

  /// Text/icon action that only gains a background on hover.
  ghost,

  /// Destructive text action.
  danger,
}

/// One action button for toolbars, cards and headers.
///
/// Replaces the per-screen `_HeaderButton`, `_CardAction`, `_ToolAction`,
/// `_PanelAction` and `GhostAction` copies, which differed only in shade.
class XtActionButton extends StatefulWidget {
  final IconData? icon;
  final String? label;
  final VoidCallback? onPressed;
  final XtActionVariant variant;
  final double height;
  final double iconSize;
  final EdgeInsetsGeometry? padding;
  final String? tooltip;
  final bool expand;

  const XtActionButton({
    super.key,
    this.icon,
    this.label,
    this.onPressed,
    this.variant = XtActionVariant.ghost,
    this.height = XtMetrics.controlHeight,
    this.iconSize = 15,
    this.padding,
    this.tooltip,
    this.expand = false,
  });

  @override
  State<XtActionButton> createState() => _XtActionButtonState();
}

class _XtActionButtonState extends State<XtActionButton> {
  bool _hovering = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final enabled = widget.onPressed != null;
    final (fill, fg) = switch (widget.variant) {
      XtActionVariant.primary => (
        enabled
            ? XtColors.accent(context)
            : Color.alphaBlend(
                XtColors.hover(context),
                XtColors.accent(context),
              ),
        XtColors.onAccent(context),
      ),
      XtActionVariant.secondary => (
        _hovering && enabled
            ? XtColors.hoverStrong(context)
            : XtColors.field(context),
        enabled
            ? XtColors.textPrimary(context)
            : XtColors.textDisabled(context),
      ),
      XtActionVariant.danger => (
        _hovering && enabled
            ? XtColors.dangerTint(context)
            : Colors.transparent,
        enabled ? XtColors.dangerText(context) : XtColors.textDisabled(context),
      ),
      XtActionVariant.ghost => (
        _hovering && enabled ? XtColors.hover(context) : Colors.transparent,
        enabled
            ? XtColors.textSecondary(context)
            : XtColors.textDisabled(context),
      ),
    };
    final radius = BorderRadius.circular(XtRadius.card);
    final content = Container(
      height: widget.height,
      padding:
          widget.padding ??
          EdgeInsets.symmetric(horizontal: widget.label == null ? 10 : 12),
      decoration: BoxDecoration(color: fill, borderRadius: radius),
      child: Row(
        mainAxisSize: widget.expand ? MainAxisSize.max : MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          if (widget.icon != null)
            Icon(widget.icon, size: widget.iconSize, color: fg),
          if (widget.icon != null && widget.label != null)
            const SizedBox(width: 8),
          if (widget.label != null)
            Flexible(
              child: Text(
                widget.label!,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.typography.medium.copyWith(
                  fontSize: 13.5,
                  color: fg,
                ),
              ),
            ),
        ],
      ),
    );
    Widget target = MouseRegion(
      cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
      onEnter: (_) => setState(() => _hovering = true),
      onExit: (_) => setState(() => _hovering = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onPressed,
        child: AnimatedContainer(
          duration: XtMotion.micro,
          curve: XtMotion.easeOut,
          child: content,
        ),
      ),
    );
    if (widget.tooltip != null) {
      target = Tooltip(tooltip: (_) => Text(widget.tooltip!), child: target);
    }
    return target;
  }
}

/// A square icon-only button with the shared hover chip.
class XtIconButton extends StatefulWidget {
  final IconData icon;
  final VoidCallback? onPressed;
  final String? tooltip;
  final double size;
  final double iconSize;
  final bool selected;

  const XtIconButton({
    super.key,
    required this.icon,
    this.onPressed,
    this.tooltip,
    this.size = 32,
    this.iconSize = 15,
    this.selected = false,
  });

  @override
  State<XtIconButton> createState() => _XtIconButtonState();
}

class _XtIconButtonState extends State<XtIconButton> {
  bool _hovering = false;

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onPressed != null;
    final background = widget.selected
        ? XtColors.selected(context)
        : (_hovering && enabled ? XtColors.hover(context) : Colors.transparent);
    final fg = enabled
        ? (widget.selected
              ? XtColors.textPrimary(context)
              : XtColors.textSecondary(context))
        : XtColors.textDisabled(context);
    Widget target = MouseRegion(
      cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
      onEnter: (_) => setState(() => _hovering = true),
      onExit: (_) => setState(() => _hovering = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onPressed,
        child: AnimatedContainer(
          duration: XtMotion.micro,
          curve: XtMotion.easeOut,
          width: widget.size,
          height: widget.size,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: background,
            borderRadius: BorderRadius.circular(XtRadius.card),
          ),
          child: Icon(widget.icon, size: widget.iconSize, color: fg),
        ),
      ),
    );
    if (widget.tooltip != null) {
      target = Tooltip(tooltip: (_) => Text(widget.tooltip!), child: target);
    }
    return target;
  }
}

/// The single switch, matching MIUIX's default geometry: a 49×28 track, a
/// 4px inset and a 20px thumb (thumb travel 49 − 4 − 20 − 4 = 21px).
///
/// MIUIX draws no border or shadow here, so neither does this one: the track
/// is a plain capsule and the thumb a plain circle. Hovering or pressing
/// scales the thumb to 1.127 (MIUIX's `ThumbScaleSpring` value), and a
/// disabled switch drops to half opacity instead of swapping to a muddy
/// colour.
class XtSwitch extends StatefulWidget {
  /// Track width.
  static const double width = 49;

  /// Track height.
  static const double height = 28;

  /// Thumb diameter.
  static const double thumbSize = 20;

  /// Inset between the track edge and the thumb.
  static const double trackPadding = 4;

  final bool value;
  final ValueChanged<bool>? onChanged;

  const XtSwitch({super.key, required this.value, this.onChanged});

  @override
  State<XtSwitch> createState() => _XtSwitchState();
}

class _XtSwitchState extends State<XtSwitch> {
  bool _hovering = false;
  bool _pressing = false;

  bool get _enabled => widget.onChanged != null;

  void _setHovering(bool value) {
    if (_hovering != value) setState(() => _hovering = value);
  }

  void _setPressing(bool value) {
    if (_pressing != value) setState(() => _pressing = value);
  }

  @override
  Widget build(BuildContext context) {
    final enabled = _enabled;
    final track = widget.value
        ? (enabled ? XtColors.accent(context) : XtColors.textDisabled(context))
        : XtColors.selected(context);
    final thumb = XtColors.onAccent(context);
    // MIUIX scales the thumb up while the switch is hovered or pressed; the
    // track itself keeps its size, so the control never shifts the row.
    final thumbScale = enabled && (_hovering || _pressing) ? 1.127 : 1.0;
    return Opacity(
      opacity: enabled ? 1 : 0.5,
      child: MouseRegion(
        cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
        onEnter: (_) => _setHovering(true),
        onExit: (_) => _setHovering(false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: enabled ? (_) => _setPressing(true) : null,
          onTapUp: enabled ? (_) => _setPressing(false) : null,
          onTapCancel: enabled ? () => _setPressing(false) : null,
          onTap: enabled ? () => widget.onChanged!(!widget.value) : null,
          child: SizedBox(
            width: XtSwitch.width,
            height: XtSwitch.height,
            child: Stack(
              children: [
                Positioned.fill(
                  child: AnimatedContainer(
                    duration: XtMotion.micro,
                    curve: XtMotion.easeOut,
                    decoration: BoxDecoration(
                      color: track,
                      borderRadius: BorderRadius.circular(XtSwitch.height / 2),
                    ),
                  ),
                ),
                Positioned.fill(
                  child: Padding(
                    padding: const EdgeInsets.all(XtSwitch.trackPadding),
                    child: AnimatedAlign(
                      duration: XtMotion.micro,
                      curve: XtMotion.easeOut,
                      alignment: widget.value
                          ? Alignment.centerRight
                          : Alignment.centerLeft,
                      child: AnimatedScale(
                        duration: XtMotion.micro,
                        curve: XtMotion.easeOut,
                        scale: thumbScale,
                        child: Container(
                          key: const ValueKey('xt-switch-thumb'),
                          width: XtSwitch.thumbSize,
                          height: XtSwitch.thumbSize,
                          decoration: BoxDecoration(
                            color: thumb,
                            shape: BoxShape.circle,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// A settings row: label (and optional description) on the left, switch on the
/// right.
class XtSwitchRow extends StatelessWidget {
  final String label;
  final String? description;
  final bool value;
  final ValueChanged<bool>? onChanged;

  const XtSwitchRow({
    super.key,
    required this.label,
    required this.value,
    this.onChanged,
    this.description,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  AppLanguage.tr(context, label),
                  style: theme.typography.medium.copyWith(
                    fontSize: 13,
                    color: XtColors.textPrimary(context),
                  ),
                ),
              ),
              XtSwitch(value: value, onChanged: onChanged),
            ],
          ),
          if (description != null) ...[
            const SizedBox(height: 4),
            Text(
              AppLanguage.tr(context, description!),
              style: theme.typography.normal.copyWith(
                fontSize: 13,
                color: XtColors.textTertiary(context),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// A list/tab/rail row with the shared hover and selection washes.
class XtHoverRow extends StatefulWidget {
  final Widget child;
  final VoidCallback? onTap;
  final bool selected;
  final EdgeInsetsGeometry padding;
  final EdgeInsetsGeometry? margin;
  final double? height;
  final double radius;
  final bool enabled;

  const XtHoverRow({
    super.key,
    required this.child,
    this.onTap,
    this.selected = false,
    this.padding = const EdgeInsets.symmetric(horizontal: 10),
    this.margin,
    this.height,
    this.radius = XtRadius.card,
    this.enabled = true,
  });

  @override
  State<XtHoverRow> createState() => _XtHoverRowState();
}

class _XtHoverRowState extends State<XtHoverRow> {
  bool _hovering = false;

  @override
  Widget build(BuildContext context) {
    final background = widget.selected
        ? XtColors.selected(context)
        : (_hovering && widget.enabled && widget.onTap != null
              ? XtColors.hover(context)
              : Colors.transparent);
    return MouseRegion(
      cursor: widget.onTap == null
          ? SystemMouseCursors.basic
          : SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovering = true),
      onExit: (_) => setState(() => _hovering = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.enabled ? widget.onTap : null,
        child: AnimatedContainer(
          duration: XtMotion.micro,
          curve: XtMotion.easeOut,
          height: widget.height,
          margin: widget.margin,
          padding: widget.padding,
          decoration: BoxDecoration(
            color: background,
            borderRadius: BorderRadius.circular(widget.radius),
          ),
          child: widget.child,
        ),
      ),
    );
  }
}

/// One row inside an [XtMenuPopup].
class XtMenuEntry extends StatefulWidget {
  final IconData? icon;
  final String label;
  final VoidCallback? onTap;
  final bool selected;
  final bool danger;
  final Widget? trailing;

  const XtMenuEntry({
    super.key,
    this.icon,
    required this.label,
    this.onTap,
    this.selected = false,
    this.danger = false,
    this.trailing,
  });

  @override
  State<XtMenuEntry> createState() => _XtMenuEntryState();
}

class _XtMenuEntryState extends State<XtMenuEntry> {
  bool _hovering = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final enabled = widget.onTap != null;
    final fg = widget.danger
        ? (enabled
              ? XtColors.dangerText(context)
              : XtColors.textDisabled(context))
        : (enabled
              ? XtColors.textPrimary(context)
              : XtColors.textDisabled(context));
    return MouseRegion(
      cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
      onEnter: (_) => setState(() => _hovering = true),
      onExit: (_) => setState(() => _hovering = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: enabled ? widget.onTap : null,
        child: AnimatedContainer(
          duration: XtMotion.micro,
          curve: XtMotion.easeOut,
          height: 40,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          decoration: BoxDecoration(
            color: widget.selected
                ? XtColors.selected(context)
                : (_hovering && enabled
                      ? XtColors.hover(context)
                      : Colors.transparent),
            borderRadius: BorderRadius.circular(XtRadius.menu),
          ),
          child: Row(
            children: [
              if (widget.icon != null) ...[
                Icon(widget.icon, size: 16, color: fg),
                const SizedBox(width: 10),
              ],
              Expanded(
                child: Text(
                  widget.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.typography.normal.copyWith(
                    fontSize: 13.5,
                    color: fg,
                  ),
                ),
              ),
              if (widget.trailing != null) ...[
                const SizedBox(width: 8),
                widget.trailing!,
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// The popup surface shared by every dropdown, split-button menu and overflow
/// menu.
class XtMenuPopup extends StatelessWidget {
  final List<Widget> children;
  final double? width;
  final double minWidth;
  final double? maxHeight;
  final EdgeInsetsGeometry padding;

  const XtMenuPopup({
    super.key,
    required this.children,
    this.width,
    this.minWidth = 160,
    this.maxHeight,
    this.padding = const EdgeInsets.all(5),
  });

  @override
  Widget build(BuildContext context) {
    // Always scrollable: the popup may be capped by the window (see
    // [XtAnchoredOverlay]) rather than by an explicit [maxHeight], and a
    // Column that overflows its cap paints outside the rounded panel.
    final list = SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: children,
      ),
    );
    return Container(
      width: width,
      constraints: BoxConstraints(
        minWidth: minWidth,
        maxHeight: maxHeight ?? double.infinity,
      ),
      padding: padding,
      decoration: BoxDecoration(
        color: XtColors.surface(context),
        borderRadius: BorderRadius.circular(XtRadius.field),
        border: Border.all(color: XtColors.hairline(context)),
        boxShadow: [
          BoxShadow(
            color: XtColors.shadow(context),
            blurRadius: 18,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: list,
    );
  }
}

/// Resolves where a popup anchored at [anchor] should be painted so that it
/// stays inside [window].
///
/// [anchor] and the result are in global/window coordinates. The popup is
/// pushed [margin] away from every window edge. It opens below the anchor when
/// it fits and flips above otherwise, so a menu near the bottom of a resized
/// window is never cut off.
Rect xtAnchoredPopupRect({
  required Rect anchor,
  required Size child,
  required Size window,
  double gap = 8,
  double margin = 8,
  bool alignEnd = false,
  bool preferBelow = true,
}) {
  final maxLeft = math.max(margin, window.width - child.width - margin);
  var left = alignEnd ? anchor.right - child.width : anchor.left;
  left = left.clamp(margin, maxLeft).toDouble();

  final below = anchor.bottom + gap;
  final above = anchor.top - gap - child.height;
  final fitsBelow = below + child.height <= window.height - margin;
  final fitsAbove = above >= margin;
  double top;
  if (preferBelow) {
    top = fitsBelow || !fitsAbove ? below : above;
  } else {
    top = fitsAbove || !fitsBelow ? above : below;
  }
  final maxTop = math.max(margin, window.height - child.height - margin);
  top = top.clamp(margin, maxTop).toDouble();
  return Rect.fromLTWH(left, top, child.width, child.height);
}

/// Places a single popup widget at [xtAnchoredPopupRect].
class _XtAnchoredLayoutDelegate extends SingleChildLayoutDelegate {
  _XtAnchoredLayoutDelegate({
    required this.anchor,
    required this.window,
    required this.gap,
    required this.margin,
    required this.alignEnd,
    required this.preferBelow,
  });

  final Rect anchor;
  final Size window;
  final double gap;
  final double margin;
  final bool alignEnd;
  final bool preferBelow;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) {
    return BoxConstraints(
      maxWidth: math.max(0.0, window.width - margin * 2),
      maxHeight: math.max(0.0, window.height - margin * 2),
    );
  }

  @override
  Size getSize(BoxConstraints constraints) => constraints.biggest;

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    return xtAnchoredPopupRect(
      anchor: anchor,
      child: childSize,
      window: size,
      gap: gap,
      margin: margin,
      alignEnd: alignEnd,
      preferBelow: preferBelow,
    ).topLeft;
  }

  @override
  bool shouldRelayout(covariant _XtAnchoredLayoutDelegate oldDelegate) {
    return anchor != oldDelegate.anchor ||
        window != oldDelegate.window ||
        gap != oldDelegate.gap ||
        margin != oldDelegate.margin ||
        alignEnd != oldDelegate.alignEnd ||
        preferBelow != oldDelegate.preferBelow;
  }
}

/// Positions its [child] as a popup anchored at [anchor] and keeps it inside
/// the window.
///
/// The vertical budget is the larger of the room below and above the anchor,
/// so the popup fits on one side (flipping above when the space below runs
/// out); content taller than that budget is scrolled by the popup itself.
class XtAnchoredOverlay extends StatelessWidget {
  /// Anchor rect in global coordinates (a zero-height rect for pointer menus).
  final Rect anchor;
  final Widget child;
  final double gap;
  final double margin;
  final bool alignEnd;
  final bool preferBelow;
  final double? maxWidth;
  final double? maxHeight;

  const XtAnchoredOverlay({
    super.key,
    required this.anchor,
    required this.child,
    this.gap = 8,
    this.margin = 8,
    this.alignEnd = false,
    this.preferBelow = true,
    this.maxWidth,
    this.maxHeight,
  });

  @override
  Widget build(BuildContext context) {
    final window = MediaQuery.sizeOf(context);
    final roomBelow = math.max(
      0.0,
      window.height - margin - anchor.bottom - gap,
    );
    final roomAbove = math.max(0.0, anchor.top - margin - gap);
    final verticalBudget = math.max(roomBelow, roomAbove);
    return CustomSingleChildLayout(
      delegate: _XtAnchoredLayoutDelegate(
        anchor: anchor,
        window: window,
        gap: gap,
        margin: margin,
        alignEnd: alignEnd,
        preferBelow: preferBelow,
      ),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: math.min(
            maxWidth ?? double.infinity,
            math.max(0.0, window.width - margin * 2),
          ),
          maxHeight: math.min(
            maxHeight ?? double.infinity,
            math.max(0.0, verticalBudget),
          ),
        ),
        child: child,
      ),
    );
  }
}

/// A trigger that toggles a popup anchored to its own bounds.
///
/// This is the shared replacement for the hand-rolled
/// `OverlayPortal`/`LayerLink` dance: the popup is positioned through
/// [XtAnchoredOverlay], so it is clamped to the window, flips above the
/// trigger when there is no room below, and scrolls inside its own surface.
class XtPopupAnchor extends StatefulWidget {
  /// Builds the trigger; [toggle] opens/closes the popup.
  final Widget Function(BuildContext context, bool open, VoidCallback toggle)
  builder;

  /// Builds the popup body; [close] dismisses it.
  final Widget Function(BuildContext context, VoidCallback close)
  overlayBuilder;

  /// Align the popup's right edge with the trigger's right edge (right-aligned
  /// toolbar and header triggers).
  final bool alignEnd;

  /// Distance between the trigger and the popup.
  final double gap;

  /// Minimum distance between the popup and the window edges.
  final double margin;

  /// Extra translation applied to the anchor rect (kept for [XtMenuAnchor]'s
  /// legacy offset API).
  final Offset anchorShift;

  /// Optional cap passed on top of the window-derived constraints.
  final double? maxWidth;
  final double? maxHeight;

  const XtPopupAnchor({
    super.key,
    required this.builder,
    required this.overlayBuilder,
    this.alignEnd = false,
    this.gap = 8,
    this.margin = 8,
    this.anchorShift = Offset.zero,
    this.maxWidth,
    this.maxHeight,
  });

  @override
  State<XtPopupAnchor> createState() => _XtPopupAnchorState();
}

class _XtPopupAnchorState extends State<XtPopupAnchor> {
  final OverlayPortalController _popup = OverlayPortalController();
  final GlobalKey _target = GlobalKey();
  Rect? _lastAnchor;

  void _toggle() {
    setState(() {
      if (_popup.isShowing) {
        _popup.hide();
      } else {
        _popup.show();
      }
    });
  }

  void _close() {
    if (!_popup.isShowing) return;
    setState(_popup.hide);
  }

  Rect? _anchorRect() {
    final box = _target.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.attached || !box.hasSize) return null;
    final rect = box.localToGlobal(Offset.zero) & box.size;
    return widget.anchorShift == Offset.zero
        ? rect
        : rect.shift(widget.anchorShift);
  }

  /// A resize rebuilds the popup before the target has taken its new layout;
  /// re-read the anchor after the frame and rebuild once if it moved.
  void _scheduleAnchorRefresh() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_popup.isShowing) return;
      final rect = _anchorRect();
      if (rect != null && rect != _lastAnchor) {
        setState(() => _lastAnchor = rect);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return OverlayPortal(
      controller: _popup,
      overlayChildBuilder: _overlay,
      child: KeyedSubtree(
        key: _target,
        child: widget.builder(context, _popup.isShowing, _toggle),
      ),
    );
  }

  Widget _overlay(BuildContext context) {
    final anchor = _anchorRect();
    if (anchor == null) return const SizedBox.shrink();
    _lastAnchor = anchor;
    _scheduleAnchorRefresh();
    final close = _close;
    return Stack(
      children: [
        Positioned.fill(
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: close,
            onSecondaryTapDown: (_) => close(),
            child: const ColoredBox(color: Colors.transparent),
          ),
        ),
        XtAnchoredOverlay(
          anchor: anchor,
          gap: widget.gap,
          margin: widget.margin,
          alignEnd: widget.alignEnd,
          maxWidth: widget.maxWidth,
          maxHeight: widget.maxHeight,
          child: widget.overlayBuilder(context, close),
        ),
      ],
    );
  }
}

/// Anchors a popup under any target widget and handles outside-click dismissal.
///
/// Kept as the public entry point for the selects/overflow buttons; the
/// positioning now lives in [XtPopupAnchor]/[XtAnchoredOverlay], so the popup
/// is clamped to the window instead of following the target off-screen.
class XtMenuAnchor extends StatelessWidget {
  final Widget Function(BuildContext context, bool open, VoidCallback toggle)
  builder;
  final List<Widget> children;

  /// Alternative to [children] for menus whose rows need to close the popup
  /// after being chosen (selects especially: leaving it open reads as a bug).
  final List<Widget> Function(BuildContext context, VoidCallback close)?
  childrenBuilder;
  final double? width;
  final double minWidth;
  final double? maxHeight;

  /// Legacy placement offset: `dx` shifts the popup sideways (right-aligned
  /// triggers use a negative value), `dy` is the gap below the trigger.
  final Offset offset;

  const XtMenuAnchor({
    super.key,
    required this.builder,
    this.children = const [],
    this.childrenBuilder,
    this.width = 300,
    this.minWidth = 160,
    this.maxHeight,
    this.offset = const Offset(0, 8),
  });

  @override
  Widget build(BuildContext context) {
    return XtPopupAnchor(
      gap: offset.dy,
      anchorShift: Offset(offset.dx, 0),
      maxWidth: width,
      maxHeight: maxHeight,
      builder: builder,
      overlayBuilder: (context, close) => XtMenuPopup(
        width: width,
        minWidth: minWidth,
        maxHeight: maxHeight,
        children: childrenBuilder?.call(context, close) ?? children,
      ),
    );
  }
}

/// A filled select field: a 36px field-looking control with the popup list
/// anchored below it.
class XtSelectField<T> extends StatefulWidget {
  final T value;
  final Map<T, String> options;
  final ValueChanged<T> onChanged;
  final double height;
  final Widget? leading;

  const XtSelectField({
    super.key,
    required this.value,
    required this.options,
    required this.onChanged,
    this.height = XtMetrics.controlHeight,
    this.leading,
  });

  @override
  State<XtSelectField<T>> createState() => _XtSelectFieldState<T>();
}

class _XtSelectFieldState<T> extends State<XtSelectField<T>> {
  @override
  Widget build(BuildContext context) {
    final label = widget.options[widget.value] ?? '${widget.value}';
    return XtMenuAnchor(
      width: 220,
      minWidth: 180,
      childrenBuilder: (context, close) => [
        for (final entry in widget.options.entries)
          XtMenuEntry(
            label: AppLanguage.tr(context, entry.value),
            selected: entry.key == widget.value,
            trailing: entry.key == widget.value
                ? Icon(
                    LucideIcons.check,
                    size: 14,
                    color: XtColors.accent(context),
                  )
                : null,
            onTap: () {
              widget.onChanged(entry.key);
              close();
            },
          ),
      ],
      builder: (context, open, toggle) => GestureDetector(
        onTap: toggle,
        child: Container(
          height: widget.height,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          decoration: BoxDecoration(
            color: XtColors.field(context),
            borderRadius: BorderRadius.circular(XtRadius.field),
          ),
          child: Row(
            children: [
              if (widget.leading != null) ...[
                widget.leading!,
                const SizedBox(width: 6),
              ],
              Expanded(
                child: Text(
                  AppLanguage.tr(context, label),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13.5,
                    color: XtColors.textPrimary(context),
                  ),
                ),
              ),
              Icon(
                LucideIcons.chevronDown,
                size: 14,
                color: XtColors.textTertiary(context),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A settings row whose value is a text + chevron dropdown.
class XtSelectRow<T> extends StatelessWidget {
  final String label;
  final T value;
  final Map<T, String> options;
  final ValueChanged<T> onChanged;

  const XtSelectRow({
    super.key,
    required this.label,
    required this.value,
    required this.options,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 20),
      child: Row(
        children: [
          Expanded(
            child: Text(
              AppLanguage.tr(context, label),
              style: theme.typography.medium.copyWith(
                fontSize: 13,
                color: XtColors.textPrimary(context),
              ),
            ),
          ),
          XtMenuAnchor(
            width: 200,
            childrenBuilder: (context, close) => [
              for (final entry in options.entries)
                XtMenuEntry(
                  label: AppLanguage.tr(context, entry.value),
                  selected: entry.key == value,
                  onTap: () {
                    onChanged(entry.key);
                    close();
                  },
                ),
            ],
            builder: (context, open, toggle) => GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: toggle,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    AppLanguage.tr(context, options[value] ?? '$value'),
                    style: theme.typography.medium.copyWith(
                      fontSize: 13,
                      color: XtColors.textPrimary(context),
                    ),
                  ),
                  const SizedBox(width: 5),
                  Icon(
                    LucideIcons.chevronDown,
                    size: 12,
                    color: XtColors.textTertiary(context),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// An empty/error placeholder: glyph, title, optional message and action.
class XtEmptyState extends StatelessWidget {
  final IconData icon;
  final String title;
  final String? message;
  final Widget? action;
  final bool danger;

  const XtEmptyState({
    super.key,
    required this.icon,
    required this.title,
    this.message,
    this.action,
    this.danger = false,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final fg = danger
        ? XtColors.dangerText(context)
        : XtColors.textTertiary(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 32, color: fg),
            const SizedBox(height: 12),
            Text(
              title,
              textAlign: TextAlign.center,
              style: theme.typography.medium.copyWith(
                fontSize: 15,
                color: danger
                    ? XtColors.dangerText(context)
                    : XtColors.textPrimary(context),
              ),
            ),
            if (message != null) ...[
              const SizedBox(height: 6),
              Text(
                message!,
                textAlign: TextAlign.center,
                style: theme.typography.normal.copyWith(
                  fontSize: 13,
                  color: XtColors.textSecondary(context),
                ),
              ),
            ],
            if (action != null) ...[const SizedBox(height: 16), action!],
          ],
        ),
      ),
    );
  }
}

/// A small pill label (status, protocol, count).
enum XtBadgeTone { neutral, accent, danger }

class XtBadge extends StatelessWidget {
  final String label;
  final XtBadgeTone tone;

  const XtBadge({
    super.key,
    required this.label,
    this.tone = XtBadgeTone.neutral,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final (fill, fg) = switch (tone) {
      XtBadgeTone.neutral => (
        XtColors.selected(context),
        XtColors.textSecondary(context),
      ),
      XtBadgeTone.accent => (
        XtColors.accent(context),
        XtColors.onAccent(context),
      ),
      XtBadgeTone.danger => (
        XtColors.dangerTint(context),
        XtColors.dangerText(context),
      ),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: fill,
        borderRadius: BorderRadius.circular(XtRadius.menu),
      ),
      child: Text(
        label,
        style: theme.typography.medium.copyWith(fontSize: 11, color: fg),
      ),
    );
  }
}

/// A numeric stepper with the shared square buttons.
class XtStepper extends StatelessWidget {
  final String value;
  final VoidCallback? onDecrement;
  final VoidCallback? onIncrement;

  const XtStepper({
    super.key,
    required this.value,
    this.onDecrement,
    this.onIncrement,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        XtIconButton(
          icon: LucideIcons.minus,
          onPressed: onDecrement,
          size: 26,
          iconSize: 13,
        ),
        Container(
          width: 44,
          alignment: Alignment.center,
          child: Text(
            value,
            style: theme.typography.normal.copyWith(
              fontSize: 13,
              color: XtColors.textPrimary(context),
            ),
          ),
        ),
        XtIconButton(
          icon: LucideIcons.plus,
          onPressed: onIncrement,
          size: 26,
          iconSize: 13,
        ),
      ],
    );
  }
}

/// A one-pixel horizontal rule in the theme's hairline colour.
class XtDivider extends StatelessWidget {
  final EdgeInsetsGeometry? margin;
  final double height;

  const XtDivider({super.key, this.margin, this.height = 1});

  @override
  Widget build(BuildContext context) {
    return Container(height: height, color: XtColors.hairline(context));
  }
}

/// A keyboard-shortcut chip.
class XtKeyChip extends StatelessWidget {
  final String label;

  const XtKeyChip({super.key, required this.label});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: XtColors.selected(context),
        borderRadius: BorderRadius.circular(XtRadius.menu),
      ),
      child: Text(
        label,
        style: theme.typography.medium.copyWith(
          fontSize: 12,
          color: XtColors.textPrimary(context),
        ),
      ),
    );
  }
}

/// A label above a control ("Host", "Port", …).
class XtFieldLabel extends StatelessWidget {
  final String text;
  final EdgeInsetsGeometry padding;

  const XtFieldLabel(
    this.text, {
    super.key,
    this.padding = const EdgeInsets.only(bottom: 6),
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: padding,
      child: Text(
        text,
        style: theme.typography.medium.copyWith(
          fontSize: 12,
          color: XtColors.textSecondary(context),
        ),
      ),
    );
  }
}

/// Shared desktop breakpoints. The app is a desktop shell, but it still gets
/// resized down to small windows; these keep layouts from squeezing content.
class XtBreakpoints {
  const XtBreakpoints._();

  /// Below this width a side panel becomes an overlay instead of a split.
  static const double compact = 720;

  /// Below this width secondary columns (tree, details, tools) collapse.
  static const double medium = 1024;

  /// At or above this width the full three-pane layouts are comfortable.
  static const double wide = 1360;
}

/// One row in an [XtContextMenu].
class XtMenuItem {
  final String label;
  final IconData? icon;
  final VoidCallback? onSelected;
  final bool enabled;
  final bool destructive;
  final ShortcutActivator? shortcut;

  const XtMenuItem({
    required this.label,
    this.icon,
    this.onSelected,
    this.enabled = true,
    this.destructive = false,
    this.shortcut,
  });

  bool get isSeparator => false;
}

/// A horizontal rule between groups of context-menu items.
class XtMenuSeparator extends XtMenuItem {
  const XtMenuSeparator() : super(label: '');

  @override
  bool get isSeparator => true;
}

/// Right-click menu for a desktop row/card. Wraps the child so secondary-click
/// anywhere on it opens the same menu; a menu with no enabled items is not
/// shown at all.
///
/// Unlike the stock shadcn `ContextMenu`, this paints one continuous panel:
/// dividers are hairlines inside that panel instead of separate rounded
/// surfaces, rows are compact 32px targets, and a destructive item gets its
/// own danger colour plus a little breathing room. At most one context menu
/// exists app-wide: opening another one dismisses the previous menu first, and
/// the panel is clamped inside the window by [XtAnchoredOverlay].
class XtContextMenu extends StatefulWidget {
  final Widget child;
  final List<XtMenuItem> items;

  const XtContextMenu({super.key, required this.child, required this.items});

  @override
  State<XtContextMenu> createState() => _XtContextMenuState();
}

class _XtContextMenuState extends State<XtContextMenu> {
  /// The one open menu, if any. Screens nest menus (a file row inside the
  /// list's blank-space menu), so opening a menu must close whatever was open
  /// before instead of stacking panels on top of each other.
  static _XtContextMenuState? _open;

  final OverlayPortalController _menu = OverlayPortalController();

  /// Owns the keyboard while the panel is open. Moving focus here also takes
  /// primary focus away from the terminal pane, whose global hardware-key
  /// handler forwards every key to the remote shell while it has focus.
  final FocusNode _focusNode = FocusNode(debugLabel: 'XtContextMenu');

  /// The focus that was primary before the menu opened, restored on dismiss so
  /// Escape returns the user to wherever they were typing.
  FocusNode? _previousFocus;

  /// Scrolls the panel when the window cannot show every row.
  final ScrollController _scroll = ScrollController();

  /// Stable per-item keys: the keyboard selection scrolls its row into view.
  final Map<XtMenuItem, GlobalKey> _rowKeys = <XtMenuItem, GlobalKey>{};

  /// The row selected with the arrow keys, highlighted like a hovered row.
  XtMenuItem? _highlightedItem;

  Offset _position = Offset.zero;

  static bool _isSelectable(XtMenuItem item) =>
      !item.isSeparator && item.enabled && item.onSelected != null;

  List<XtMenuItem> get _selectableItems =>
      widget.items.where(_isSelectable).toList(growable: false);

  bool get _hasEnabledItem => _selectableItems.isNotEmpty;

  @override
  void dispose() {
    if (_open == this) _open = null;
    _focusNode.dispose();
    _scroll.dispose();
    super.dispose();
  }

  /// Hands focus back to the widget the menu was opened from.
  void _restoreFocus() {
    final previous = _previousFocus;
    _previousFocus = null;
    if (previous == null) return;
    final context = previous.context;
    if (context == null || !context.mounted || !previous.canRequestFocus) {
      return;
    }
    previous.requestFocus();
  }

  void _dismiss({bool restoreFocus = true}) {
    if (_open == this) _open = null;
    if (_menu.isShowing) _menu.hide();
    if (restoreFocus) _restoreFocus();
  }

  void _openAt(Offset position) {
    if (!_hasEnabledItem) return;
    final previous = _open;
    if (_open != this) {
      // Remember where the user came from. When another menu was open, inherit
      // its origin instead of the panel that is about to close.
      _previousFocus =
          previous?._previousFocus ?? FocusManager.instance.primaryFocus;
    }
    if (previous != null && previous != this) {
      previous._dismiss(restoreFocus: false);
    }
    _open = this;
    _position = position;
    _highlightedItem = null;
    if (_menu.isShowing) {
      setState(() {});
    } else {
      setState(_menu.show);
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_menu.isShowing) return;
      _focusNode.requestFocus();
    });
  }

  /// Runs an enabled row, closing the menu first so the callback observes the
  /// focus already restored to the opening widget.
  void _activate(XtMenuItem item) {
    final callback = item.onSelected;
    if (callback == null || !item.enabled) return;
    _dismiss();
    callback();
  }

  void _focusItem(XtMenuItem item) {
    if (!_isSelectable(item) || identical(_highlightedItem, item)) return;
    setState(() => _highlightedItem = item);
  }

  void _moveHighlight(int delta) {
    final selectable = _selectableItems;
    if (selectable.isEmpty) return;
    final current = _highlightedItem;
    int next;
    if (current == null) {
      next = delta > 0 ? 0 : selectable.length - 1;
    } else {
      final index = selectable.indexOf(current);
      next = (index + delta) % selectable.length;
      if (next < 0) next += selectable.length;
    }
    setState(() => _highlightedItem = selectable[next]);
    _scrollHighlightedIntoView(forward: delta > 0);
  }

  /// Keeps the keyboard selection inside the viewport of a tall menu.
  void _scrollHighlightedIntoView({required bool forward}) {
    final item = _highlightedItem;
    if (item == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_menu.isShowing) return;
      final rowContext = _rowKeys[item]?.currentContext;
      if (rowContext == null) return;
      Scrollable.ensureVisible(
        rowContext,
        alignmentPolicy: forward
            ? ScrollPositionAlignmentPolicy.keepVisibleAtEnd
            : ScrollPositionAlignmentPolicy.keepVisibleAtStart,
      );
    });
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    switch (event.logicalKey) {
      case LogicalKeyboardKey.escape:
        _dismiss();
        return KeyEventResult.handled;
      case LogicalKeyboardKey.arrowDown:
        _moveHighlight(1);
        return KeyEventResult.handled;
      case LogicalKeyboardKey.arrowUp:
        _moveHighlight(-1);
        return KeyEventResult.handled;
      case LogicalKeyboardKey.enter:
      case LogicalKeyboardKey.numpadEnter:
        final item = _highlightedItem;
        if (item != null) _activate(item);
        return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    // A menu with nothing to run must not register a right-click handler:
    // otherwise it wins the gesture arena and the surrounding menu never
    // opens. Returning the plain child lets the parent handle the click.
    if (!_hasEnabledItem) return widget.child;
    return OverlayPortal(
      controller: _menu,
      overlayChildBuilder: _overlay,
      child: GestureDetector(
        behavior: HitTestBehavior.translucent,
        // A right-click becomes a menu on release, not on press: handling the
        // down event would let an inner and an outer menu fire together once
        // the button is held past the tap deadline (the outer one wins and
        // replaces the row menu).
        onSecondaryTapUp: (details) => _openAt(details.globalPosition),
        // Touch has no secondary button: the same menu opens on a long press,
        // which is what every mobile list/row affordance uses.
        onLongPressStart: usesTouchInput
            ? (details) {
                HapticFeedback.mediumImpact();
                _openAt(details.globalPosition);
              }
            : null,
        child: widget.child,
      ),
    );
  }

  Widget _overlay(BuildContext context) {
    return Stack(
      children: [
        Positioned.fill(
          // Translucent rather than opaque: a press outside the panel still
          // dismisses it, while a right-click outside reaches the widget
          // underneath, so switching from a row menu to the blank-space menu
          // takes one click instead of two.
          child: GestureDetector(
            behavior: HitTestBehavior.translucent,
            onTap: _dismiss,
            child: const SizedBox.expand(),
          ),
        ),
        XtAnchoredOverlay(
          anchor: Rect.fromLTWH(_position.dx, _position.dy, 0, 0),
          gap: 2,
          child: Focus(
            focusNode: _focusNode,
            autofocus: true,
            onKeyEvent: _onKey,
            child: _panel(context),
          ),
        ),
      ],
    );
  }

  Widget _panel(BuildContext context) {
    // Row items are re-created by the screens on most rebuilds; keep the key
    // map bounded to the items this menu actually renders.
    _rowKeys.removeWhere((item, _) => !widget.items.contains(item));
    final rows = <Widget>[];
    var previousDanger = false;
    for (final item in widget.items) {
      if (item.isSeparator) {
        if (rows.isNotEmpty) rows.add(const _XtContextMenuDivider());
        previousDanger = false;
        continue;
      }
      // Keep destructive actions away from the regular group even when the
      // caller forgot a separator.
      if (item.destructive && !previousDanger && rows.isNotEmpty) {
        rows.add(const SizedBox(height: 4));
      }
      rows.add(
        _XtContextMenuRow(
          key: _rowKeys.putIfAbsent(item, () => GlobalKey()),
          item: item,
          highlighted: identical(item, _highlightedItem),
          onSelected: _isSelectable(item) ? () => _activate(item) : null,
          onHover: _isSelectable(item) ? () => _focusItem(item) : null,
        ),
      );
      previousDanger = item.destructive;
    }
    return Container(
      key: const ValueKey('xt-context-menu-panel'),
      constraints: const BoxConstraints(minWidth: 180),
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
      decoration: BoxDecoration(
        color: XtColors.surface(context),
        borderRadius: BorderRadius.circular(XtRadius.card),
        border: Border.all(color: XtColors.hairline(context)),
        boxShadow: [
          BoxShadow(
            color: XtColors.shadow(context),
            blurRadius: 18,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      // [XtAnchoredOverlay] caps the panel to the room beside the anchor. A
      // long menu must scroll inside that cap: a bare Column would overflow
      // the rounded surface and paint rows past the window edge. A short menu
      // still lays out at its natural height because the scroll view is only
      // as tall as its content until the cap is reached.
      child: IntrinsicWidth(
        child: SingleChildScrollView(
          controller: _scroll,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: rows,
          ),
        ),
      ),
    );
  }
}

/// One compact row of the [XtContextMenu] panel.
class _XtContextMenuRow extends StatefulWidget {
  final XtMenuItem item;
  final VoidCallback? onSelected;

  /// Called when the pointer enters the row, so keyboard navigation continues
  /// from the row the user is pointing at.
  final VoidCallback? onHover;

  /// Whether the keyboard selection currently sits on this row.
  final bool highlighted;

  const _XtContextMenuRow({
    super.key,
    required this.item,
    required this.onSelected,
    this.onHover,
    this.highlighted = false,
  });

  @override
  State<_XtContextMenuRow> createState() => _XtContextMenuRowState();
}

class _XtContextMenuRowState extends State<_XtContextMenuRow> {
  bool _hovering = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final item = widget.item;
    final enabled = item.enabled && widget.onSelected != null;
    final fg = item.destructive
        ? (enabled
              ? XtColors.dangerText(context)
              : XtColors.textDisabled(context))
        : (enabled
              ? XtColors.textPrimary(context)
              : XtColors.textDisabled(context));
    final iconColor = item.destructive
        ? fg
        : (enabled
              ? XtColors.textSecondary(context)
              : XtColors.textDisabled(context));
    final background = (widget.highlighted || _hovering) && enabled
        ? (item.destructive
              ? XtColors.dangerTint(context)
              : XtColors.hover(context))
        : Colors.transparent;
    return MouseRegion(
      cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
      onEnter: (_) {
        setState(() => _hovering = true);
        widget.onHover?.call();
      },
      onExit: (_) => setState(() => _hovering = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: enabled ? widget.onSelected : null,
        child: AnimatedContainer(
          duration: XtMotion.micro,
          curve: XtMotion.easeOut,
          height: 32,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          decoration: BoxDecoration(
            color: background,
            borderRadius: BorderRadius.circular(XtRadius.menu),
          ),
          child: Row(
            children: [
              SizedBox(
                width: 22,
                child: item.icon == null
                    ? null
                    : Icon(item.icon, size: 14, color: iconColor),
              ),
              Expanded(
                child: Text(
                  AppLanguage.tr(context, item.label),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.typography.normal.copyWith(
                    fontSize: 13,
                    color: fg,
                  ),
                ),
              ),
              if (item.shortcut != null) ...[
                const SizedBox(width: 12),
                Text(
                  _xtShortcutLabel(item.shortcut!),
                  style: theme.typography.normal.copyWith(
                    fontSize: 11,
                    color: XtColors.textTertiary(context),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// A 1px hairline between logical groups inside the context menu panel.
class _XtContextMenuDivider extends StatelessWidget {
  const _XtContextMenuDivider();

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
      child: Container(height: 1, color: XtColors.hairline(context)),
    );
  }
}

/// A compact plain-text rendering of a menu shortcut ("Ctrl+Shift+C").
///
/// The shadcn keycap widget carries its own large intrinsic width and would
/// dominate a compact context menu; the hint only needs to be readable.
String _xtShortcutLabel(ShortcutActivator activator) {
  final keys = <String>[];
  if (activator is SingleActivator) {
    if (activator.control) keys.add('Ctrl');
    if (activator.alt) keys.add('Alt');
    if (activator.shift) keys.add('Shift');
    if (activator.meta) keys.add('Meta');
    keys.add(_xtKeyLabel(activator.trigger));
  } else if (activator is CharacterActivator) {
    if (activator.control) keys.add('Ctrl');
    if (activator.alt) keys.add('Alt');
    if (activator.meta) keys.add('Meta');
    keys.add(activator.character.toUpperCase());
  } else if (activator is LogicalKeySet) {
    for (final key in activator.triggers) {
      keys.add(_xtKeyLabel(key));
    }
  }
  return keys.join('+');
}

String _xtKeyLabel(LogicalKeyboardKey key) {
  final label = key.keyLabel;
  if (label.isEmpty) return '';
  return label.length == 1 ? label.toUpperCase() : label;
}
