/// The live terminal pane: a rio-vt screen streamed from the Rust core over
/// the FFI bridge, painted as styled runs, with real key input, resize, prompt
/// handling (host key / credentials / MFA) and a reconnect action.
///
/// The bridge exposes a cheap version counter, so the pane only pays for a
/// snapshot when the screen actually changed. While the pane is the visible
/// foreground workspace of a resumed app, a [Ticker] reads that counter once
/// per vsync: a tick runs before the frame builds, so output that arrived since
/// the previous frame is painted in the same frame (at most one frame of added
/// latency) instead of waiting for a free-running timer to land. Interaction
/// and output keep the pump hot; after a quiet second it drops to a slow
/// catch-up timer, so an idle terminal does not keep the app at 60 fps. Hidden
/// tabs, the Home screen, a minimised/unfocused window and the native window's
/// own resize/zoom/minimize animation ([windowActivity]) stop the pump
/// entirely.
///
/// Two costs are kept off the frame budget. Screen refreshes are published
/// through value notifiers that only the canvas subscribes to (the 300px tools
/// panel gets a throttled derived snapshot), and the canvas caches its painted
/// content as one `ui.Picture`: a window resize repaints the surface every
/// animation frame, and replaying one recorded picture is far cheaper than
/// re-laying-out the whole grid each time. PTY resizes are coalesced for the
/// same reason — a rio-vt reflow plus a window-change message per resize frame
/// is wasted work that competes with the window animation.
library;

import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:shadcn_flutter/shadcn_flutter.dart';

import '../../bridge/native_bridge.dart';
import '../../platform/platform.dart';
import '../../data/host_os_registry.dart';
import '../../data/hosts.dart';
import '../../l10n/app_language.dart';
import '../../shell/window_activity.dart';
import '../../theme/app_fonts.dart';
import '../../terminal/core_settings.dart';
import '../../terminal/terminal_command_bus.dart';
import '../../theme/app_theme.dart';
import '../../widgets/primitives.dart';
import 'command_bar.dart';
import 'connection_prompt.dart';
import 'mobile_terminal_input.dart';
import 'terminal_tools_panel.dart';

/// Concrete monospace families, in preference order. The generic `monospace`
/// family does not resolve on Windows (Flutter falls back to Segoe UI, a
/// proportional face), so the default is chosen per platform.
const _terminalFallbacks = <String>[
  'Cascadia Mono',
  'Consolas',
  'Courier New',
  'monospace',
];

/// Quiet frames (~1 s at 60 Hz) before the vsync pump backs off to a timer.
const _quietFramesBeforeIdle = 60;

/// Catch-up cadence while the screen is quiet: enough to notice unsolicited
/// output (a build finishing, a new prompt) without keeping the app at 60 fps
/// for a terminal nobody is touching.
const _idlePollInterval = Duration(milliseconds: 240);

/// The tools panel only redraws on this cadence (4 Hz) at most.
const _panelRefresh = Duration(milliseconds: 250);

String _terminalFontFamily(AppFonts fonts) {
  if (fonts.terminalFamily.isNotEmpty) return fonts.terminalFamily;
  if (Platform.isWindows) return 'Consolas';
  if (Platform.isMacOS) return 'Menlo';
  return 'DejaVu Sans Mono';
}

/// The live-session surface the pane drives.
///
/// Production uses [_NativeTerminalSession] on top of [NativeBridge]; widget
/// tests inject a fake through [TerminalView.sessionStarter] so polling,
/// lifecycle pauses and rendering can be exercised without the native core.
abstract interface class TerminalSession {
  /// Cheap change counter: the pane only pulls a snapshot when it advances.
  int get version;

  /// Change counter for the visible grid only (PTY output and resize).
  ///
  /// Metadata-only bumps — resource samples, status text, prompts — advance
  /// [version] but not this one, so the pump can tell interactive output from
  /// background churn and stay off the vsync loop while the shell is idle.
  int get gridVersion;

  /// The decoded core snapshot for the current [version], or null.
  Map<String, dynamic>? snapshot();

  bool send(List<int> bytes);

  /// Pastes clipboard text; the core applies bracketed-paste mode.
  bool paste(String text);

  /// The persisted command-bar history, oldest first.
  List<String> commandHistory();

  /// Appends one command to the persisted command-bar history.
  bool pushCommandHistory(String command);

  /// Forgets every persisted command-bar entry.
  bool clearCommandHistory();

  /// Reports one pointer gesture in grid cells. The core applies the remote
  /// application's xterm mouse encoding and ignores gestures its mode does not
  /// report (or when the application is not tracking the mouse).
  bool sendMouse({
    required String kind,
    int button = -1,
    required int col,
    required int row,
  });

  /// Scrolls the viewport by [lines]: positive goes back into the scrollback,
  /// negative returns toward the live prompt. The core clamps to the available
  /// history and does nothing on the alternate screen, so this returns false
  /// when the visible screen did not move.
  bool scroll(int lines);

  bool resize(int cols, int rows);

  bool answerPrompt(
    int promptId, {
    required bool accept,
    String? username,
    String? password,
    String? text,
  });

  /// Answers a pending `rz` upload prompt with the local files to send.
  /// An empty list cancels the transfer.
  bool answerTransferFiles(int promptId, List<String> files);

  void close();
}

class _NativeTerminalSession implements TerminalSession {
  _NativeTerminalSession(this._bridge, this._handle);

  final NativeBridge _bridge;
  final int _handle;

  @override
  int get version => _bridge.sessionVersion(_handle);

  @override
  int get gridVersion => _bridge.sessionGridVersion(_handle);

  /// Decoded on the UI isolate on purpose.
  ///
  /// The payload is the VISIBLE grid only (the core serialises
  /// `snapshot_rows_json`, not the scrollback) and #143 established that typed
  /// echo has to appear in the same vsync, which an isolate round-trip cannot
  /// guarantee. Off-thread decoding would be a latency regression here; the
  /// SFTP snapshot — potentially megabytes of directory listing — is the one
  /// that offloads (see sftp_view.dart).
  @override
  Map<String, dynamic>? snapshot() {
    final raw = _bridge.sessionSnapshot(_handle);
    if (raw == null) return null;
    try {
      return jsonDecode(raw) as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
  }

  @override
  bool send(List<int> bytes) =>
      _bridge.sendInput(_handle, Uint8List.fromList(bytes));

  @override
  bool paste(String text) => _bridge.sessionPaste(_handle, text);

  @override
  List<String> commandHistory() => _bridge.commandHistory();

  @override
  bool pushCommandHistory(String command) =>
      _bridge.pushCommandHistory(command);

  @override
  bool clearCommandHistory() => _bridge.clearCommandHistory();

  @override
  bool sendMouse({
    required String kind,
    int button = -1,
    required int col,
    required int row,
  }) => _bridge.sessionMouse(
    _handle,
    kind: kind,
    button: button,
    col: col,
    row: row,
  );

  @override
  bool scroll(int lines) => _bridge.sessionScroll(_handle, lines);

  @override
  bool resize(int cols, int rows) => _bridge.resizeSession(_handle, cols, rows);

  @override
  bool answerPrompt(
    int promptId, {
    required bool accept,
    String? username,
    String? password,
    String? text,
  }) => _bridge.answerPrompt(
    _handle,
    promptId,
    accept: accept,
    username: username,
    password: password,
    text: text,
  );

  @override
  bool answerTransferFiles(int promptId, List<String> files) =>
      _bridge.answerSessionFiles(_handle, promptId, files);

  @override
  void close() {
    _bridge.closeSession(_handle);
  }
}

/// The small derived slice of the screen snapshot the tools panel renders.
///
/// Comparing by value keeps [ValueNotifier] from notifying when a tick produced
/// no change the panel can show.
class TerminalPanelData {
  final int matchCount;
  final String? resourceState;
  final Map<String, dynamic>? resource;

  const TerminalPanelData({
    this.matchCount = 0,
    this.resourceState,
    this.resource,
  });

  @override
  bool operator ==(Object other) =>
      other is TerminalPanelData &&
      other.matchCount == matchCount &&
      other.resourceState == resourceState &&
      identical(other.resource, resource);

  @override
  int get hashCode =>
      Object.hash(matchCount, resourceState, identityHashCode(resource));
}

class TerminalView extends StatefulWidget {
  final Host host;
  final AppFonts fonts;
  final TerminalCommandBus? commandBus;
  final CoreSettingsController? settings;

  /// Whether this pane is the visible foreground workspace. Hidden session
  /// tabs and the offstage Home screen set this to false and stop polling.
  final bool active;

  /// Test seam that replaces the native bridge with a fake session.
  final TerminalSession Function()? sessionStarter;

  const TerminalView({
    super.key,
    required this.host,
    required this.fonts,
    this.commandBus,
    this.settings,
    this.active = true,
    this.sessionStarter,
  });

