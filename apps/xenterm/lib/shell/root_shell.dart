/// The root shell: a two-column spine — the labelled navigation rail (182px)
/// and the content area. The rail carries the screens; Settings anchors its
/// bottom, keeping app-wide actions apart from navigation.
library;

import 'dart:isolate';

import 'package:shadcn_flutter/shadcn_flutter.dart';

import '../platform/platform.dart';
import '../theme/app_theme.dart';
import '../widgets/lucide_extra_icons.dart';
import '../widgets/primitives.dart';
import 'title_bar.dart';
import '../l10n/app_language.dart';
import '../screens/hosts/hosts_screen.dart';
import '../screens/forwards/forwards_screen.dart';
import '../screens/known_hosts/known_hosts_screen.dart';
import '../screens/snippets/snippets_screen.dart';
import '../screens/keychain/keychain_screen.dart';
import '../screens/logs/logs_screen.dart';
import '../screens/settings/settings_screen.dart';
import '../screens/terminal/terminal_screen.dart';
import '../bridge/native_bridge.dart';
import '../data/hosts.dart';
import '../terminal/core_settings.dart';
import '../terminal/terminal_command_bus.dart';
import '../theme/app_fonts.dart';

enum NavDestination {
  hosts,
  keys,
  forwards,
  snippets,
  knownHosts,
  logs,
  settings,
}

// Every rail screen is backed by real core data (sessions, quick commands,
// known hosts, forwards, keys, transcripts, settings).

class RootShell extends StatefulWidget {
  final bool lightTheme;
  final ValueChanged<bool> onThemeChanged;
  final AppFonts fonts;
  final CoreSettingsController settings;
  final Future<List<Host>> Function()? hostsLoader;

  /// Test/alternate hook for the startup update check. The default runs the
  /// real bridge call on a background isolate.
  final Future<Map<String, dynamic>?> Function()? checkForUpdate;

  const RootShell({
    super.key,
    required this.lightTheme,
    required this.onThemeChanged,
    required this.fonts,
    required this.settings,
    this.hostsLoader,
    this.checkForUpdate,
  });

  @override
  State<RootShell> createState() => _RootShellState();
}

class _RootShellState extends State<RootShell> {
  NavDestination _active = NavDestination.hosts;
  final List<Host> _openHosts = <Host>[];
  String? _activeHostId;
  bool _terminalSftp = false;

  /// Rail visibility: null = follow the window width (collapsed below the
  /// medium breakpoint), true/false = the user's explicit choice for this
  /// session. Nothing is persisted.
  bool? _railUserChoice;
  final TerminalCommandBus _commands = TerminalCommandBus();
  final ValueNotifier<int> _newHostRequest = ValueNotifier<int>(0);

  /// GitHub's latest release, when the startup check found a newer build.
  Map<String, dynamic>? _updateReport;
  bool _updateCheckStarted = false;
  bool _updateDismissed = false;

  @override
  void initState() {
    super.initState();
    widget.settings.addListener(_onSettingsLoaded);
    WidgetsBinding.instance.addPostFrameCallback((_) => _maybeCheckUpdates());
  }

  void _onSettingsLoaded() {
    if (widget.settings.loaded) _maybeCheckUpdates();
  }

  /// Runs at most once per app session when update checks are enabled. The
  /// network call lives in an isolate; no bridge (tests, unsupported hosts)
  /// or a failed request simply leaves the banner hidden.
  Future<void> _maybeCheckUpdates() async {
    // Mobile stores own their updates (App Store / Play); the desktop release
    // feed is not a valid install source there.
    if (!isDesktopPlatform) return;
    if (_updateCheckStarted || !mounted || !widget.settings.loaded) return;
    if (!widget.settings.settings.updateCheckEnabled) return;
    _updateCheckStarted = true;
    try {
      final report = await (widget.checkForUpdate ?? _checkForUpdateFromCore)();
      if (!mounted || report == null) return;
      if (report['ok'] == true && report['available'] == true) {
        setState(() => _updateReport = report);
      }
    } catch (_) {
      // Update checks are best-effort; startup must never fail because GitHub
      // is unreachable or rate-limited.
    }
  }

  /// Runs the blocking update check off the UI thread.
  static Future<Map<String, dynamic>?> _checkForUpdateFromCore() {
    return Isolate.run(() {
      final bridge = NativeBridge.tryLoad();
      return bridge?.checkForUpdate();
    });
  }

  void _openHost(Host host) {
    setState(() {
      if (!_openHosts.any((h) => h.id == host.id)) _openHosts.add(host);
      _activeHostId = host.id;
      // The terminal gets the full width; the hamburger brings the rail back.
      _railUserChoice = false;
    });
  }

