/// Shared building blocks for the host drawers.
///
/// The SSH editor and the serial editor render the same drawer surface; before
/// this file they had drifted apart (uppercase micro labels vs 15px section
/// titles, different card paddings), which read as two different products.
/// Both now compose these widgets so the typography, colours and spacing stay
/// identical.
library;

import 'package:shadcn_flutter/shadcn_flutter.dart';

import '../../l10n/app_language.dart';
import '../../theme/app_field.dart';
import '../../theme/app_theme.dart';
import '../../widgets/primitives.dart';

/// One surface card with evenly spaced rows (10px between rows).
class HostFormCard extends StatelessWidget {
  final List<Widget> children;
  final EdgeInsetsGeometry padding;

  const HostFormCard({
    super.key,
    required this.children,
    this.padding = const EdgeInsets.fromLTRB(20, 15, 20, 20),
  });

  @override
  Widget build(BuildContext context) {
    final spaced = <Widget>[];
    for (var i = 0; i < children.length; i++) {
      if (i > 0) spaced.add(const SizedBox(height: 10));
      spaced.add(children[i]);
    }
    return XtCard(
      padding: padding,
      radius: XtRadius.field,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: spaced,
      ),
    );
  }
}

/// A 15px semibold title inside a form card.
class HostSectionTitle extends StatelessWidget {
  final String text;

  const HostSectionTitle(this.text, {super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Text(
      text,
      style: theme.typography.medium.copyWith(
        fontSize: 15,
        color: XtColors.textPrimary(context),
      ),
    );
  }
}

/// The one drawer input: an [XtField] with an optional leading icon.
class HostPanelField extends StatelessWidget {
  final String placeholder;
  final TextEditingController controller;
  final IconData? leading;
  final double height;
  final bool obscure;

  const HostPanelField({
    super.key,
    required this.placeholder,
    required this.controller,
    this.leading,
    this.height = XtMetrics.controlHeight,
    this.obscure = false,
  });

  @override
  Widget build(BuildContext context) {
    return XtField(
      placeholder: placeholder,
      controller: controller,
      height: height,
      obscure: obscure,
      leading: leading == null
          ? null
          : Icon(leading, size: 14, color: XtColors.textDisabled(context)),
    );
  }
}

/// The drawer title bar: the shared panel header with an optional leading glyph
/// and trailing actions.
class HostDrawerHeader extends StatelessWidget {
  final String title;
  final IconData? leading;
  final List<Widget> actions;

  const HostDrawerHeader({
    super.key,
    required this.title,
    this.leading,
    this.actions = const [],
  });

  @override
  Widget build(BuildContext context) {
    return XtPanelHeader(title: title, leading: leading, actions: actions);
  }
}

/// The ⋯ menu with a destructive "Remove host" entry, shared by every drawer
/// kind (SSH/Telnet/local and serial) so deleting a connection works the same
/// way regardless of its protocol.
class HostRemoveMenu extends StatelessWidget {
  final Future<void> Function() onDelete;

  const HostRemoveMenu({super.key, required this.onDelete});

  @override
  Widget build(BuildContext context) {
    return XtPopupAnchor(
      alignEnd: true,
      gap: 6,
      maxWidth: 180,
      builder: (context, open, toggle) => XtIconButton(
        key: const ValueKey('host-remove-menu'),
        icon: LucideIcons.ellipsis,
        size: 28,
        iconSize: 15,
        selected: open,
        onPressed: toggle,
      ),
      overlayBuilder: (context, close) => XtMenuPopup(
        width: 180,
        children: [
          XtMenuEntry(
            icon: LucideIcons.trash2,
            label: AppLanguage.tr(context, 'Remove host'),
            danger: true,
            onTap: () {
              close();
              onDelete();
            },
          ),
        ],
      ),
    );
  }
}