  @override
  State<TerminalView> createState() => _TerminalViewState();
}

class _TerminalViewState extends State<TerminalView>
    with WidgetsBindingObserver {
  TerminalSession? _session;

  /// Frame-aligned pump: one cheap version read per vsync while active.
  Ticker? _pump;

  /// Slow catch-up timer used once the pump has gone quiet.
  Timer? _idleTimer;

  /// Zero-delay pull used when the pump (re)starts or the pane activates.
  Timer? _warmupPull;

  /// Consecutive pumped frames that saw no change.
  int _quietFrames = 0;

  /// Whether the app window is foreground/resumed (lifecycle observer).
  bool _foreground = true;

  Map<String, dynamic>? _screen;
  final ValueNotifier<Map<String, dynamic>?> _frame = ValueNotifier(null);
  final ValueNotifier<TerminalPanelData> _tools = ValueNotifier(
    const TerminalPanelData(),
  );

  /// Narrow-window overlay state for the tools panel.
  bool _toolsOpen = false;
  String? _error;
  bool _closed = false;
  bool _starting = true;
  TerminalSessionStatus _status = TerminalSessionStatus.connecting;
  int _lastVersion = 0;
  int _lastGridVersion = 0;
  DateTime _lastPanelPublish = DateTime.fromMillisecondsSinceEpoch(0);

  /// Raw search text, read when the throttled panel snapshot is derived.
  String _search = '';

  /// Published search text for the terminal canvas highlight and the tools
  /// panel hint. Only those two widgets subscribe, so typing no longer
  /// rebuilds the pane, its LayoutBuilder and the whole tools panel.
  final ValueNotifier<String> _searchQuery = ValueNotifier<String>('');
  List<QuickCommand> _snippets = const [];
  int _lastCommand = 0;

  // The 300px panel does not depend on the window size, yet this view is
  // rebuilt on every window-resize frame. Reusing the identical widget
  // instance lets Flutter skip that subtree entirely.
  Widget? _panel;
  TerminalPanelData? _panelData;
  TerminalSessionStatus? _panelStatus;
  List<QuickCommand>? _panelSnippets;
  AppFonts? _panelFonts;

  /// Terminal font size the cached panel was built for. [AppFonts] mutates in
  /// place (the instance identity never changes), so the identity check alone
  /// would hide size changes from the font-size stepper the panel shows.
  double? _panelTerminalSize;

  // Cell width measurement is cached until the family/size changes: measuring
  // a laid-out TextPainter on every build was pure overhead.
  String? _cellFamily;
  double? _cellSize;
  double _cellWidth = 8;

  // Geometry of the last laid-out grid, for translating pointer positions into
  // grid cells. Assigned during build; pointer handlers run after layout.
  double _pointerCellWidth = 8;
  double _pointerLineHeight = 16;
  double _pointerInset = 0;

  /// Button code of a press that was already forwarded to the remote, or -1.
  ///
  /// This records what the remote received, not what the settings currently
  /// allow: if forwarding is switched off mid-drag the remote is still holding
  /// that button and must be sent the release.
  int _mousePressedButton = -1;

  final FocusNode _focus = FocusNode(debugLabel: 'terminal');
  final FocusNode _searchFocus = FocusNode(debugLabel: 'terminal-search');

  /// The soft-keyboard bridge (mobile only). Its state is the TextInput client
  /// the Android/iOS keyboard talks to.
  final GlobalKey<MobileTerminalInputState> _imeKey =
      GlobalKey<MobileTerminalInputState>();
  bool _imeCtrl = false;

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_globalKey);
    widget.commandBus?.addListener(_onCommand);
    widget.settings?.addListener(_onSettings);
    WidgetsBinding.instance.addObserver(this);
    windowActivity.idle.addListener(_onWindowActivity);
    _foreground =
        (WidgetsBinding.instance.lifecycleState ?? AppLifecycleState.resumed) ==
        AppLifecycleState.resumed;
    _start();
    _loadSnippets();
  }

  Future<void> _loadSnippets() async {
    try {
      final snippets = await loadQuickCommandsFromCore();
      if (mounted) setState(() => _snippets = snippets);
    } catch (_) {
      // The sidebar simply stays empty; terminal input is unaffected.
    }
  }

  void _start() {
    try {
      final session = (widget.sessionStarter ?? _startNative)();
      setState(() {
        _session = session;
        _starting = false;
        _error = null;
        _closed = false;
        _status = TerminalSessionStatus.connecting;
        _lastVersion = 0;
        _lastGridVersion = 0;
      });
      _frame.value = null;
      // The new PTY starts at 80x24; give it the grid the pane is laid out
      // for (the layout may not run again just because the session restarted).
      _applyPendingResize();
      _syncPolling();
      _focus.requestFocus();
    } catch (error) {
      setState(() {
        _error = error is NativeBridgeError ? error.message : '$error';
        _starting = false;
      });
    }
  }

  TerminalSession _startNative() {
    final bridge = NativeBridge.tryLoad();
    if (bridge == null) {
      throw NativeBridgeError(NativeBridge.unavailableMessage());
    }
    final handle = widget.host.ephemeral
        ? bridge.startAdhocSession({
            ...widget.host.toAdhocPayload(),
            'cols': 80,
            'rows': 24,
          })
        : bridge.startSession(widget.host.id, 80, 24);
    return _NativeTerminalSession(bridge, handle);
  }

  /// The pane pumps only while it is visible, the app is resumed, the native
  /// window is not mid-resize/zoom/minimize, and the session is still open.
  bool get _shouldPoll =>
      widget.active &&
      _foreground &&
      windowActivity.isIdle &&
      _session != null &&
      !_closed &&
      _error == null;

  /// The native window started/finished a compositor-driven transition
  /// (live resize, zoom/maximize, minimize/restore).
  ///
  /// The animation frames get the whole budget while it lasts, so the pump
  /// stops; the deferred PTY resize is applied and the newest screen pulled as
  /// soon as it settles, instead of leaving the terminal stale behind it.
  void _onWindowActivity() {
    if (windowActivity.isIdle) {
      _applyPendingResize();
      _syncPolling();
    } else {
      _stopPump();
    }
  }

  /// Starts/stops the frame pump to match [active] + app lifecycle.
  ///
  /// Becoming pollable pulls a snapshot immediately (a hidden tab may have
  /// missed seconds of output), then continues frame-aligned.
  void _syncPolling() {
    if (!_shouldPoll) {
      _stopPump();
      return;
    }
    _startPump();
  }

  /// Runs the pump while the pane is pollable, pulling once immediately.
  ///
  /// The first pull goes through a zero-delay timer rather than an inline
  /// [_tick]: activation happens in `didUpdateWidget`, and publishing to the
  /// frame notifiers there would re-enter the build phase.
  void _startPump() {
    if (!_shouldPoll) return;
    _quietFrames = 0;
    _idleTimer?.cancel();
    _idleTimer = null;
    if (_pump?.isActive ?? false) return;
    final pump = _pump ??= Ticker(_onPumpFrame, debugLabel: 'terminal-pump');
    _warmupPull?.cancel();
    _warmupPull = Timer(Duration.zero, _pullIfDue);
    pump.start();
  }

  void _stopPump() {
    _pump?.stop();
    _idleTimer?.cancel();
    _idleTimer = null;
    _warmupPull?.cancel();
    _warmupPull = null;
    _quietFrames = 0;
  }

  void _pullIfDue() {
    _warmupPull = null;
    if (mounted && _shouldPoll) _tick();
  }

  /// One vsync of the pump.
  ///
  /// Ticker callbacks run in the transient frame phase, before the frame
  /// builds, so a snapshot published here is painted by the same frame. After
  /// [_quietFramesBeforeIdle] unchanged frames the pump stops and a slow timer
  /// takes over: output that arrives while the shell is idle still shows up,
  /// but the app is no longer rendering every vsync.
  void _onPumpFrame(Duration _) {
    if (!mounted) return;
    if (!_shouldPoll) {
      _stopPump();
      return;
    }
    if (_tick()) {
      _quietFrames = 0;
    } else if (++_quietFrames >= _quietFramesBeforeIdle) {
      _pump?.stop();
      _scheduleIdlePoll();
    }
  }

  void _scheduleIdlePoll() {
    _idleTimer?.cancel();
    _idleTimer = Timer(_idlePollInterval, _onIdlePoll);
  }

  void _onIdlePoll() {
    _idleTimer = null;
    if (!mounted) return;
    if (!_shouldPoll) {
      _stopPump();
      return;
    }
    if (_tick()) {
      // Output resumed: go back to painting every frame while it flows.
      _startPump();
    } else {
      _scheduleIdlePoll();
    }
  }

  /// Key input can produce output immediately; make sure the pump is running
  /// hot so the echo is painted on the next vsync. A running pump is left
  /// alone — restarting it per keystroke would only churn frames.
  ///
  /// A disconnected pane is deliberately excluded: [_shouldPoll] stays false,
  /// so the pump can never resume. The one exception is a local scroll, which
  /// still moves the core's viewport behind a dead connection and pulls a
  /// single snapshot through [_tick] instead (see [_scroll]).
  void _requestFastPoll() {
    if (!_shouldPoll) return;
    _quietFrames = 0;
    _startPump();
  }

  /// Pulls the snapshot when the session changed; returns whether the visible
  /// grid moved (interactive output/resize) rather than only metadata.
  ///
  /// [allowClosed] bypasses the disconnected guard for a one-shot pull: a
  /// closed session keeps its native handle, so scrollback still moves, but
  /// the regular pump is off and would never read the new version.
  bool _tick({bool allowClosed = false}) {
    final session = _session;
    if (session == null || (_closed && !allowClosed)) return false;
    final version = session.version;
    if (version == _lastVersion) return false;
    _lastVersion = version;
    final gridVersion = session.gridVersion;
    final gridChanged = gridVersion != _lastGridVersion;
    _lastGridVersion = gridVersion;
    final parsed = session.snapshot();
    if (parsed == null || !mounted) return gridChanged;
    _screen = parsed;
    _frame.value = parsed;
    hostOsRegistry.record(widget.host.id, parsed['remoteOs'] as String?);
    final closed = parsed['closed'] != null;
    final nextStatus = closed
        ? TerminalSessionStatus.disconnected
        : TerminalSessionStatus.connected;
    if (closed != _closed || nextStatus != _status) {
      setState(() {
        _closed = closed;
        _status = nextStatus;
      });
    }
    _publishPanel();
    return gridChanged;
  }

  /// Publishes the throttled derived snapshot the tools panel shows (match
  /// count, resource sample). Full-screen searches are therefore capped at
  /// [_panelRefresh], never at the poll rate.
  void _publishPanel({bool force = false}) {
    final now = DateTime.now();
    if (!force && now.difference(_lastPanelPublish) < _panelRefresh) return;
    _lastPanelPublish = now;
    final query = _search.trim();
    _tools.value = TerminalPanelData(
      matchCount: query.isEmpty ? 0 : _matchCount(_screen, query),
      resourceState: _screen?['resourceState'] as String?,
      resource: _screen?['resource'] as Map<String, dynamic>?,
    );
  }

  void _onSettings() {
    if (mounted) setState(() {});
  }

  void _onSearch(String value) {
    _search = value;
    _searchQuery.value = value;
    // Refresh the derived match count now; the hint text itself listens to
    // [_searchQuery], so this stays a throttled publish.
    _publishPanel(force: true);
  }

  /// Counts non-overlapping matches over the visible rows. Only called from
  /// [_publishPanel], i.e. at most [_panelRefresh] while a query is active.
  int _matchCount(Map<String, dynamic>? screen, String query) {
    final needle = query.toLowerCase();
    final rows = (screen?['rows'] as List?) ?? const [];
    var count = 0;
    for (final entry in rows) {
      final text = ((entry as Map<String, dynamic>)['text'] as String? ?? '')
          .toLowerCase();
      var index = 0;
      while ((index = text.indexOf(needle, index)) != -1) {
        count++;
        index += needle.length;
      }
    }
    return count;
  }

  /// Runs a snippet/command link in this PTY. The bus carries the target host
  /// id, so background tabs never run another tab's command.
  void _onCommand() {
    final bus = widget.commandBus;
    final command = bus?.last;
    if (bus == null || command == null) return;
    if (command.hostId != widget.host.id) return;
    if (bus.sequence == _lastCommand) return;
    _lastCommand = bus.sequence;
    _send([...utf8.encode(command.text), if (command.sendEnter) 13]);
    _focus.requestFocus();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final foreground = state == AppLifecycleState.resumed;
    if (foreground == _foreground) return;
    _foreground = foreground;
    _syncPolling();
  }

  @override
  void didUpdateWidget(TerminalView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.active != widget.active) {
      _syncPolling();
      if (widget.active) {
        // A hidden tab may have skipped PTY resizes; the pane is visible again,
        // so hand it the last grid the layout asked for.
        _applyPendingResize();
        // Offstage children still take part in focus, so without this the
        // previous (now hidden) tab would keep receiving keystrokes. Focus the
        // newly visible pane instead, so typing works right after a tab switch,
        // the Home screen closing, or the SFTP view closing.
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && widget.active) _focus.requestFocus();
        });
      } else {
        // Never let a hidden pane keep primary focus: its global key handler
        // would swallow input meant for whatever is in front.
        _focus.unfocus();
        _searchFocus.unfocus();
      }
    }
    if (oldWidget.commandBus != widget.commandBus) {
      oldWidget.commandBus?.removeListener(_onCommand);
      widget.commandBus?.addListener(_onCommand);
    }
    if (oldWidget.settings != widget.settings) {
      oldWidget.settings?.removeListener(_onSettings);
      widget.settings?.addListener(_onSettings);
    }
  }

  @override
  void dispose() {
    widget.commandBus?.removeListener(_onCommand);
    widget.settings?.removeListener(_onSettings);
    HardwareKeyboard.instance.removeHandler(_globalKey);
    WidgetsBinding.instance.removeObserver(this);
    windowActivity.idle.removeListener(_onWindowActivity);
    _stopPump();
    _pump?.dispose();
    _resizeTimer?.cancel();
    _session?.close();
    _frame.dispose();
    _tools.dispose();
    _searchQuery.dispose();
    _focus.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  void _send(List<int> bytes) {
    final session = _session;
    if (session == null || bytes.isEmpty) return;
    session.send(bytes);
    _requestFastPoll();
  }

  /// A command-bar submission already reached the PTY through the session;
  /// pull the echo on the next frame and give typing back to the terminal.
  void _onCommandBarSent() {
    _requestFastPoll();
    // A hidden pane must never take primary focus (see didUpdateWidget).
    if (widget.active) _focus.requestFocus();
  }

  /// The grid the layout is asking for; applied by [_applyPendingResize].
  int _pendingCols = 0;
  int _pendingRows = 0;

  /// The grid currently applied to the PTY.
  int _cols = 0;
  int _rows = 0;

  /// Reports the grid the pane would like to use.
  ///
  /// Two cases make an immediate PTY resize wasteful. A hidden tab only needs
  /// its size once it is visible again, and during a native window transition
  /// the pane is laid out on every animation frame — reflowing rio-vt and
  /// sending an SSH window-change for each of those frames competes with the
  /// animation itself. Both defer to the next safe moment instead.
  /// How long layout requests are folded together before reaching the PTY.
  static const Duration _resizeCoalesce = Duration(milliseconds: 90);
  Timer? _resizeTimer;

  void _resize(int cols, int rows) {
    if (cols <= 0 || rows <= 0) return;
    _pendingCols = cols;
    _pendingRows = rows;
    // A hidden tab or a native window transition applies its grid when it
    // becomes safe again (see [_applyPendingResize]).
    if (!widget.active || !windowActivity.isIdle) return;
    if (_cols == 0 || _rows == 0) {
      // First layout or a fresh session: apply at once so the PTY does not
      // linger on its provisional 80x24.
      _applyPendingResize();
      return;
    }
    // Layout runs on every frame of the nav-rail width animation, of a
    // splitter drag and of a live resize. One PTY window-change per burst is
    // enough — the core reflows the whole screen on each one.
    _resizeTimer?.cancel();
    _resizeTimer = Timer(_resizeCoalesce, _applyPendingResize);
  }

  void _applyPendingResize() {
    _resizeTimer?.cancel();
    _resizeTimer = null;
    if (!widget.active || !windowActivity.isIdle) return;
    if (_pendingCols <= 0 || _pendingRows <= 0) return;
    if (_pendingCols == _cols && _pendingRows == _rows) return;
    _cols = _pendingCols;
    _rows = _pendingRows;
    _session?.resize(_cols, _rows);
  }

  /// Whether pointer gestures should go to the remote application: the user
  /// kept mouse forwarding on, the application enabled an xterm mouse mode,
  /// and the pane has a live session to send to.
  bool get _mouseForwarding =>
      (widget.settings?.settings.mouseTracking ?? true) &&
      _screen?['mouseTracking'] == true &&
      _session != null &&
      !_starting &&
      _error == null;

  int _mouseButton(int buttons) {
    if (buttons & kPrimaryButton != 0) return 0;
    if (buttons & kMiddleMouseButton != 0) return 1;
    if (buttons & kSecondaryButton != 0) return 2;
    return -1;
  }

  int _clampCell(int value, int limit) {
    if (value < 0) return 0;
    if (value >= limit) return limit - 1;
    return value;
  }

  ({int col, int row}) _mouseCell(Offset position) {
    final column = ((position.dx - _pointerInset) / _pointerCellWidth).floor();
    final row = ((position.dy - _pointerInset) / _pointerLineHeight).floor();
    return (
      col: _clampCell(column, _cols > 0 ? _cols : 1),
      row: _clampCell(row, _rows > 0 ? _rows : 1),
    );
  }

  void _forwardMouse(String kind, {int button = -1, required Offset position}) {
    final cell = _mouseCell(position);
    _session?.sendMouse(
      kind: kind,
      button: button,
      col: cell.col,
      row: cell.row,
    );
  }

  /// A tap on the grid focuses the right thing: the IME on mobile (the
  /// terminal can only receive text through it) and the hardware-key handler
  /// on desktop.
  void _onTerminalTap() {
    if (isMobilePlatform) {
      _imeKey.currentState?.show();
      return;
    }
    _focus.requestFocus();
  }

  void _onPointerDown(PointerDownEvent event) {
    // Desktop focuses its hardware-key handler on press. Mobile waits for the
    // completed tap in `_onTerminalTap`: dragging the scrollbar or selecting
    // text also runs through this listener and must not summon the keyboard.
    if (!isMobilePlatform) _focus.requestFocus();
    if (!_mouseForwarding) return;
    final button = _mouseButton(event.buttons);
    // Secondary click belongs to the desktop context menu, not to the remote
    // application: forwarding it would open the app's menu and press a TUI
    // button at the same time.
    if (button < 0 || button == 2) return;
    _mousePressedButton = button;
    _forwardMouse('press', button: button, position: event.localPosition);
  }

  void _onPointerMove(PointerMoveEvent event) {
    if (!_mouseForwarding) return;
    final button = _mousePressedButton;
    _forwardMouse('move', button: button, position: event.localPosition);
  }

  void _onPointerHover(PointerHoverEvent event) {
    if (!_mouseForwarding) return;
    _forwardMouse('move', button: -1, position: event.localPosition);
  }

  void _onPointerUp(PointerUpEvent event) {
    final button = _mousePressedButton;
    _mousePressedButton = -1;
    _releaseForwardedMouse(button, event.localPosition);
  }

  void _onPointerCancel(PointerCancelEvent event) {
    final button = _mousePressedButton;
    _mousePressedButton = -1;
    // A cancelled gesture must not leave the remote's button stuck down: it
    // already received the press, so it needs the matching release.
    _releaseForwardedMouse(button, event.localPosition);
  }

  /// Releases a press the remote already received.
  ///
  /// Deliberately independent of [_mouseForwarding]: the remote tracking mode
  /// (or the local setting) may have gone away while the button was held, but
  /// the remote still has a pressed button to release.
  void _releaseForwardedMouse(int button, Offset position) {
    if (button < 0) return;
    _forwardMouse('release', button: button, position: position);
  }

  void _onPointerSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent) return;
    final delta = event.scrollDelta.dy;
    if (delta == 0) return;
    if (_mouseForwarding) {
      _forwardMouse(
        delta > 0 ? 'wheelDown' : 'wheelUp',
        position: event.localPosition,
      );
      return;
    }
    // The remote application is not tracking the mouse, so the wheel belongs
    // to the local scrollback instead of being swallowed: wheel down returns
    // toward the live prompt, wheel up goes back into history.
    _scroll(delta > 0 ? -_wheelScrollLines : _wheelScrollLines);
  }

  /// Rows one wheel notch moves the viewport.
  static const int _wheelScrollLines = 3;

  /// Scrolls the viewport and pulls a fresh snapshot when it moved. A no-op at
  /// either end (the core clamps) stays cheap: no version bump, no repaint.
  ///
  /// A disconnected session still keeps its native handle, so the core's
  /// scrollback and offset do move. Periodic polling is off by then, so pull
  /// exactly one snapshot here instead of [_requestFastPoll]: the frozen frame
  /// and the position bar follow the scroll without restarting the pump.
  void _scroll(int lines) {
    if (!(_session?.scroll(lines) ?? false)) return;
    if (_closed) {
      _tick(allowClosed: true);
    } else {
      _requestFastPoll();
    }
  }

  /// Shift+PageUp/PageDown travel one screen minus one row, so the boundary
  /// line stays visible; the viewport height is the grid the layout applied.
  int get _pageScrollLines => _rows > 1 ? _rows - 1 : 10;

  /// Scrolls to the oldest row; the core clamps, so the sentinel is safe.
  void _scrollToTop() => _scroll(1 << 30);

  /// Returns to the live prompt; the core clamps, so the sentinel is safe.
  void _scrollToBottom() => _scroll(-(1 << 30));

  void _answerPrompt(
    int promptId, {
    required bool accept,
    String? username,
    String? password,
    String? text,
  }) {
    _session?.answerPrompt(
      promptId,
      accept: accept,
      username: username,
      password: password,
      text: text,
    );
    _requestFastPoll();
  }

  void _answerTransferFiles(int promptId, List<String> files) {
    _session?.answerTransferFiles(promptId, files);
    _requestFastPoll();
  }

  Future<void> _pasteClipboard() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text;
    if (text == null || text.isEmpty) return;
    _session?.paste(text);
    _requestFastPoll();
  }

  Future<void> _copyVisibleScreen() async {
    await copyScreenText(_screen);
  }

  void _reconnect() {
    _stopPump();
    _session?.close();
    setState(() {
      _session = null;
      _screen = null;
      _closed = false;
      _starting = true;
      _status = TerminalSessionStatus.connecting;
      _lastVersion = 0;
      _lastGridVersion = 0;
      // Force the deferred grid through for the fresh 80x24 session.
      _cols = 0;
      _rows = 0;
    });
    _frame.value = null;
    _tools.value = const TerminalPanelData();
    _start();
  }

  /// Terminal input is captured by a global hardware-key handler gated on this
  /// pane's primary focus, so other shortcuts never fire mid-terminal and the
  /// encoding does not depend on the focus chain's event dispatch.
  bool _globalKey(KeyEvent event) {
    // A hidden tab must never consume keys, even if focus was left behind.
    if (!widget.active || !_focus.hasPrimaryFocus) return false;
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) return false;
    if (HardwareKeyboard.instance.isControlPressed &&
        HardwareKeyboard.instance.isShiftPressed &&
        event.logicalKey == LogicalKeyboardKey.keyF) {
      _searchFocus.requestFocus();
      return true;
    }
    if (HardwareKeyboard.instance.isControlPressed &&
        HardwareKeyboard.instance.isShiftPressed &&
        event.logicalKey == LogicalKeyboardKey.keyC) {
      _copyVisibleScreen();
      return true;
    }
    if (HardwareKeyboard.instance.isControlPressed &&
        HardwareKeyboard.instance.isShiftPressed &&
        event.logicalKey == LogicalKeyboardKey.keyV) {
      _pasteClipboard();
      return true;
    }
    // Scrollback keys, deliberately gated on Shift so a plain PageUp/PageDown
    // (or Home/End) still reaches the remote application.
    final shift = HardwareKeyboard.instance.isShiftPressed;
    if (shift && event.logicalKey == LogicalKeyboardKey.pageUp) {
      _scroll(_pageScrollLines);
      return true;
    }
    if (shift && event.logicalKey == LogicalKeyboardKey.pageDown) {
      _scroll(-_pageScrollLines);
      return true;
    }
    if (shift &&
        HardwareKeyboard.instance.isControlPressed &&
        event.logicalKey == LogicalKeyboardKey.home) {
      _scrollToTop();
      return true;
    }
    if (shift &&
        HardwareKeyboard.instance.isControlPressed &&
        event.logicalKey == LogicalKeyboardKey.end) {
      _scrollToBottom();
      return true;
    }
    final bytes = _encodeKey(event, _screen?['applicationCursor'] == true);
    if (bytes.isNotEmpty) _send(bytes);
    return true;
  }

  /// Measures the cell with the SAME style the painter uses. 'monospace' is
  /// not a real Windows family — Flutter silently falls back to Segoe UI,
  /// which is proportional and makes cells drift away from the glyphs.
  double _cellWidthFor(String fontFamily, double fontSize) {
    if (_cellFamily == fontFamily && _cellSize == fontSize) return _cellWidth;
    final measure = TextPainter(
      text: TextSpan(
        text: 'M' * 10,
        style: TextStyle(
          fontFamily: fontFamily,
          fontFamilyFallback: _terminalFallbacks,
          fontSize: fontSize,
          height: 1,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    _cellWidth = measure.width / 10;
    measure.dispose();
    _cellFamily = fontFamily;
    _cellSize = fontSize;
    return _cellWidth;
  }

  /// The tools panel, cached until one of its own inputs changes.
  ///
  /// A window resize rebuilds this view on every animation frame. Returning
  /// the same widget instance when data/status/search/snippets are unchanged
  /// makes Flutter skip the panel subtree instead of rebuilding its fields,
  /// status rows and snippet list for each frame of the animation.
  Widget _panelWidget(TerminalPanelData data) {
    final cached = _panel;
    if (cached != null &&
        identical(data, _panelData) &&
        _panelStatus == _status &&
        identical(_panelSnippets, _snippets) &&
        identical(_panelFonts, widget.fonts) &&
        _panelTerminalSize == widget.fonts.terminalSize) {
      return cached;
    }
    _panelData = data;
    _panelStatus = _status;
    _panelSnippets = _snippets;
    _panelFonts = widget.fonts;
    _panelTerminalSize = widget.fonts.terminalSize;
    return _panel = TerminalToolsPanel(
      fonts: widget.fonts,
      status: _status,
      search: _search,
      searchQuery: _searchQuery,
      searchFocus: _searchFocus,
      matchCount: data.matchCount,
      resourceState: data.resourceState,
      resource: data.resource,
      onSearch: _onSearch,
      onClear: () {
        _send(const [0x0c]);
        _focus.requestFocus();
      },
      onCopy: () async {
        await copyScreenText(_screen);
        _focus.requestFocus();
      },
      onReconnect: _reconnect,
      snippets: _snippets,
      onRunSnippet: (snippet) {
        _send([...utf8.encode(snippet.command), if (snippet.sendEnter) 13]);
        _focus.requestFocus();
      },
    );
  }

  /// The blocking connect-time prompt, stacked above (and outside) the pointer
  /// listener that forwards mouse reports to the remote.
  ///
  /// A press on the banner — or anywhere on its card — is consumed here and
  /// never reaches the grid handlers, so answering a prompt cannot also press
  /// a button inside a remote TUI.
  Widget _promptOverlay(BuildContext context) {
    return ValueListenableBuilder<Map<String, dynamic>?>(
      valueListenable: _frame,
      builder: (context, screen, _) {
        final prompt = screen?['prompt'] as Map<String, dynamic>?;
        final closed = screen?['closed'] != null;
        if (prompt == null || closed) {
          // A Stack whose only child is a zero-height box would not keep the
          // terminal's bounds; a full-size transparent one does, and it never
          // takes part in hit testing.
          return const Positioned.fill(child: SizedBox.shrink());
        }
        // Captured during build so an answer always targets the prompt this
        // banner was built for, even when the snapshot advances before the tap
        // is delivered.
        final promptId = (prompt['id'] as num?)?.toInt() ?? 0;
        return Positioned(
          left: 12,
          right: 12,
          top: 12,
          child: Listener(
            // The card's padding must swallow clicks too; otherwise a click
            // beside the buttons would fall through to the terminal listener.
            behavior: HitTestBehavior.opaque,
            child: ConnectionPromptBanner(
              // A new prompt (or a replaced one) must not inherit the text
              // fields of the previous prompt.
              key: ValueKey<int>(promptId),
              prompt: prompt,
              onAnswer: (accept, {username, password, text}) => _answerPrompt(
                promptId,
                accept: accept,
                username: username,
                password: password,
                text: text,
              ),
              onAnswerFiles: _answerTransferFiles,
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final fontFamily = _terminalFontFamily(widget.fonts);
    final fontSize = widget.fonts.terminalSize;
    final cellWidth = _cellWidthFor(fontFamily, fontSize);
    final core = widget.settings?.settings ?? const CoreSettings();
    final lineHeight = fontSize * 1.25 * core.lineSpacing;
    final inset = core.padding ? 12.0 : 0.0;

    final terminal = Container(
      key: const ValueKey('terminal-view'),
      color: XtColors.terminal(context),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final cols = ((constraints.maxWidth - inset * 2) / cellWidth)
              .floor()
              .clamp(2, 1000);
          final rows = ((constraints.maxHeight - inset * 2) / lineHeight)
              .floor()
              .clamp(2, 1000);
          _resize(cols, rows);
          _pointerCellWidth = cellWidth;
          _pointerLineHeight = lineHeight;
          _pointerInset = inset;
          return Focus(
            focusNode: _focus,
            autofocus: true,
            child: Stack(
              children: [
                Positioned.fill(
                  // Pointer reporting covers the grid only. The connection
                  // prompt is a sibling painted above this listener, so a click
                  // on one of its buttons answers the prompt instead of being
                  // forwarded to the remote application as a mouse report.
                  child: Listener(
                    behavior: HitTestBehavior.opaque,
                    onPointerDown: _onPointerDown,
                    onPointerMove: _onPointerMove,
                    onPointerHover: _onPointerHover,
                    onPointerUp: _onPointerUp,
                    onPointerCancel: _onPointerCancel,
                    onPointerSignal: _onPointerSignal,
                    child: XtContextMenu(
                      items: [
                        XtMenuItem(
                          label: 'Copy visible screen',
                          icon: LucideIcons.copy,
                          shortcut: const SingleActivator(
                            LogicalKeyboardKey.keyC,
                            control: true,
                            shift: true,
                          ),
                          onSelected: _copyVisibleScreen,
                        ),
                        XtMenuItem(
                          label: 'Paste',
                          icon: LucideIcons.clipboardPaste,
                          shortcut: const SingleActivator(
                            LogicalKeyboardKey.keyV,
                            control: true,
                            shift: true,
                          ),
                          onSelected: _pasteClipboard,
                        ),
                      ],
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: _onTerminalTap,
                        child: _TerminalCanvas(
                          frame: _frame,
                          search: _searchQuery,
                          starting: _starting,
                          error: _error,
                          bold: core.bold,
                          cursorStyle: core.cursorStyle,
                          fontFamily: fontFamily,
                          fontSize: fontSize,
                          cellWidth: cellWidth,
                          lineHeight: lineHeight,
                          inset: inset,
                          onReconnect: _reconnect,
                          onScroll: _scroll,
                        ),
                      ),
                    ),
                  ),
                ),
                _promptOverlay(context),
              ],
            ),
          );
        },
      ),
    );

    final column = Column(
      children: [
        Expanded(
          child: isMobilePlatform
              ? Stack(
                  children: [
                    Positioned.fill(child: terminal),
                    // Tiny, invisible TextInput client: the soft keyboard
                    // writes into it and [MobileTerminalInput] translates the
                    // committed text into PTY bytes.
                    Positioned(
                      left: 0,
                      bottom: 0,
                      child: MobileTerminalInput(key: _imeKey, onBytes: _send),
                    ),
                  ],
                )
              : terminal,
        ),
        // Touch key bar: the Esc/Tab/Ctrl/arrow keys a phone keyboard lacks.
        if (isMobilePlatform)
          MobileKeyBar(
            onBytes: _send,
            ctrl: _imeCtrl,
            onCtrlChanged: (value) {
              setState(() => _imeCtrl = value);
              _imeKey.currentState?.ctrl = value;
            },
          ),
        // The desktop command bar sits below the canvas; the mobile key bar
        // already owns that space, so it is desktop-only.
        if (!isMobilePlatform && !core.hideCmdBar)
          CommandBar(session: _session, onSent: _onCommandBarSent),
      ],
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        final wide = constraints.maxWidth >= XtBreakpoints.medium;
        final panel = RepaintBoundary(
          child: ValueListenableBuilder<TerminalPanelData>(
            valueListenable: _tools,
            builder: (context, data, _) => _panelWidget(data),
          ),
        );
        if (wide) {
          return Row(
            children: [
              Expanded(child: column),
              SizedBox(width: 300, child: panel),
            ],
          );
        }
        // Narrow windows keep the whole canvas usable: the tools panel floats
        // over the terminal instead of squeezing it to a sliver.
        return Stack(
          children: [
            Positioned.fill(child: column),
            Positioned(
              right: 10,
              top: 10,
              child: XtIconButton(
                key: const ValueKey('terminal-tools-toggle'),
                icon: _toolsOpen
                    ? LucideIcons.panelRightClose
                    : LucideIcons.panelRightOpen,
                tooltip: AppLanguage.tr(context, 'Terminal tools'),
                size: 28,
                onPressed: () => setState(() => _toolsOpen = !_toolsOpen),
              ),
            ),
            if (_toolsOpen)
              Positioned(
                right: 8,
                top: 48,
                bottom: 8,
                width: constraints.maxWidth.clamp(220.0, 320.0),
                child: XtCard(
                  padding: EdgeInsets.zero,
                  child: Column(
                    children: [
                      Align(
                        alignment: Alignment.centerRight,
                        child: XtIconButton(
                          icon: LucideIcons.x,
                          tooltip: AppLanguage.tr(context, 'Close'),
                          size: 26,
                          onPressed: () => setState(() => _toolsOpen = false),
                        ),
                      ),
                      Expanded(child: panel),
                    ],
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

/// The terminal surface plus its connect/error/disconnect overlays.
///
/// This widget alone subscribes to the frame stream for the grid: a snapshot
/// tick rebuilds only this subtree, never the tools panel or the surrounding
/// chrome. The blocking connection prompt is rendered by the pane above (and
/// outside) the pointer listener; see `_promptOverlay`.
class _TerminalCanvas extends StatefulWidget {
  final ValueListenable<Map<String, dynamic>?> frame;
  final ValueListenable<String> search;
  final bool starting;
  final String? error;
  final bool bold;
  final String cursorStyle;
  final String fontFamily;
  final double fontSize;
  final double cellWidth;
  final double lineHeight;
  final double inset;
  final VoidCallback onReconnect;

  /// Scrolls the local scrollback by `lines` (positive = older, negative =
  /// toward the live prompt). Used by the draggable scrollbar.
  final ValueChanged<int> onScroll;

  const _TerminalCanvas({
    required this.frame,
    required this.search,
    required this.starting,
    required this.error,
    required this.bold,
    required this.cursorStyle,
    required this.fontFamily,
    required this.fontSize,
    required this.cellWidth,
    required this.lineHeight,
    required this.inset,
    required this.onReconnect,
    required this.onScroll,
  });

  @override
  State<_TerminalCanvas> createState() => _TerminalCanvasState();
}

class _TerminalCanvasState extends State<_TerminalCanvas> {
  /// Glyph painters survive repaints; they are rebuilt only for new text/style.
  final TerminalTextCache _textCache = TerminalTextCache();

  /// The recorded frame survives size-only repaints; see [TerminalPictureCache].
  final TerminalPictureCache _pictureCache = TerminalPictureCache();

  @override
  void didUpdateWidget(_TerminalCanvas oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.fontFamily != widget.fontFamily ||
        oldWidget.fontSize != widget.fontSize ||
        oldWidget.bold != widget.bold) {
      // Old glyph sizes would never be reused; drop them instead of letting
      // the bounded cache carry dead entries. The picture references those
      // painters, so it must go first.
      _pictureCache.clear();
      _textCache.clear();
    }
  }

  @override
  void dispose() {
    _pictureCache.dispose();
    _textCache.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<Map<String, dynamic>?>(
      valueListenable: widget.frame,
      builder: (context, screen, _) {
        final closed = screen?['closed'] != null;
        final scrollOffset = (screen?['scrollOffset'] as num?)?.toInt() ?? 0;
        final historyRows = (screen?['historyRows'] as num?)?.toInt() ?? 0;
        final rowCount =
            (screen?['rowCount'] as num?)?.toInt() ??
            (screen?['rows'] as List?)?.length ??
            0;
        return Stack(
          children: [
            Positioned.fill(
              child: Padding(
                padding: EdgeInsets.all(widget.inset),
                // The clip keeps a picture recorded for the previous window
                // size from drawing outside the pane mid-resize. A rectangular
                // clip is cheap (no save layer).
                child: RepaintBoundary(
                  child: ClipRect(
                    // Only the highlight depends on the query; subscribing
                    // here keeps a keystroke from rebuilding the pane around
                    // this painter.
                    child: ValueListenableBuilder<String>(
                      valueListenable: widget.search,
                      builder: (context, query, _) => CustomPaint(
                        key: const ValueKey('terminal-canvas'),
                        painter: TerminalPainter(
                          screen: screen,
                          search: query,
                          bold: widget.bold,
                          cursorStyle: widget.cursorStyle,
                          fontFamily: widget.fontFamily,
                          fontSize: widget.fontSize,
                          cellWidth: widget.cellWidth,
                          lineHeight: widget.lineHeight,
                          textCache: _textCache,
                          pictureCache: _pictureCache,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            // Mounted as soon as there is scrollback, so the user can grab it
            // from the live prompt instead of first wheel-scrolling to make it
            // appear. Its hit strip is narrow and sits above the grid: a drag
            // is consumed here and never forwarded to a remote application
            // that tracks the mouse.
            if (historyRows > 0)
              Positioned(
                top: widget.inset + 6,
                bottom: widget.inset + 6,
                right: 2,
                child: _TerminalScrollbar(
                  offset: scrollOffset,
                  historyRows: historyRows,
                  visibleRows: rowCount,
                  onScroll: widget.onScroll,
                ),
              ),
            if (widget.starting)
              Center(
                child: Text(
                  AppLanguage.tr(context, 'Connecting…'),
                  style: TextStyle(color: XtColors.textSecondary(context)),
                ),
              ),
            if (widget.error != null)
              Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        AppLanguage.tr(context, 'Terminal unavailable'),
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: XtColors.dangerText(context),
                          fontSize: 13,
                        ),
                      ),
                      const SizedBox(height: 6),
                      // Core/bridge error text stays verbatim (it names the
                      // technical cause); only the heading is translated.
                      Text(
                        _displayError(context, widget.error!),
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: XtColors.dangerText(context),
                          fontSize: 13,
                        ),
                      ),
                      const SizedBox(height: 12),
                      XtActionButton(
                        label: AppLanguage.tr(context, 'Retry'),
                        variant: XtActionVariant.secondary,
                        onPressed: widget.onReconnect,
                      ),
                    ],
                  ),
                ),
              ),
            if (closed && widget.error == null)
              Center(
                child: _StatusCard(
                  title: AppLanguage.tr(context, 'Disconnected'),
                  detail: '${screen?['closed'] ?? ''}',
                  actionLabel: AppLanguage.tr(context, 'Reconnect'),
                  onAction: widget.onReconnect,
                ),
              ),
          ],
        );
      },
    );
  }
}

/// The terminal's scrollback scrollbar: a thin track plus a thumb that can be
/// dragged (or clicked) to move anywhere in the history.
///
/// The thumb is sized by the visible/total row ratio and travels from the bottom
/// (live prompt) to the top (oldest row). At rest it is deliberately faint and
/// only [trackWidth] wide; hovering or dragging widens and brightens it. The
/// widget owns an optimistic offset while dragging so a fast drag sends one
/// relative scroll per pointer move instead of waiting for a snapshot round
/// trip, and the core clamps every request at the ends.
class _TerminalScrollbar extends StatefulWidget {
  const _TerminalScrollbar({
    required this.offset,
    required this.historyRows,
    required this.visibleRows,
    required this.onScroll,
  });

  /// Rows scrolled back from the live bottom (0 = live, historyRows = top).
  final int offset;

  /// Rows available above the live screen.
  final int historyRows;

  /// Rows in the visible grid; 0 before the first layout/snapshot.
  final int visibleRows;

  /// Relative scroll request (positive = older, negative = toward live).
  final ValueChanged<int> onScroll;

  /// Visual width of the thumb, and the width of the hover/drag strip.
  static const double trackWidth = 3;
  static const double hitWidth = 12;

  @override
  State<_TerminalScrollbar> createState() => _TerminalScrollbarState();
}

class _TerminalScrollbarState extends State<_TerminalScrollbar> {
  static const double _minThumbHeight = 20;
  static const Color _trackColor = Color(0x1FFFFFFF);
  static const Color _thumbColor = Color(0x66FFFFFF);
  static const Color _thumbActiveColor = Color(0xAAFFFFFF);
  static const int _wheelLines = 3;

  bool _hovering = false;
  bool _dragging = false;

  /// Offset this drag has already asked the core for; `null` while idle.
  int? _dragOffset;

  /// Where inside the thumb the pointer grabbed it, in local pixels.
  double _dragAnchor = 0;

  bool get _active => _hovering || _dragging;

  void _seekTo(int target) {
    final clamped = target.clamp(0, widget.historyRows);
    final current = _dragOffset ?? widget.offset;
    final delta = clamped - current;
    if (delta == 0) return;
    _dragOffset = clamped;
    widget.onScroll(delta);
  }

  void _onDragStart(DragStartDetails details, double track, double thumb) {
    final y = details.localPosition.dy;
    final currentTop = _thumbTop(track, thumb);
    setState(() {
      _dragging = true;
      if (y >= currentTop && y <= currentTop + thumb) {
        _dragAnchor = y - currentTop;
      } else {
        // A grab anywhere else on the strip jumps the thumb under the pointer
        // first, then keeps dragging from there (file-manager semantics).
        _dragAnchor = thumb / 2;
        _dragOffset = widget.offset;
        _dragTopTo(y - _dragAnchor, track, thumb);
      }
    });
  }

  void _onDragUpdate(DragUpdateDetails details, double track, double thumb) {
    _dragTopTo(details.localPosition.dy - _dragAnchor, track, thumb);
  }

  void _dragTopTo(double top, double track, double thumb) {
    final travel = track - thumb;
    if (travel <= 0) return;
    final clampedTop = top.clamp(0.0, travel);
    final progress = 1 - clampedTop / travel; // 1 = top of history
    _seekTo((progress * widget.historyRows).round());
  }

  void _onDragEnd() {
    setState(() {
      _dragging = false;
      _dragOffset = null;
    });
  }

  double _thumbHeight(double track) {
    final total = widget.historyRows + widget.visibleRows;
    final fraction = total <= 0
        ? 1.0
        : (widget.visibleRows / total).clamp(0.05, 1.0);
    final minThumb = _minThumbHeight.clamp(0.0, track);
    return (track * fraction).clamp(minThumb, track);
  }

  double _thumbTop(double track, double thumb) {
    final travel = track - thumb;
    if (travel <= 0) return 0;
    final offset = _dragOffset ?? widget.offset;
    final progress = widget.historyRows <= 0
        ? 1.0
        : (offset / widget.historyRows).clamp(0.0, 1.0);
    return travel * (1 - progress);
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final track = constraints.maxHeight;
        if (track <= 0) return const SizedBox.shrink();
        final thumb = _thumbHeight(track);
        final top = _thumbTop(track, thumb);
        final width = _active
            ? _TerminalScrollbar.trackWidth + 2
            : _TerminalScrollbar.trackWidth;
        return MouseRegion(
          cursor: _dragging
              ? SystemMouseCursors.grabbing
              : SystemMouseCursors.grab,
          onEnter: (_) => setState(() => _hovering = true),
          onExit: (_) => setState(() => _hovering = false),
          child: GestureDetector(
            key: const ValueKey('terminal-scrollbar'),
            behavior: HitTestBehavior.opaque,
            onVerticalDragStart: (details) =>
                _onDragStart(details, track, thumb),
            onVerticalDragUpdate: (details) =>
                _onDragUpdate(details, track, thumb),
            onVerticalDragEnd: (_) => _onDragEnd(),
            onVerticalDragCancel: _onDragEnd,
            onTapDown: (details) {
              // Clicking the strip jumps the viewport under the pointer.
              setState(() {
                _dragOffset = widget.offset;
                _dragAnchor = thumb / 2;
                _dragTopTo(
                  details.localPosition.dy - _dragAnchor,
                  track,
                  thumb,
                );
                _dragOffset = null;
              });
            },
            child: Listener(
              onPointerSignal: (event) {
                if (event is! PointerScrollEvent) return;
                if (event.scrollDelta.dy == 0) return;
                widget.onScroll(
                  event.scrollDelta.dy > 0 ? -_wheelLines : _wheelLines,
                );
              },
              child: SizedBox(
                key: const ValueKey('terminal-scrollbar-thumb'),
                width: _TerminalScrollbar.hitWidth,
                height: track,
                child: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    Positioned(
                      left: (_TerminalScrollbar.hitWidth - 1) / 2,
                      top: 0,
                      bottom: 0,
                      width: 1,
                      child: ColoredBox(
                        color: _trackColor.withValues(
                          alpha: _active ? 0.55 : 0.25,
                        ),
                      ),
                    ),
                    Positioned(
                      left: (_TerminalScrollbar.hitWidth - width) / 2,
                      top: top,
                      width: width,
                      height: thumb,
                      child: DecoratedBox(
                        key: const ValueKey('terminal-scrollbar-thumb-handle'),
                        decoration: BoxDecoration(
                          color: _active ? _thumbActiveColor : _thumbColor,
                          borderRadius: BorderRadius.circular(width / 2),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

String _displayError(BuildContext context, String error) =>
    error == NativeBridge.unavailableMessage()
    ? AppLanguage.tr(context, error)
    : error;

/// Encodes one key event into the bytes a PTY expects (xterm conventions).
List<int> _encodeKey(KeyEvent event, bool applicationCursor) {
  final ctrl = HardwareKeyboard.instance.isControlPressed;
  final alt = HardwareKeyboard.instance.isAltPressed;
  final key = event.logicalKey;

  List<int>? bytes;
  if (key == LogicalKeyboardKey.enter ||
      key == LogicalKeyboardKey.numpadEnter) {
    bytes = [13];
  } else if (key == LogicalKeyboardKey.backspace) {
    bytes = [127];
  } else if (key == LogicalKeyboardKey.tab) {
    bytes = HardwareKeyboard.instance.isShiftPressed ? [27, 91, 90] : [9];
  } else if (key == LogicalKeyboardKey.escape) {
    bytes = [27];
  } else if (key == LogicalKeyboardKey.arrowUp) {
    bytes = applicationCursor ? [27, 79, 65] : [27, 91, 65];
  } else if (key == LogicalKeyboardKey.arrowDown) {
    bytes = applicationCursor ? [27, 79, 66] : [27, 91, 66];
  } else if (key == LogicalKeyboardKey.arrowRight) {
    bytes = applicationCursor ? [27, 79, 67] : [27, 91, 67];
  } else if (key == LogicalKeyboardKey.arrowLeft) {
    bytes = applicationCursor ? [27, 79, 68] : [27, 91, 68];
  } else if (key == LogicalKeyboardKey.home) {
    bytes = applicationCursor ? [27, 79, 72] : [27, 91, 72];
  } else if (key == LogicalKeyboardKey.end) {
    bytes = applicationCursor ? [27, 79, 70] : [27, 91, 70];
  } else if (key == LogicalKeyboardKey.insert) {
    bytes = [27, 91, 50, 126];
  } else if (key == LogicalKeyboardKey.delete) {
    bytes = [27, 91, 51, 126];
  } else if (key == LogicalKeyboardKey.pageUp) {
    bytes = [27, 91, 53, 126];
  } else if (key == LogicalKeyboardKey.pageDown) {
    bytes = [27, 91, 54, 126];
  } else if (key == LogicalKeyboardKey.f1) {
    bytes = [27, 79, 80];
  } else if (key == LogicalKeyboardKey.f2) {
    bytes = [27, 79, 81];
  } else if (key == LogicalKeyboardKey.f3) {
    bytes = [27, 79, 82];
  } else if (key == LogicalKeyboardKey.f4) {
    bytes = [27, 79, 83];
  } else if (key == LogicalKeyboardKey.f5) {
    bytes = [27, 91, 49, 53, 126];
  } else if (key == LogicalKeyboardKey.f6) {
    bytes = [27, 91, 49, 55, 126];
  } else if (key == LogicalKeyboardKey.f7) {
    bytes = [27, 91, 49, 56, 126];
  } else if (key == LogicalKeyboardKey.f8) {
    bytes = [27, 91, 49, 57, 126];
  } else if (key == LogicalKeyboardKey.f9) {
    bytes = [27, 91, 50, 48, 126];
  } else if (key == LogicalKeyboardKey.f10) {
    bytes = [27, 91, 50, 49, 126];
  } else if (key == LogicalKeyboardKey.f11) {
    bytes = [27, 91, 50, 51, 126];
  } else if (key == LogicalKeyboardKey.f12) {
    bytes = [27, 91, 50, 52, 126];
  } else {
    var character = event.character;
    if (character == null || character.isEmpty) {
      // Some input paths (and injected key messages) carry no character; fall
      // back to the key label so typing still reaches the PTY.
      final label = key.keyLabel;
      if (label.length == 1) {
        final letter = label.toLowerCase();
        character = letter != label && !HardwareKeyboard.instance.isShiftPressed
            ? letter
            : label;
      }
    }
    if (character != null && character.isNotEmpty) {
      if (ctrl) {
        final code = character.toLowerCase().codeUnitAt(0);
        if (code >= 97 && code <= 122) {
          bytes = [code - 96];
        } else if (character == '@') {
          bytes = [0];
        } else if (character == '[') {
          bytes = [27];
        } else if (character == r'\') {
          bytes = [28];
        } else if (character == ']') {
          bytes = [29];
        } else if (character == '^') {
          bytes = [30];
        } else if (character == '_') {
          bytes = [31];
        } else if (character == '?') {
          bytes = [127];
        }
      }
      bytes ??= utf8.encode(character);
    }
  }
  if (bytes != null && alt && bytes.length == 1 && bytes.first >= 32) {
    return [27, ...bytes];
  }
  return bytes ?? const [];
}

/// Bounded LRU cache of laid-out glyph [TextPainter]s.
///
/// Repaints (cursor blink aside, every frame while output streams) reuse the
/// laid-out painter of unchanged runs instead of re-running text layout for the
/// whole screen. The cache is bounded so a full-screen scroll cannot grow it
/// without limit; [dispose] releases every cached painter.
class TerminalTextCache {
  /// Hard cap on cached painters (a 2500x1300 screen has well under this many
  /// distinct runs; the cap mostly protects against scroll churn).
  static const int maxEntries = 512;

  final LinkedHashMap<(String, String, double, Color, bool), TextPainter>
  _entries =
      LinkedHashMap<(String, String, double, Color, bool), TextPainter>();

  /// Number of cached entries (test/diagnostic surface).
  int get length => _entries.length;

  TextPainter obtain({
    required String text,
    required String fontFamily,
    required double fontSize,
    required Color color,
    required bool bold,
  }) {
    final key = (text, fontFamily, fontSize, color, bold);
    final cached = _entries.remove(key);
    if (cached != null) {
      // Re-insert to mark it most-recently used.
      _entries[key] = cached;
      return cached;
    }
    final painter = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(
          fontFamily: fontFamily,
          fontFamilyFallback: _terminalFallbacks,
          fontSize: fontSize,
          height: 1,
          color: color,
          fontWeight: bold ? FontWeight.w700 : FontWeight.w400,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    _entries[key] = painter;
    if (_entries.length > maxEntries) {
      final oldest = _entries.keys.first;
      _entries.remove(oldest)?.dispose();
    }
    return painter;
  }

  void clear() {
    for (final painter in _entries.values) {
      painter.dispose();
    }
    _entries.clear();
  }

  void dispose() => clear();
}

/// Identity of one painted terminal frame (the snapshot plus every paint
/// setting that changes what the frame looks like).
///
/// A record compares by value, and the snapshot is a plain `Map` (identity
/// equality), so the same snapshot object reused by a rebuild matches while a
/// new one from the bridge never does.
typedef TerminalFrameKey = (
  Map<String, dynamic>? screen,
  String search,
  bool bold,
  String cursorStyle,
  String fontFamily,
  double fontSize,
  double cellWidth,
  double lineHeight,
);

/// Caches the painted terminal content as one recorded [ui.Picture].
///
/// A full terminal repaint is hundreds of styled glyph runs. `CustomPaint`
/// repaints its whole layer whenever its size changes, so during a window
/// resize/zoom every animation frame used to replay the entire grid — the
/// jank that made macOS maximise feel heavy. Recording the rows once per
/// snapshot and replaying that picture turns a size-only repaint into a single
/// draw call; content is re-recorded only when the snapshot or a paint setting
/// actually changed.
class TerminalPictureCache {
  ui.Picture? _picture;
  TerminalFrameKey? _key;

  /// Number of pictures recorded so far (test/diagnostic surface).
  int get recordings => _recordings;
  int _recordings = 0;

  /// The picture for exactly [key], or null when it has to be recorded again.
  ui.Picture? match(TerminalFrameKey key) {
    final picture = _picture;
    if (picture == null || _key != key) return null;
    return picture;
  }

  void store(TerminalFrameKey key, ui.Picture picture) {
    _picture?.dispose();
    _picture = picture;
    _key = key;
    _recordings++;
  }

  void clear() {
    _picture?.dispose();
    _picture = null;
    _key = null;
  }

  void dispose() => clear();
}

class TerminalPainter extends CustomPainter {
  final Map<String, dynamic>? screen;
  final String search;
  final bool bold;
  final String cursorStyle;
  final String fontFamily;
  final double fontSize;
  final double cellWidth;
  final double lineHeight;
  final TerminalTextCache textCache;
  final TerminalPictureCache pictureCache;

  TerminalPainter({
    required this.screen,
    required this.search,
    required this.bold,
    required this.cursorStyle,
    required this.fontFamily,
    required this.fontSize,
    required this.cellWidth,
    required this.lineHeight,
    required this.textCache,
    required this.pictureCache,
  });

  // The terminal surface and its default ink stay fixed in both themes: a
  // terminal is expected to be dark, and these are the fallback colours the
  // ANSI palette below is drawn against. They are deliberately not theme
  // tokens, unlike every surrounding piece of chrome.
  static const _defaultFg = Color(0xFFDDDDDD);
  static const _defaultBg = Color(0xFF0A0A0A);
  static const _cursorColor = Color(0xFFFFFFFF);
  static const _whiteWash = Color(0x40FFFFFF);

  // Reused across every run/rect in a paint; drawing commands copy the paint
  // values, so one instance is enough for the whole frame.
  final Paint _fillPaint = Paint()..color = _defaultBg;
  final Paint _runPaint = Paint();
  final Paint _highlightPaint = Paint()..color = _whiteWash;
  final Paint _cursorPaint = Paint()..color = _cursorColor;

  TerminalFrameKey get _frameKey => (
    screen,
    search,
    bold,
    cursorStyle,
    fontFamily,
    fontSize,
    cellWidth,
    lineHeight,
  );

  @override
  void paint(Canvas canvas, Size size) {
    // The background always covers the current size: a cached picture may have
    // been recorded for the previous window size during a resize.
    canvas.drawRect(Offset.zero & size, _fillPaint);
    final key = _frameKey;
    final cached = pictureCache.match(key);
    if (cached != null) {
      canvas.drawPicture(cached);
      return;
    }
    // Drop the previous picture before recording a new one: recording can
    // evict glyph painters from the bounded text cache, and a live picture may
    // not keep referencing painters that are about to be disposed.
    pictureCache.clear();
    final recorder = ui.PictureRecorder();
    final content = Canvas(recorder);
    _paintContent(content);
    final picture = recorder.endRecording();
    pictureCache.store(key, picture);
    canvas.drawPicture(picture);
  }

  /// Paints the grid (rows, search highlights, cursor) without the background
  /// fill, so the result can be recorded once and replayed on later repaints.
  void _paintContent(Canvas canvas) {
    final query = search.trim().toLowerCase();
    final rows = (screen?['rows'] as List?) ?? const [];
    for (var rowIndex = 0; rowIndex < rows.length; rowIndex++) {
      final row = rows[rowIndex] as Map<String, dynamic>;
      final runs = (row['runs'] as List?) ?? const [];
      if (query.isNotEmpty) {
        _highlightMatches(canvas, rowIndex, row, query);
      }
      var x = 0.0;
      for (final entry in runs) {
        final run = entry as Map<String, dynamic>;
        final cells = (run['c'] as num?)?.toInt() ?? 0;
        final style = (run['s'] as Map<String, dynamic>?) ?? const {};
        final width = cells * cellWidth;
        var fg = _color(style['fg'], _defaultFg) ?? _defaultFg;
        var bg = _color(style['bg'], null);
        if (style['i'] == true) {
          final previous = fg;
          fg = bg ?? _defaultBg;
          bg = previous;
        }
        if (bg != null && bg.a > 0) {
          _runPaint.color = bg;
          canvas.drawRect(
            Rect.fromLTWH(x, rowIndex * lineHeight, width, lineHeight),
            _runPaint,
          );
        }
        final text = (run['t'] as String?) ?? '';
        if (text.isNotEmpty) {
          final painter = textCache.obtain(
            text: text,
            fontFamily: fontFamily,
            fontSize: fontSize,
            color: fg,
            bold: style['b'] == true,
          );
          painter.paint(
            canvas,
            Offset(
              x,
              rowIndex * lineHeight + (lineHeight - painter.height) / 2,
            ),
          );
        }
        x += width;
      }
    }
    // The snapshot cursor is the live prompt position. It is meaningless over
    // scrollback, so hide it while the user is scrolled back; the input still
    // reaches the PTY, the view just does not claim the cursor is visible
    // there.
    final scrolled = ((screen?['scrollOffset'] as num?)?.toInt() ?? 0) > 0;
    final cursor = screen?['cursor'] as List?;
    if (!scrolled && cursor != null && screen?['cursorHidden'] != true) {
      final row = (cursor[0] as num).toInt();
      final col = (cursor[1] as num).toInt();
      final x = col * cellWidth;
      final y = row * lineHeight;
      switch (cursorStyle) {
        case 'bar':
          canvas.drawRect(Rect.fromLTWH(x, y, 2, lineHeight), _cursorPaint);
        case 'underline':
          canvas.drawRect(
            Rect.fromLTWH(x, y + lineHeight - 2, cellWidth, 2),
            _cursorPaint,
          );
        default:
          canvas.drawRect(
            Rect.fromLTWH(x, y, cellWidth, lineHeight),
            _cursorPaint,
          );
      }
    }
  }

  void _highlightMatches(
    Canvas canvas,
    int rowIndex,
    Map<String, dynamic> row,
    String query,
  ) {
    final text = ((row['text'] as String?) ?? '').toLowerCase();
    // Search highlight is painted over terminal content, so it is a fixed
    // translucent wash rather than a theme surface.
    var index = 0;
    while ((index = text.indexOf(query, index)) != -1) {
      canvas.drawRect(
        Rect.fromLTWH(
          index * cellWidth,
          rowIndex * lineHeight,
          query.length * cellWidth,
          lineHeight,
        ),
        _highlightPaint,
      );
      index += query.length;
    }
  }

  Color? _color(dynamic value, Color? fallback) {
    if (value == null) return fallback;
    if (value is Map) {
      final rgb = value['rgb'];
      if (rgb is List && rgb.length >= 3) {
        return Color.fromARGB(
          255,
          (rgb[0] as num).toInt(),
          (rgb[1] as num).toInt(),
          (rgb[2] as num).toInt(),
        );
      }
      final index = value['idx'];
      if (index is num) return _ansiPalette[index.toInt() % 256];
    }
    return fallback;
  }

  @override
  bool shouldRepaint(TerminalPainter oldDelegate) =>
      !identical(oldDelegate.screen, screen) ||
      oldDelegate.search != search ||
      oldDelegate.bold != bold ||
      oldDelegate.cursorStyle != cursorStyle ||
      oldDelegate.fontFamily != fontFamily ||
      oldDelegate.fontSize != fontSize ||
      oldDelegate.cellWidth != cellWidth ||
      oldDelegate.lineHeight != lineHeight;

  static final List<Color> _ansiPalette = _buildPalette();

  static List<Color> _buildPalette() {
    const base = <int>[
      0xFF000000,
      0xFFCD3131,
      0xFF0DBC79,
      0xFFE5E510,
      0xFF2472C8,
      0xFFBC3FBC,
      0xFF11A8CD,
      0xFFE5E5E5,
      0xFF666666,
      0xFFF14C4C,
      0xFF23D18B,
      0xFFF5F543,
      0xFF3B8EEA,
      0xFFD670D6,
      0xFF29B8DB,
      0xFFE5E5E5,
    ];
    final palette = <Color>[for (final v in base) Color(v)];
    const steps = <int>[0, 95, 135, 175, 215, 255];
    for (final r in steps) {
      for (final g in steps) {
        for (final b in steps) {
          palette.add(Color.fromARGB(255, r, g, b));
        }
      }
    }
    for (var i = 0; i < 24; i++) {
      final level = 8 + i * 10;
      palette.add(Color.fromARGB(255, level, level, level));
    }
    return palette;
  }
}

/// The blocking connect-time prompt (host key / credentials / MFA) as a banner
/// over the terminal — the answer goes back through the bridge to the paused
/// auth flow.
class _StatusCard extends StatelessWidget {
  final String title;
  final String detail;
  final String actionLabel;
  final VoidCallback onAction;

  const _StatusCard({
    required this.title,
    required this.detail,
    required this.actionLabel,
    required this.onAction,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return XtCard(
      padding: const EdgeInsets.all(16),
      radius: XtRadius.field,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            title,
            style: theme.typography.semiBold.copyWith(
              fontSize: 14,
              color: XtColors.textPrimary(context),
            ),
          ),
          if (detail.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              detail,
              textAlign: TextAlign.center,
              style: theme.typography.normal.copyWith(
                fontSize: 12,
                color: XtColors.textSecondary(context),
              ),
            ),
          ],
          const SizedBox(height: 10),
          XtActionButton(
            label: actionLabel,
            variant: XtActionVariant.primary,
            onPressed: onAction,
          ),
        ],
      ),
    );
  }
}