  bool _railOpen(BuildContext context) =>
      _railUserChoice ??
      MediaQuery.sizeOf(context).width >= XtBreakpoints.medium;

  void _toggleRail(BuildContext context) {
    final open = _railOpen(context);
    setState(() => _railUserChoice = !open);
  }

  /// The title bar's + opens a fresh editor on the Hosts screen.
  void _requestNewHost() {
    setState(() {
      _active = NavDestination.hosts;
      _activeHostId = null;
      _terminalSftp = false;
    });
    // HostsScreen may be built by this same frame; notify after it mounts.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _newHostRequest.value++;
    });
  }

  @override
  void dispose() {
    widget.settings.removeListener(_onSettingsLoaded);
    _newHostRequest.dispose();
    _commands.dispose();
    super.dispose();
  }

  void _closeHost(String id) {
    setState(() {
      _openHosts.removeWhere((h) => h.id == id);
      if (_activeHostId == id) {
        _activeHostId = null;
        _terminalSftp = false;
      }
      // Restore the automatic rail state whenever the workspace becomes empty.
      // A batch close (Close all) can clear the active tab first, so the last
      // close must not depend on it still matching [id].
      if (_openHosts.isEmpty) _railUserChoice = null;
    });
  }

  static const List<(NavDestination, String, IconData)> _destinations = [
    (NavDestination.hosts, 'Home', LucideIcons.server),
    (NavDestination.keys, 'Keychain', LucideIcons.keyRound),
    (NavDestination.forwards, 'Tunnels', LucideIcons.arrowLeftRight),
    (NavDestination.snippets, 'Snippets', LucideIcons.braces),
    (NavDestination.knownHosts, 'Known Hosts', LucideIcons.shieldCheck),
    (NavDestination.logs, 'Logs', LucideIcons.circleAlert),
  ];

  @override
  Widget build(BuildContext context) {
    final railOpen = _railOpen(context);
    return Scaffold(
      backgroundColor: XtColors.page(context),
      child: SafeArea(
        top: isMobilePlatform,
        bottom: isMobilePlatform,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // The title bar repaints on tab hover/close affordances; keeping it
            // in its own layer stops those frames from touching the workspace.
            RepaintBoundary(
              child: TitleBar(
                openHosts: _openHosts,
                activeHostId: _activeHostId,
                onSelectHost: (id) => setState(() {
                  _activeHostId = id;
                  _terminalSftp = false;
                }),
                onCloseHost: _closeHost,
                onNewTab: _requestNewHost,
                showSftp: _terminalSftp,
                onToggleSftp: () =>
                    setState(() => _terminalSftp = !_terminalSftp),
                onToggleSidebar: () => _toggleRail(context),
              ),
            ),
            if (isDesktopPlatform && _updateReport != null && !_updateDismissed)
              Container(
                color: XtColors.sunken(context),
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 8,
                ),
                child: Row(
                  children: [
                    Icon(
                      LucideIcons.download,
                      size: 16,
                      color: XtColors.accent(context),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      // Selectable so the release URL can be copied out of the
                      // banner; the app ships without a URL launcher.
                      child: SelectableText(
                        '${AppLanguage.tr(context, 'A newer XenTerm build is available')}'
                        ': ${_updateReport!['latest'] ?? ''} — '
                        '${_updateReport!['url'] ?? ''}',
                        style: Theme.of(context).typography.normal.copyWith(
                          fontSize: 12,
                          color: XtColors.textPrimary(context),
                        ),
                      ),
                    ),
                    XtActionButton(
                      label: AppLanguage.tr(context, 'Dismiss'),
                      onPressed: () => setState(() => _updateDismissed = true),
                    ),
                  ],
                ),
              ),
            Expanded(
              child: _withRail(
                context,
                railOpen: railOpen,
                workspace: Stack(
                  children: [
                    for (final host in _openHosts)
                      Positioned.fill(
                        child: Offstage(
                          offstage: host.id != _activeHostId,
                          child: TerminalScreen(
                            key: ValueKey('workspace-${host.id}'),
                            host: host,
                            fonts: widget.fonts,
                            settings: widget.settings,
                            showSftp: host.id == _activeHostId && _terminalSftp,
                            commandBus: _commands,
                            active: host.id == _activeHostId,
                          ),
                        ),
                      ),
                    if (_activeHostId == null)
                      Positioned.fill(child: _screenFor(_active)),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// The navigation rail plus the workspace.
  ///
  /// Desktop animates the rail's width in a Row. Mobile shows the same rail as
  /// an overlay drawer over the workspace, so a 400px-wide phone never loses a
  /// third of its terminal to a permanently visible rail.
  Widget _withRail(
    BuildContext context, {
    required bool railOpen,
    required Widget workspace,
  }) {
    final rail = _NavRail(
      active: _active,
      destinations: _destinations,
      onSelect: (d) => setState(() {
        _active = d;
        // Choosing a screen in the rail parks the session tabs; clicking a tab
        // in the title bar brings them back.
        _activeHostId = null;
        _terminalSftp = false;
        // The mobile rail is an overlay drawer: choosing a destination has to
        // dismiss it and its scrim, unlike the persistent desktop rail.
        if (isMobilePlatform) _railUserChoice = false;
      }),
    );
    if (isMobilePlatform) {
      return Stack(
        children: [
          Positioned.fill(child: workspace),
          if (railOpen) ...[
            Positioned.fill(
              child: GestureDetector(
                key: const ValueKey('mobile-rail-scrim'),
                behavior: HitTestBehavior.opaque,
                onTap: () => setState(() => _railUserChoice = false),
                child: const ColoredBox(color: Color(0x99000000)),
              ),
            ),
            Positioned(
              left: 0,
              top: 0,
              bottom: 0,
              width: XtMetrics.navRailWidth,
              child: ColoredBox(
                key: const ValueKey('mobile-rail-drawer'),
                color: XtColors.chrome(context),
                child: rail,
              ),
            ),
          ],
        ],
      );
    }
    return Row(
      children: [
        // Collapsible rail: fixed-width content clipped by an animated
        // 0⇄182px box (no squashing mid-animation). The RepaintBoundary
        // isolates paint only; the terminal pane coalesces PTY resizes.
        RepaintBoundary(
          child: ClipRect(
            child: AnimatedContainer(
              key: const ValueKey('nav-rail'),
              duration: XtMotion.micro,
              curve: XtMotion.easeOut,
              width: railOpen ? XtMetrics.navRailWidth : 0,
              child: OverflowBox(
                alignment: Alignment.centerLeft,
                minWidth: XtMetrics.navRailWidth,
                maxWidth: XtMetrics.navRailWidth,
                child: rail,
              ),
            ),
          ),
        ),
        Expanded(child: workspace),
      ],
    );
  }

  Widget _screenFor(NavDestination destination) {
    return switch (destination) {
      NavDestination.hosts => HostsScreen(
        onConnect: _openHost,
        loadHosts: widget.hostsLoader,
        newHostRequest: _newHostRequest,
      ),
      NavDestination.keys => const KeychainScreen(),
      NavDestination.logs => const LogsScreen(),
      NavDestination.settings => SettingsScreen(
        lightTheme: widget.lightTheme,
        onThemeChanged: widget.onThemeChanged,
        fonts: widget.fonts,
        settings: widget.settings,
      ),
      NavDestination.forwards => const ForwardsScreen(),
      NavDestination.snippets => const SnippetsScreen(),
      NavDestination.knownHosts => const KnownHostsScreen(),
    };
  }
}

/// The labelled navigation rail: 36px entries, selected = chip, hover = wash.
/// Settings sits at the bottom.
class _NavRail extends StatelessWidget {
  final NavDestination active;
  final List<(NavDestination, String, IconData)> destinations;
  final ValueChanged<NavDestination> onSelect;

  const _NavRail({
    required this.active,
    required this.destinations,
    required this.onSelect,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      color: XtColors.chrome(context),
      padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final (destination, title, icon) in destinations)
            _RailItem(
              icon: icon,
              glyphBuilder: switch (destination) {
                NavDestination.knownHosts => (
                  size,
                  color,
                ) => FingerprintPatternIcon(size: size, color: color),
                NavDestination.logs => (size, color) => ClipboardClockIcon(
                  size: size,
                  color: color,
                ),
                _ => null,
              },
              label: AppLanguage.tr(context, title),
              selected: destination == active,
              onTap: () => onSelect(destination),
            ),
          const Spacer(),
          const XtDivider(),
          const SizedBox(height: 4),
          _RailItem(
            icon: LucideIcons.settings2,
            label: AppLanguage.tr(context, 'Settings'),
            selected: active == NavDestination.settings,
            onTap: () => onSelect(NavDestination.settings),
          ),
        ],
      ),
    );
  }
}

class _RailItem extends StatelessWidget {
  final IconData icon;

  /// Overrides the font glyph (for icons newer than the bundled set).
  final Widget Function(double size, Color color)? glyphBuilder;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  const _RailItem({
    required this.icon,
    this.glyphBuilder,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final foreground = selected
        ? XtColors.textPrimary(context)
        : XtColors.textSecondary(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: XtHoverRow(
        onTap: onTap,
        selected: selected,
        height: 36,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        child: Row(
          children: [
            glyphBuilder?.call(16, foreground) ??
                Icon(icon, size: 16, color: foreground),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.typography.normal.copyWith(
                  fontSize: 15,
                  color: foreground,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
