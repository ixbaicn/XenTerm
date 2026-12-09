/// A fixed-width side panel that slides in with a composited transform.
///
/// The old per-screen drawers animated `AnimatedContainer(width: 0↔340)`, which
/// runs a full re-layout of the page beside the panel on every animation frame
/// (`RepaintBoundary` isolates painting only, never layout). This version keeps
/// the panel laid out at its real width and moves it with `Transform.translate`
/// instead: the page reflows at most twice per toggle — once when the panel
/// opens, once when the close animation has finished and the slot is released —
/// and every frame in between is a pure paint-offset change on its own layer.
library;

import 'package:shadcn_flutter/shadcn_flutter.dart';

import '../theme/app_theme.dart';

class XtSlidePanel extends StatefulWidget {
  final bool open;

  /// Width of the panel when it is fully visible.
  final double width;

  final Widget child;

  const XtSlidePanel({
    super.key,
    required this.open,
    required this.width,
    required this.child,
  });

  @override
  State<XtSlidePanel> createState() => _XtSlidePanelState();
}

class _XtSlidePanelState extends State<XtSlidePanel>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: XtMotion.micro,
    reverseDuration: XtMotion.micro,
    value: widget.open ? 1 : 0,
  );
  late final CurvedAnimation _slide = CurvedAnimation(
    parent: _controller,
    curve: XtMotion.easeOut,
  );

  /// Whether the panel currently owns a slot in the caller's row.
  ///
  /// Opening takes the slot immediately; closing keeps it until the slide-out
  /// finished, so the content beside the panel does not reflow on every frame.
  bool _reserving = false;

  @override
  void initState() {
    super.initState();
    _reserving = widget.open;
  }

  @override
  void didUpdateWidget(XtSlidePanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.open == oldWidget.open) return;
    if (widget.open) {
      _reserving = true;
      _controller.forward();
    } else {
      _controller.reverse().whenComplete(() {
        if (!mounted) return;
        setState(() => _reserving = false);
      });
    }
  }

  @override
  void dispose() {
    // CurvedAnimation registers listeners on the controller; dispose it before
    // the controller to release them deterministically.
    _slide.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_reserving) return const SizedBox.shrink();
    return SizedBox(
      width: widget.width,
      child: ClipRect(
        child: AnimatedBuilder(
          animation: _slide,
          builder: (context, child) {
            final value = _slide.value;
            return Transform.translate(
              offset: Offset((1 - value) * widget.width, 0),
              // A closed panel must never eat a click meant for the page
              // underneath its edge.
              child: IgnorePointer(ignoring: value == 0, child: child),
            );
          },
          child: RepaintBoundary(child: widget.child),
        ),
      ),
    );
  }
}
