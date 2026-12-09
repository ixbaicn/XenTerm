/// Toolbar building blocks shared by every screen: the split [icon Label | ▾]
/// button, the ghost icon+label action, the square icon toggle and the section
/// title.
///
/// Each one is a thin, API-stable wrapper over the single implementation in
/// [primitives] — the old file carried its own copy of the hover colours,
/// popup surface and radii, which is exactly how the screens drifted apart.
library;

import 'package:shadcn_flutter/shadcn_flutter.dart';

import '../theme/app_theme.dart';
import 'primitives.dart';

/// One entry of a [SplitButton] menu.
class SplitMenuEntry {
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  const SplitMenuEntry({
    required this.icon,
    required this.label,
    required this.onTap,
  });
}

/// [+ Label | ▾] — two segments 2px apart; the chevron rotates while open and
/// an empty [menuItems] list hides the chevron entirely.
class SplitButton extends StatelessWidget {
  final String label;
  final IconData icon;
  final VoidCallback? onPressed;
  final List<SplitMenuEntry>? menuItems;

  const SplitButton({
    super.key,
    required this.label,
    required this.icon,
    this.onPressed,
    this.menuItems,
  });

  @override
  Widget build(BuildContext context) {
    const outer = Radius.circular(XtRadius.card);
    const inner = Radius.circular(2);
    final menu = menuItems ?? const <SplitMenuEntry>[];
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        _SplitSegment(
          onTap: onPressed,
          radius: const BorderRadius.only(
            topLeft: outer,
            bottomLeft: outer,
            topRight: inner,
            bottomRight: inner,
          ),
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 14, color: XtColors.textPrimary(context)),
              const SizedBox(width: 8),
              Text(
                label,
                style: Theme.of(context).typography.medium.copyWith(
                  fontSize: 14,
                  color: XtColors.textPrimary(context),
                ),
              ),
            ],
          ),
        ),
        if (menu.isNotEmpty) ...[
          const SizedBox(width: 2),
          XtPopupAnchor(
            gap: 8,
            maxWidth: 300,
            builder: (context, open, toggle) => _SplitSegment(
              onTap: toggle,
              radius: const BorderRadius.only(
                topLeft: inner,
                bottomLeft: inner,
                topRight: outer,
                bottomRight: outer,
              ),
              padding: const EdgeInsets.symmetric(horizontal: 10),
              child: AnimatedRotation(
                turns: open ? 0.5 : 0,
                duration: XtMotion.micro,
                curve: XtMotion.easeOut,
                child: Icon(
                  LucideIcons.chevronDown,
                  size: 14,
                  color: XtColors.textPrimary(context),
                ),
              ),
            ),
            overlayBuilder: (context, close) => XtMenuPopup(
              width: 300,
              children: [
                for (final item in menu)
                  XtMenuEntry(
                    icon: item.icon,
                    label: item.label,
                    onTap: () {
                      close();
                      item.onTap();
                    },
                  ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}

/// One split-button segment: its own rounded rect, hover one step lighter.
class _SplitSegment extends StatefulWidget {
  final VoidCallback? onTap;
  final EdgeInsetsGeometry padding;
  final BorderRadius radius;
  final Widget child;

  const _SplitSegment({
    required this.onTap,
    required this.padding,
    required this.radius,
    required this.child,
  });

  @override
  State<_SplitSegment> createState() => _SplitSegmentState();
}

class _SplitSegmentState extends State<_SplitSegment> {
  bool _hovering = false;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovering = true),
      onExit: (_) => setState(() => _hovering = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: XtMotion.micro,
          curve: XtMotion.easeOut,
          height: XtMetrics.controlHeight,
          padding: widget.padding,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: _hovering
                ? XtColors.hoverStrong(context)
                : XtColors.field(context),
            borderRadius: widget.radius,
          ),
          child: widget.child,
        ),
      ),
    );
  }
}

/// Ghost toolbar action: icon + label, hover chip.
class GhostAction extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback? onPressed;

  const GhostAction({
    super.key,
    required this.icon,
    required this.label,
    this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    return XtActionButton(
      icon: icon,
      label: label,
      onPressed: onPressed,
      variant: XtActionVariant.ghost,
    );
  }
}

/// Square icon toggle (grid/tag/search/keyboard…).
class IconToggleButton extends StatelessWidget {
  final IconData icon;
  final VoidCallback? onPressed;

  const IconToggleButton({super.key, required this.icon, this.onPressed});

  @override
  Widget build(BuildContext context) {
    return XtIconButton(icon: icon, onPressed: onPressed);
  }
}

/// The bold section title over a screen's content ("Hosts", "Keys"…).
class SectionTitle extends StatelessWidget {
  final String text;

  const SectionTitle({super.key, required this.text});

  @override
  Widget build(BuildContext context) => XtSectionTitle(text);
}
