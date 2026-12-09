/// The SFTP workspace: a real remote browser over the core's SFTP worker.
///
/// The view opens a dedicated SSH/SFTP connection for the host, polls the
/// core's snapshot, and performs real directory navigation, uploads, downloads,
/// folder creation and deletion. It is not a mock: every action is a command to
/// the Rust worker and every row comes from a live listing.
///
/// The layout follows the shared [XtBreakpoints]: from `medium` up the folder
/// tree and the file list sit side by side; between `compact` and `medium` the
/// tree becomes an overlay drawer and the file list takes the whole width;
/// below `compact` the toolbar turns into a path bar plus icon actions and rows
/// collapse to a name with a size subtitle. Column width is derived from the
/// space the file list actually gets, so a narrow window never overflows.
///
/// Polling pauses while the view is hidden, the app is suspended, or the native
/// window is mid resize/zoom/minimize ([windowActivity]) so the OS window
/// animation keeps the whole frame budget. A tick rebuilds the tree/list only
/// when the listing actually changed; transfer-only updates travel through a
/// dedicated [ValueNotifier] so progress bars never repaint the list.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:isolate';
import 'dart:math' as math;

import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:shadcn_flutter/shadcn_flutter.dart';

import '../../bridge/native_bridge.dart';
import '../../data/hosts.dart';
import '../../l10n/app_language.dart';
import '../../shell/window_activity.dart';
import '../../terminal/core_settings.dart';
import '../../theme/app_field.dart';
import '../../theme/app_theme.dart';
import '../../widgets/primitives.dart';
import 'connection_prompt.dart';

/// Fixed file-row height: a constant extent keeps the list's layout pass cheap
/// and its scroll offsets stable across polls.
const double _entryExtent = 34;

/// Two-line rows (name + size subtitle) below [XtBreakpoints.compact].
const double _compactEntryExtent = 46;

/// Fixed folder-tree row height.
const double _treeExtent = 28;

/// Side-by-side folder tree width (the brief allows a fixed 220–260 px pane).
const double _treePaneWidth = 240;

/// Overlay folder drawer width below [XtBreakpoints.medium].
const double _treeDrawerMaxWidth = 280;

/// File list column widths. Only shown when the file area is wide enough.
const double _sizeColumnWidth = 84;
const double _modifiedColumnWidth = 140;
const double _modeColumnWidth = 78;

TextStyle _monoStyle(
  BuildContext context, {
  double size = 12.5,
  Color? color,
}) => TextStyle(
  fontFamily: 'Consolas',
  fontFamilyFallback: const ['Menlo', 'Courier New'],
  fontSize: size,
  color: color ?? XtColors.textPrimary(context),
);

String _formatSize(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  if (bytes < 1024 * 1024 * 1024) {
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
  return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(1)} GB';
}

String _formatDate(int seconds) {
  if (seconds <= 0) return '—';
  final value = DateTime.fromMillisecondsSinceEpoch(
    seconds * 1000,
    isUtc: true,
  ).toLocal();
  String two(int n) => n.toString().padLeft(2, '0');
  return '${value.year}-${two(value.month)}-${two(value.day)} '
      '${two(value.hour)}:${two(value.minute)}';
}

/// A pre-formatted row. Formatting happens once per snapshot instead of once
/// per build/scroll frame, keeping the list's build methods free of string work.
class _EntryView {
  final SftpEntry entry;
  final String size;
  final String modified;

  const _EntryView({
    required this.entry,
    required this.size,
    required this.modified,
  });
}

/// Which optional columns the file list can afford for a given width.
class _FileColumns {
  final bool size;
  final bool modified;
  final bool mode;

  const _FileColumns({
    required this.size,
    required this.modified,
    required this.mode,
  });

  const _FileColumns.none() : size = false, modified = false, mode = false;

  /// Resolves the columns from the window band and the width the file list
  /// actually gets:
  /// * wide ([XtBreakpoints.wide]): Size, Modified and Mode;
  /// * medium: Size and Modified;
  /// * compact/medium band: Size only;
  /// * below [XtBreakpoints.compact]: no columns (two-line compact rows).
  ///
  /// The pane-width guards keep a narrow split pane from squeezing the name
  /// column even when the window band would allow the extra column.
  factory _FileColumns.forLayout({
    required double windowWidth,
    required double paneWidth,
    required bool compact,
  }) {
    if (compact) return const _FileColumns.none();
    final wide = windowWidth >= XtBreakpoints.wide;
    final medium = windowWidth >= XtBreakpoints.medium;
    final showSize = paneWidth >= 400;
    final showModified = showSize && (wide || (medium && paneWidth >= 620));
    final showMode = showSize && wide;
    return _FileColumns(size: showSize, modified: showModified, mode: showMode);
  }
}

/// The live SFTP worker the view drives.
///
/// Production uses [_NativeSftpSession] on top of [NativeBridge]; widget tests
/// inject a fake through [SftpView.sessionStarter] so polling, lifecycle
/// pauses and rendering are testable without the native core.
abstract interface class SftpSession {
  /// Cheap change counter: a snapshot is pulled only when it advances.
  int get version;

  /// The decoded worker snapshot, or null when one cannot be read.
  SftpSnapshot? snapshot();

  /// The worker snapshot as raw JSON, or null when it cannot be read.
  ///
  /// Lets the view decide whether decoding is cheap enough to run inline or
  /// has to move off the UI isolate (see [_SftpViewState._tick]).
  String? rawSnapshot();

  bool list(String path);

  bool refresh();

  bool toggleTree(String path);

  bool download(String remote, String localDir);

  bool upload(String local);

  bool createFolder(String name);

  bool delete(String path);

  bool answerPrompt(
    int promptId, {
    required bool accept,
    String? username,
    String? password,
    String? text,
  });

  void close();
}

class _NativeSftpSession implements SftpSession {
  _NativeSftpSession(this._bridge, this._handle);

  final NativeBridge _bridge;
  final int _handle;

  @override
  int get version => _bridge.sftpVersion(_handle);

  @override
  String? rawSnapshot() => _bridge.sftpSnapshot(_handle);

  @override
  SftpSnapshot? snapshot() {
    final raw = rawSnapshot();
    if (raw == null) return null;
    try {
      return SftpSnapshot.fromCoreJson(
        (jsonDecode(raw) as Map).cast<String, dynamic>(),
      );
    } catch (_) {
      return null;
    }
  }

  @override
  bool list(String path) => _bridge.sftpList(_handle, path);

  @override
  bool refresh() => _bridge.sftpRefresh(_handle);

  @override
  bool toggleTree(String path) => _bridge.sftpToggleTree(_handle, path);

  @override
  bool download(String remote, String localDir) =>
      _bridge.sftpDownload(_handle, remote, localDir);

  @override
  bool upload(String local) => _bridge.sftpUpload(_handle, local);

  @override
  bool createFolder(String name) => _bridge.sftpMkdir(_handle, name);

  @override
  bool delete(String path) => _bridge.sftpDelete(_handle, path);

  @override
  bool answerPrompt(
    int promptId, {
    required bool accept,
    String? username,
    String? password,
    String? text,
  }) => _bridge.answerSftpPrompt(
    _handle,
    promptId,
    accept: accept,
    username: username,
    password: password,
    text: text,
  );

  @override
  void close() {
    _bridge.sftpClose(_handle);
  }
}

class SftpView extends StatefulWidget {
  final Host host;
  final CoreSettingsController? settings;

  /// Whether this view is the visible foreground workspace. The terminal and
  /// the SFTP view share one slot, so the hidden one stops polling.
  final bool active;

  /// Test seam that replaces the native bridge with a fake session.
  final SftpSession Function()? sessionStarter;

  /// Test seam for the download directory picker.
  final Future<String?> Function()? pickDownloadDirectory;
  final Future<String?> Function()? pickUploadFile;

  const SftpView({
    super.key,
    required this.host,
    this.settings,
    this.active = true,
    this.sessionStarter,
    this.pickDownloadDirectory,
    this.pickUploadFile,
  });

  @override
  State<SftpView> createState() => _SftpViewState();
}

class _SftpViewState extends State<SftpView> with WidgetsBindingObserver {
  SftpSession? _session;
  Timer? _poll;
  SftpSnapshot _snapshot = const SftpSnapshot();

  /// Transfer progress is split out of [setState]: a transfer-only tick updates
  /// this notifier and repaints only the transfer strip, never the file list.
  final ValueNotifier<List<SftpTransfer>> _transfers = ValueNotifier(const []);

  String? _error;
  bool _starting = true;
  int _lastVersion = 0;
  bool _foreground = true;

  /// From `medium` up: is the side-by-side folder pane visible?
  bool _treeVisible = true;

  /// Below `medium`: is the overlay folder drawer open? Hidden by default so
  /// the file list gets the full window on narrow screens.
  bool _treeOpen = false;

  /// The core seeds the root open, but its first listing can race that
  /// command; expand `/` once here so the tree never opens bare.
  bool _autoExpandedRoot = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    windowActivity.idle.addListener(_onWindowActivity);
    _foreground =
        (WidgetsBinding.instance.lifecycleState ?? AppLifecycleState.resumed) ==
        AppLifecycleState.resumed;
    _start();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final foreground = state == AppLifecycleState.resumed;
    if (foreground == _foreground) return;
    _foreground = foreground;
    _syncPolling();
  }

  /// Live resize / zoom / minimize swaps the app into a compositor-driven
  /// animation where every frame repaints the whole surface; a 10 Hz listing
  /// poll on top of it only steals budget, so pause until it settles.
  void _onWindowActivity() {
    _syncPolling();
  }

  @override
  void didUpdateWidget(SftpView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.active != widget.active) _syncPolling();
  }

  /// Polls only while visible in a resumed window whose native frame is not
  /// animating; the hidden terminal/SFTP twin, minimized windows and resize
  /// transitions stop the timer instead of paying 10 Hz.
  bool get _shouldPoll =>
      widget.active &&
      _foreground &&
      windowActivity.isIdle &&
      _session != null &&
      !_starting;

  void _syncPolling() {
    if (!_shouldPoll) {
      _poll?.cancel();
      _poll = null;
      return;
    }
    if (_poll != null) return;
    // Zero-delay first poll instead of an inline tick: activation can happen
    // mid-build (didUpdateWidget), where setState would re-enter the build.
    _poll = Timer(Duration.zero, () {
      if (!mounted) return;
      unawaited(_tick());
      if (!_shouldPoll) return;
      _poll?.cancel();
      _poll = Timer.periodic(
        const Duration(milliseconds: 100),
        (_) => unawaited(_tick()),
      );
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    windowActivity.idle.removeListener(_onWindowActivity);
    _poll?.cancel();
    _session?.close();
    _transfers.dispose();
    super.dispose();
  }

  void _start() {
    if (widget.host.protocol != 'ssh') {
      setState(() {
        _starting = false;
        _error = 'SFTP needs an SSH host.';
      });
      return;
    }
    try {
      final session = (widget.sessionStarter ?? _startNative)();
      setState(() {
        _session = session;
        _starting = false;
        _error = null;
        _lastVersion = 0;
        _autoExpandedRoot = false;
      });
      _syncPolling();
    } catch (error) {
      setState(() {
        _starting = false;
        _error = error is NativeBridgeError ? error.message : '$error';
      });
    }
  }

  SftpSession _startNative() {
    final bridge = NativeBridge.tryLoad();
    if (bridge == null) {
      throw NativeBridgeError(NativeBridge.unavailableMessage());
    }
    return _NativeSftpSession(bridge, bridge.startSftp(widget.host.id));
  }

  /// Payload size above which a snapshot is decoded on a worker isolate.
  ///
  /// A directory with tens of thousands of entries serialises to megabytes;
  /// decoding that on the UI thread would block a frame on every 100ms poll.
  /// Small listings stay inline — an isolate round-trip costs more than the
  /// decode for the ordinary case.
  static const int _offloadDecodeThreshold = 256 * 1024;

  static SftpSnapshot? _decodeSnapshot(Object? decoded) {
    try {
      return SftpSnapshot.fromCoreJson(
        (decoded as Map).cast<String, dynamic>(),
      );
    } catch (_) {
      return null;
    }
  }

  Future<void> _tick() async {
    final session = _session;
    if (session == null) return;
    final version = session.version;
    // The version gate is what keeps idle polling from rebuilding at 10 Hz.
    if (version == _lastVersion) return;
    _lastVersion = version;

    final raw = session.rawSnapshot();
    SftpSnapshot? snapshot;
    if (raw == null) {
      snapshot = session.snapshot();
    } else if (raw.length >= _offloadDecodeThreshold) {
      final decoded = await Isolate.run(() => jsonDecode(raw));
      // A newer poll may have superseded this one while the isolate decoded;
      // publishing the stale snapshot would make the list jump backwards.
      if (!mounted || session.version != version) return;
      snapshot = _decodeSnapshot(decoded);
    } else {
      try {
        snapshot = _decodeSnapshot(jsonDecode(raw));
      } catch (_) {
        snapshot = null;
      }
    }
    if (snapshot == null || !mounted) return;
    // Bind the promoted value: reading a nullable local inside the setState
    // closure keeps flow analysis from promoting it below.
    final parsed = snapshot;

    final previous = _snapshot;
    final transfersChanged = !_sameTransfers(
      previous.transfers,
      parsed.transfers,
    );
    if (_sameListing(previous, parsed)) {
      // Transfer progress moved but the listing did not: keep the tree/list
      // widget tree untouched and let the strip's notifier repaint itself.
      _snapshot = parsed;
    } else {
      setState(() => _snapshot = parsed);
    }
    if (transfersChanged) _transfers.value = parsed.transfers;

    if (!_autoExpandedRoot && parsed.tree.isNotEmpty) {
      _autoExpandedRoot = true;
      final root = parsed.tree.firstWhere(
        (node) => node.path == '/',
        orElse: () => parsed.tree.first,
      );
      if (!root.expanded) {
        session.toggleTree(root.path);
      }
    }
  }

  /// Cheap structural comparison: a snapshot whose only difference is transfer
  /// progress must not rebuild the folder tree or the file list.
  bool _sameListing(SftpSnapshot a, SftpSnapshot b) {
    return a.path == b.path &&
        a.loading == b.loading &&
        a.error == b.error &&
        a.status == b.status &&
        a.closed == b.closed &&
        _samePrompt(a.prompt, b.prompt) &&
        _sameEntries(a.entries, b.entries) &&
        _sameTree(a.tree, b.tree);
  }

  static bool _sameEntries(List<SftpEntry> a, List<SftpEntry> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      final x = a[i];
      final y = b[i];
      if (x.path != y.path ||
          x.name != y.name ||
          x.isDir != y.isDir ||
          x.size != y.size ||
          x.modified != y.modified ||
          x.mode != y.mode) {
        return false;
      }
    }
    return true;
  }

  static bool _sameTree(List<SftpTreeNode> a, List<SftpTreeNode> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      final x = a[i];
      final y = b[i];
      if (x.path != y.path ||
          x.name != y.name ||
          x.depth != y.depth ||
          x.expanded != y.expanded ||
          x.hasChildren != y.hasChildren) {
        return false;
      }
    }
    return true;
  }

  static bool _sameTransfers(List<SftpTransfer> a, List<SftpTransfer> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      final x = a[i];
      final y = b[i];
      if (x.id != y.id ||
          x.name != y.name ||
          x.upload != y.upload ||
          x.transferred != y.transferred ||
          x.total != y.total ||
          x.state != y.state ||
          x.message != y.message) {
        return false;
      }
    }
    return true;
  }

  static bool _samePrompt(Map<String, dynamic>? a, Map<String, dynamic>? b) {
    if (identical(a, b)) return true;
    if (a == null || b == null) return false;
    if (a.length != b.length) return false;
    for (final key in a.keys) {
      if (!b.containsKey(key) || '${a[key]}' != '${b[key]}') return false;
    }
    return true;
  }

  void _retry() {
    _poll?.cancel();
    _poll = null;
    _session?.close();
    _transfers.value = const [];
    setState(() {
      _session = null;
      _snapshot = const SftpSnapshot();
      _error = null;
      _starting = true;
      _lastVersion = 0;
      _autoExpandedRoot = false;
    });
    _start();
  }

  Future<String?> _downloadDirectory() async {
    final core = widget.settings?.settings;
    final configured = core?.downloadDir ?? '';
    // "Always ask" wins over the configured folder; without it a configured
    // folder is used directly (the documented "fixed in settings" behaviour).
    if (core?.downloadAlwaysAsk != true && configured.isNotEmpty) {
      return configured;
    }
    final picker = widget.pickDownloadDirectory ?? getDirectoryPath;
    return picker();
  }

  Future<void> _download(SftpEntry entry) async {
    final directory = await _downloadDirectory();
    if (directory == null || directory.isEmpty) return;
    _session?.download(entry.path, directory);
  }

  Future<void> _upload() async {
    final picker = widget.pickUploadFile;
    final file = picker != null ? await picker() : (await openFile())?.path;
    if (file == null || file.isEmpty) return;
    _session?.upload(file);
  }

  /// Static bridge errors are translated; core-supplied detail text is shown
  /// verbatim because it names the technical cause.
  String _errorText(BuildContext context, String error) {
    if (error == NativeBridge.unavailableMessage() ||
        error == 'SFTP needs an SSH host.') {
      return AppLanguage.tr(context, error);
    }
    return error;
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      color: XtColors.page(context),
      child: Column(
        children: [
          XtPanelHeader(
            title: 'SFTP · ${widget.host.label}',
            height: 40,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            actions: [
              if (_starting)
                const SizedBox(
                  width: 12,
                  height: 12,
                  child: CircularProgressIndicator(strokeWidth: 1.5),
                ),
            ],
          ),
          Expanded(
            child: LayoutBuilder(
              builder: (context, constraints) =>
                  _buildWorkspace(context, constraints.maxWidth),
            ),
          ),
        ],
      ),
    );
  }

  /// One responsive workspace: split tree + list when wide enough, otherwise
  /// the list with an optional overlay drawer.
  Widget _buildWorkspace(BuildContext context, double width) {
    final sideBySide = width >= XtBreakpoints.medium;
    final tree = SftpTree(
      nodes: _snapshot.tree,
      currentPath: _snapshot.path,
      onOpen: (path) {
        _session?.list(path);
        // Navigating from the wide pane keeps it open; on a narrow window the
        // drawer is a navigation overlay, so it closes behind the choice.
        if (!sideBySide) setState(() => _treeOpen = false);
      },
      onToggle: (path) => _session?.toggleTree(path),
      onRefresh: () => _session?.refresh(),
    );
    final fileArea = _buildFileArea(context, width);

    if (sideBySide) {
      return Row(
        children: [
          if (_treeVisible) ...[
            SizedBox(width: _treePaneWidth, child: tree),
            Container(width: 1, color: XtColors.hairline(context)),
          ],
          Expanded(child: fileArea),
        ],
      );
    }

    return Stack(
      children: [
        Positioned.fill(child: fileArea),
        if (_treeOpen) ...[
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => setState(() => _treeOpen = false),
              child: const ColoredBox(color: Color(0x66000000)),
            ),
          ),
          Positioned(
            top: 0,
            bottom: 0,
            left: 0,
            width: math.min(_treeDrawerMaxWidth, width * 0.82),
            child: _TreeDrawer(
              onClose: () => setState(() => _treeOpen = false),
              child: tree,
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildFileArea(BuildContext context, double width) {
    final sideBySide = width >= XtBreakpoints.medium;
    // On a narrow window the folder drawer floats above the list: the list
    // stays visible but must not keep the keyboard while the drawer is open.
    final drawerOpen = !sideBySide && _treeOpen;
    final browser = _error != null
        ? XtEmptyState(
            icon: LucideIcons.triangleAlert,
            danger: true,
            title: AppLanguage.tr(context, 'SFTP unavailable'),
            message: _errorText(context, _error!),
            action: XtActionButton(
              label: AppLanguage.tr(context, 'Retry'),
              variant: XtActionVariant.secondary,
              onPressed: _retry,
            ),
          )
        : SftpBrowser(
            snapshot: _snapshot,
            active: widget.active && !drawerOpen,
            windowWidth: width,
            treeOpen: sideBySide ? _treeVisible : _treeOpen,
            onToggleTree: () {
              setState(() {
                if (sideBySide) {
                  _treeVisible = !_treeVisible;
                } else {
                  _treeOpen = !_treeOpen;
                }
              });
            },
            onOpenDirectory: (path) => _session?.list(path),
            onRefresh: () => _session?.refresh(),
            onDownload: _download,
            onUpload: _upload,
            onCreateFolder: (name) => _session?.createFolder(name),
            onDelete: (entry) => _session?.delete(entry.path),
          );

    return Column(
      children: [
        Expanded(
          child: Stack(
            children: [
              Positioned.fill(child: browser),
              if (_snapshot.prompt != null && _error == null)
                Positioned(
                  left: 12,
                  right: 12,
                  top: 12,
                  child: ConnectionPromptBanner(
                    prompt: _snapshot.prompt!,
                    onAnswer: (accept, {username, password, text}) {
                      final session = _session;
                      if (session == null) return;
                      final promptId =
                          (_snapshot.prompt?['id'] as num?)?.toInt() ?? 0;
                      session.answerPrompt(
                        promptId,
                        accept: accept,
                        username: username,
                        password: password,
                        text: text,
                      );
                    },
                  ),
                ),
            ],
          ),
        ),
        // The transfer strip owns its own repaint boundary and only rebuilds
        // when the coalesced transfer list changes.
        ValueListenableBuilder<List<SftpTransfer>>(
          valueListenable: _transfers,
          builder: (context, transfers, _) {
            if (transfers.isEmpty) return const SizedBox.shrink();
            return _TransferStrip(
              transfers: transfers,
              compact: width < XtBreakpoints.compact,
            );
          },
        ),
      ],
    );
  }
}

/// The overlay folder drawer used below [XtBreakpoints.medium].
class _TreeDrawer extends StatelessWidget {
  final Widget child;
  final VoidCallback onClose;

  const _TreeDrawer({required this.child, required this.onClose});

  @override
  Widget build(BuildContext context) {
    return Container(
      key: const ValueKey('sftp-tree-drawer'),
      decoration: BoxDecoration(
        color: XtColors.sunken(context),
        border: Border(right: BorderSide(color: XtColors.hairline(context))),
        boxShadow: [
          BoxShadow(
            color: XtColors.shadow(context),
            blurRadius: 18,
            offset: const Offset(4, 0),
          ),
        ],
      ),
      child: Column(
        children: [
          Container(
            height: 40,
            padding: const EdgeInsets.only(left: 12, right: 4),
            decoration: BoxDecoration(
              border: Border(
                bottom: BorderSide(color: XtColors.hairline(context)),
              ),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    AppLanguage.tr(context, 'Folders'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      color: XtColors.textSecondary(context),
                    ),
                  ),
                ),
                XtIconButton(
                  key: const ValueKey('sftp-tree-close'),
                  icon: LucideIcons.x,
                  tooltip: AppLanguage.tr(context, 'Close'),
                  size: 28,
                  iconSize: 14,
                  onPressed: onClose,
                ),
              ],
            ),
          ),
          Expanded(child: child),
        ],
      ),
    );
  }
}

/// The remote folder tree (directories only), rooted at "/".
class SftpTree extends StatelessWidget {
  final List<SftpTreeNode> nodes;
  final ValueChanged<String>? onOpen;
  final ValueChanged<String>? onToggle;
  final VoidCallback? onRefresh;
  final String? currentPath;

  const SftpTree({
    super.key,
    required this.nodes,
    this.onOpen,
    this.onToggle,
    this.onRefresh,
    this.currentPath,
  });

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: ColoredBox(
        color: XtColors.sunken(context),
        child: nodes.isEmpty
            ? Center(
                child: Text(
                  AppLanguage.tr(context, 'Folders'),
                  style: TextStyle(
                    fontSize: 11,
                    color: XtColors.textDisabled(context),
                  ),
                ),
              )
            : ListView.builder(
                padding: const EdgeInsets.symmetric(vertical: 4),
                itemExtent: _treeExtent,
                itemCount: nodes.length,
                itemBuilder: (context, index) {
                  final node = nodes[index];
                  return _TreeRow(
                    key: ValueKey('sftp-tree-${node.path}'),
                    node: node,
                    selected:
                        currentPath != null &&
                        (node.path == currentPath ||
                            (currentPath == '.' && node.path == '/')),
                    onOpen: () => onOpen?.call(node.path),
                    onToggle: () => onToggle?.call(node.path),
                    onRefresh: onRefresh,
                  );
                },
              ),
      ),
    );
  }
}

class _TreeRow extends StatefulWidget {
  final SftpTreeNode node;
  final bool selected;
  final VoidCallback onOpen;
  final VoidCallback onToggle;
  final VoidCallback? onRefresh;

  const _TreeRow({
    super.key,
    required this.node,
    required this.selected,
    required this.onOpen,
    required this.onToggle,
    required this.onRefresh,
  });

  @override
  State<_TreeRow> createState() => _TreeRowState();
}

class _TreeRowState extends State<_TreeRow> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final node = widget.node;
    final background = widget.selected
        ? XtColors.selected(context)
        : _hover
        ? XtColors.hover(context)
        : Colors.transparent;
    return XtContextMenu(
      items: [
        XtMenuItem(
          label: 'Open',
          icon: LucideIcons.folderOpen,
          onSelected: widget.onOpen,
        ),
        const XtMenuSeparator(),
        XtMenuItem(
          label: 'Refresh',
          icon: LucideIcons.refreshCw,
          enabled: widget.onRefresh != null,
          onSelected: widget.onRefresh,
        ),
      ],
      child: MouseRegion(
        // Hover state is local to the row: the tree (and the page) never rebuilds
        // just because the pointer moved.
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onOpen,
          child: Container(
            color: background,
            padding: EdgeInsets.only(left: 6 + node.depth * 14),
            child: Row(
              children: [
                GestureDetector(
                  onTap: node.hasChildren ? widget.onToggle : null,
                  child: SizedBox(
                    width: 18,
                    height: 18,
                    child: node.hasChildren
                        ? Icon(
                            node.expanded
                                ? LucideIcons.chevronDown
                                : LucideIcons.chevronRight,
                            size: 13,
                            color: XtColors.textSecondary(context),
                          )
                        : null,
                  ),
                ),
                Icon(
                  LucideIcons.folder,
                  size: 14,
                  color: XtColors.textPrimary(context),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    node.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12.5,
                      color: XtColors.textPrimary(context),
                      fontWeight: widget.selected
                          ? FontWeight.w600
                          : FontWeight.w400,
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

/// Presentational browser, kept separate so widget tests can drive it with a
/// snapshot without loading the native bridge.
class SftpBrowser extends StatefulWidget {
  final SftpSnapshot snapshot;
  final ValueChanged<String>? onOpenDirectory;
  final VoidCallback? onRefresh;
  final ValueChanged<SftpEntry>? onDownload;
  final VoidCallback? onUpload;
  final ValueChanged<String>? onCreateFolder;
  final ValueChanged<SftpEntry>? onDelete;

  /// Whether the file area owns the keyboard, i.e. the workspace is visible and
  /// not covered by the narrow-screen folder drawer. Only then does the list
  /// take focus and react to shortcuts; when it turns false the list unfocuses
  /// and ignores Enter/Backspace, and focus returns when it turns true again.
  final bool active;

  /// Whether the folder tree/drawer is currently shown (toolbar toggle state).
  final bool treeOpen;

  /// Shows the folder-pane toggle when non-null.
  final VoidCallback? onToggleTree;

  /// Width of the whole workspace, used for the responsive column bands. Tests
  /// and standalone embeds can omit it; the browser then treats its own width
  /// as the window width.
  final double? windowWidth;

  const SftpBrowser({
    super.key,
    required this.snapshot,
    this.onOpenDirectory,
    this.onRefresh,
    this.onDownload,
    this.onUpload,
    this.onCreateFolder,
    this.onDelete,
    this.active = true,
    this.treeOpen = false,
    this.onToggleTree,
    this.windowWidth,
  });

  @override
  State<SftpBrowser> createState() => _SftpBrowserState();
}

class _SftpBrowserState extends State<SftpBrowser> {
  final TextEditingController _folderName = TextEditingController();
  final FocusNode _listFocus = FocusNode(debugLabel: 'sftp-file-list');

  /// Drives the file list directly so keyboard selection can keep the active
  /// row inside the viewport instead of walking off the visible range.
  final ScrollController _listScroll = ScrollController();

  /// Height of one file row in the current layout ([_entryExtent], or
  /// [_compactEntryExtent] below [XtBreakpoints.compact]). Tracked so the
  /// arrow-key scroll math matches what the list actually renders.
  double _rowExtent = _entryExtent;

  /// Selected path (not the entry object) so a poll that replaces the snapshot
  /// keeps the selection without touching the whole list.
  String? _selectedPath;
  SftpEntry? _selectedEntry;
  List<_EntryView> _views = const [];

  String _path = '.';
  String _pathLabel = '~';
  String _parentPath = '.';

  bool _creating = false;
  SftpEntry? _pendingDelete;

  @override
  void initState() {
    super.initState();
    _syncDerived(force: true);
    if (widget.active) _requestListFocus();
  }

  @override
  void didUpdateWidget(SftpBrowser oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.snapshot, widget.snapshot) ||
        oldWidget.snapshot.path != widget.snapshot.path) {
      _syncDerived();
    }
    if (oldWidget.active != widget.active) {
      if (widget.active) {
        _requestListFocus();
      } else {
        _listFocus.unfocus();
      }
    }
  }

  @override
  void dispose() {
    _folderName.dispose();
    _listFocus.dispose();
    _listScroll.dispose();
    super.dispose();
  }

  void _requestListFocus() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && widget.active && _listFocus.context != null) {
        _listFocus.requestFocus();
      }
    });
  }

  /// Takes the keyboard only while the browser actually owns it: an overlay
  /// folder drawer [widget.active] is false, so a click behind it must not
  /// steal focus back from the drawer.
  void _focusList() {
    if (widget.active) _listFocus.requestFocus();
  }

  /// Recomputes everything derived from the snapshot: path labels, formatted
  /// rows and the selection entry. Runs once per listing change, not per frame.
  void _syncDerived({bool force = false}) {
    final snapshot = widget.snapshot;
    final path = snapshot.path;
    final pathChanged = force || path != _path;
    if (pathChanged) {
      _path = path;
      _selectedPath = null;
      _selectedEntry = null;
      _pendingDelete = null;
      if (!force) _creating = false;
    }
    _pathLabel = path.isEmpty || path == '.' ? '~' : path;
    _parentPath = _parentOf(path);

    SftpEntry? selected;
    final selectedPath = _selectedPath;
    SftpEntry? pending;
    final pendingPath = _pendingDelete?.path;
    for (final entry in snapshot.entries) {
      if (selectedPath != null && entry.path == selectedPath) selected = entry;
      if (pendingPath != null && entry.path == pendingPath) pending = entry;
    }
    _selectedEntry = selected;
    if (selected == null) _selectedPath = null;
    _pendingDelete = pending;

    _views = [
      for (final entry in snapshot.entries)
        _EntryView(
          entry: entry,
          size: entry.isDir ? '—' : _formatSize(entry.size),
          modified: _formatDate(entry.modified),
        ),
    ];
  }

  /// Parent of a remote path. The filesystem root stays at `/`; the core's
  /// login-directory alias (`.`, also used for an empty path) stays `.`.
  /// Returning `.` for `/` would navigate back into the login directory.
  static String _parentOf(String path) {
    if (path == '/') return '/';
    if (path.isEmpty || path == '.') return '.';
    final trimmed = path.endsWith('/')
        ? path.substring(0, path.length - 1)
        : path;
    final cut = trimmed.lastIndexOf('/');
    return cut <= 0 ? '/' : trimmed.substring(0, cut);
  }

  void _select(SftpEntry? entry) {
    final path = entry?.path;
    if (path != _selectedPath) {
      setState(() {
        _selectedPath = path;
        _selectedEntry = entry;
      });
    }
    _focusList();
  }

  /// Double click / Enter: folders navigate, files download (existing callback).
  void _open(SftpEntry entry) {
    if (entry.isDir) {
      widget.onOpenDirectory?.call(entry.path);
    } else {
      widget.onDownload?.call(entry);
    }
  }

  void _requestDelete([SftpEntry? entry]) {
    final target = entry ?? _selectedEntry;
    if (target == null || widget.onDelete == null) return;
    setState(() {
      _selectedPath = target.path;
      _selectedEntry = target;
      _pendingDelete = target;
    });
  }

  void _cancelDelete() {
    setState(() => _pendingDelete = null);
  }

  void _confirmDelete() {
    final target = _pendingDelete;
    if (target == null) return;
    widget.onDelete?.call(target);
    setState(() {
      _pendingDelete = null;
      if (_selectedPath == target.path) {
        _selectedPath = null;
        _selectedEntry = null;
      }
    });
  }

  void _startCreate() {
    setState(() {
      _creating = true;
      _folderName.clear();
    });
  }

  void _cancelCreate() {
    setState(() => _creating = false);
    _focusList();
  }

  void _submitCreate() {
    final name = _folderName.text.trim();
    if (name.isEmpty) return;
    widget.onCreateFolder?.call(name);
    setState(() => _creating = false);
    _focusList();
  }

  Future<void> _copyPath(String path) async {
    try {
      await Clipboard.setData(ClipboardData(text: path));
    } catch (_) {
      // Clipboard access can be unavailable in a headless test/host; copying
      // is a convenience, never a reason to break the view.
    }
  }

  void _moveSelection(int delta) {
    final entries = widget.snapshot.entries;
    if (entries.isEmpty) return;
    final index = _selectedEntry == null
        ? -1
        : entries.indexWhere((entry) => entry.path == _selectedEntry!.path);
    // First/last stay clamped; the list scroll follows the resulting index.
    final next = index < 0
        ? (delta > 0 ? 0 : entries.length - 1)
        : (index + delta).clamp(0, entries.length - 1);
    _select(entries[next]);
    _revealIndex(next);
  }

  /// Scrolls the file list just enough to show row [index]. Uses the row extent
  /// tracked from the current layout and stays inside the scrollable range, so
  /// a selection at either end can never overscroll the list.
  void _revealIndex(int index) {
    if (!_listScroll.hasClients) return;
    final position = _listScroll.position;
    final top = index * _rowExtent;
    final bottom = top + _rowExtent;
    final offset = position.pixels;
    final viewport = position.viewportDimension;
    if (top < offset) {
      _listScroll.jumpTo(math.max(0.0, top));
    } else if (bottom > offset + viewport) {
      _listScroll.jumpTo(
        math.min(position.maxScrollExtent, bottom - viewport),
      );
    }
  }

  /// Escape while the inline new-folder field owns the keyboard. The field sits
  /// in a sibling subtree of the list's [Focus], so the list's own Escape
  /// handling never sees the event; the field cancels the bar itself. Only
  /// Escape is intercepted, so text editing keys and list shortcuts are intact.
  KeyEventResult _onNewFolderKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent ||
        event.logicalKey != LogicalKeyboardKey.escape) {
      return KeyEventResult.ignored;
    }
    _cancelCreate();
    return KeyEventResult.handled;
  }

  /// Desktop shortcuts on the focused file area. Modifier chords are ignored so
  /// nothing shadows text editing (the new-folder field lives outside this
  /// focus subtree and handles its own Escape). When [SftpBrowser.active] is
  /// false the overlay drawer owns the keyboard, so the list stays inert.
  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (!widget.active) return KeyEventResult.ignored;
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final keyboard = HardwareKeyboard.instance;
    if (keyboard.isControlPressed ||
        keyboard.isAltPressed ||
        keyboard.isMetaPressed) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter) {
      final entry = _selectedEntry;
      if (entry == null) return KeyEventResult.ignored;
      _open(entry);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.backspace) {
      final open = widget.onOpenDirectory;
      if (open == null) return KeyEventResult.ignored;
      open(_parentPath);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.f5) {
      final refresh = widget.onRefresh;
      if (refresh == null) return KeyEventResult.ignored;
      refresh();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.delete) {
      if (_selectedEntry == null) return KeyEventResult.ignored;
      _requestDelete();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.escape) {
      if (_pendingDelete != null || _creating) {
        setState(() {
          _pendingDelete = null;
          _creating = false;
        });
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    if (key == LogicalKeyboardKey.arrowDown) {
      _moveSelection(1);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp) {
      _moveSelection(-1);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final compact = width < XtBreakpoints.compact;
        final columns = _FileColumns.forLayout(
          windowWidth: widget.windowWidth ?? width,
          paneWidth: width,
          compact: compact,
        );
        return ColoredBox(
          color: XtColors.surface(context),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              compact ? _buildCompactToolbar(context) : _buildToolbar(context),
              if (_creating) _buildNewFolderBar(context),
              if (_pendingDelete != null) _buildDeleteBar(context),
              if (widget.snapshot.error != null)
                _buildErrorBar(context, widget.snapshot.error!),
              if (!compact) _buildHeaderRow(context, columns),
              Expanded(
                child: Focus(
                  focusNode: _listFocus,
                  onKeyEvent: _onKey,
                  child: _buildList(context, compact, columns),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _treeToggle(BuildContext context, double size) => XtIconButton(
    key: const ValueKey('sftp-tree-toggle'),
    icon: LucideIcons.panelLeft,
    tooltip: AppLanguage.tr(context, 'Folders'),
    size: size,
    iconSize: 15,
    selected: widget.treeOpen,
    onPressed: widget.onToggleTree,
  );

  Widget _toolbarIcon(
    BuildContext context, {
    required String name,
    required IconData icon,
    required String tooltip,
    VoidCallback? onPressed,
  }) => XtIconButton(
    key: ValueKey(name),
    icon: icon,
    tooltip: tooltip,
    size: 30,
    iconSize: 15,
    onPressed: onPressed,
  );

  Widget _buildToolbar(BuildContext context) {
    final selected = _selectedEntry;
    final canDownload =
        selected != null && !selected.isDir && widget.onDownload != null;
    final canDelete = selected != null && widget.onDelete != null;
    return Container(
      height: 44,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: XtColors.hairline(context))),
      ),
      child: Row(
        children: [
          if (widget.onToggleTree != null) _treeToggle(context, 30),
          _toolbarIcon(
            context,
            name: 'sftp-parent',
            icon: LucideIcons.arrowUp,
            tooltip: AppLanguage.tr(context, 'Parent folder'),
            onPressed: widget.onOpenDirectory == null
                ? null
                : () => widget.onOpenDirectory!(_parentPath),
          ),
          _toolbarIcon(
            context,
            name: 'sftp-refresh',
            icon: LucideIcons.refreshCw,
            tooltip: AppLanguage.tr(context, 'Refresh'),
            onPressed: widget.onRefresh,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              _pathLabel,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: _monoStyle(context),
            ),
          ),
          // The action slots are always present (disabled when unavailable), so
          // hovering/selecting never reflows the toolbar.
          _toolbarIcon(
            context,
            name: 'sftp-download',
            icon: LucideIcons.download,
            tooltip: selected != null && !selected.isDir
                ? AppLanguage.tr(context, 'Download {name}', {
                    'name': selected.name,
                  })
                : AppLanguage.tr(context, 'Download'),
            onPressed: canDownload ? () => widget.onDownload!(selected) : null,
          ),
          _toolbarIcon(
            context,
            name: 'sftp-delete',
            icon: LucideIcons.trash2,
            tooltip: selected != null
                ? AppLanguage.tr(context, 'Delete {name}', {
                    'name': selected.name,
                  })
                : AppLanguage.tr(context, 'Delete'),
            onPressed: canDelete ? () => _requestDelete() : null,
          ),
          _toolbarIcon(
            context,
            name: 'sftp-upload',
            icon: LucideIcons.upload,
            tooltip: AppLanguage.tr(context, 'Upload a file here'),
            onPressed: widget.onUpload,
          ),
          _toolbarIcon(
            context,
            name: 'sftp-new-folder',
            icon: LucideIcons.folderPlus,
            tooltip: AppLanguage.tr(context, 'New folder'),
            onPressed: widget.onCreateFolder == null ? null : _startCreate,
          ),
        ],
      ),
    );
  }

  /// Below [XtBreakpoints.compact]: a path bar on top and iconified actions
  /// underneath; the action row scrolls instead of overflowing on tiny widths.
  Widget _buildCompactToolbar(BuildContext context) {
    final selected = _selectedEntry;
    final canDownload =
        selected != null && !selected.isDir && widget.onDownload != null;
    final canDelete = selected != null && widget.onDelete != null;
    return Container(
      padding: const EdgeInsets.fromLTRB(8, 4, 8, 4),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: XtColors.hairline(context))),
      ),
      child: Column(
        children: [
          Row(
            children: [
              if (widget.onToggleTree != null) _treeToggle(context, 30),
              _toolbarIcon(
                context,
                name: 'sftp-parent',
                icon: LucideIcons.arrowUp,
                tooltip: AppLanguage.tr(context, 'Parent folder'),
                onPressed: widget.onOpenDirectory == null
                    ? null
                    : () => widget.onOpenDirectory!(_parentPath),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Container(
                  height: 30,
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  alignment: Alignment.centerLeft,
                  decoration: BoxDecoration(
                    color: XtColors.sunken(context),
                    borderRadius: BorderRadius.circular(XtRadius.menu),
                  ),
                  child: Text(
                    _pathLabel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: _monoStyle(context),
                  ),
                ),
              ),
              const SizedBox(width: 6),
              _toolbarIcon(
                context,
                name: 'sftp-refresh',
                icon: LucideIcons.refreshCw,
                tooltip: AppLanguage.tr(context, 'Refresh'),
                onPressed: widget.onRefresh,
              ),
            ],
          ),
          SizedBox(
            height: 32,
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  _toolbarIcon(
                    context,
                    name: 'sftp-download',
                    icon: LucideIcons.download,
                    tooltip: AppLanguage.tr(context, 'Download'),
                    onPressed: canDownload
                        ? () => widget.onDownload!(selected)
                        : null,
                  ),
                  _toolbarIcon(
                    context,
                    name: 'sftp-delete',
                    icon: LucideIcons.trash2,
                    tooltip: AppLanguage.tr(context, 'Delete'),
                    onPressed: canDelete ? () => _requestDelete() : null,
                  ),
                  const SizedBox(width: 4),
                  _toolbarIcon(
                    context,
                    name: 'sftp-upload',
                    icon: LucideIcons.upload,
                    tooltip: AppLanguage.tr(context, 'Upload a file here'),
                    onPressed: widget.onUpload,
                  ),
                  _toolbarIcon(
                    context,
                    name: 'sftp-new-folder',
                    icon: LucideIcons.folderPlus,
                    tooltip: AppLanguage.tr(context, 'New folder'),
                    onPressed: widget.onCreateFolder == null
                        ? null
                        : _startCreate,
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildNewFolderBar(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final field = Focus(
          // Never focusable itself; it exists purely to catch Escape bubbling
          // up from the text field before it reaches the workspace.
          canRequestFocus: false,
          skipTraversal: true,
          onKeyEvent: _onNewFolderKey,
          child: XtField(
            key: const ValueKey('sftp-new-folder-name'),
            controller: _folderName,
            autofocus: true,
            height: 32,
            fontSize: 13,
            placeholder: AppLanguage.tr(context, 'Folder name'),
            onSubmitted: (_) => _submitCreate(),
          ),
        );
        final buttons = Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            XtActionButton(
              label: AppLanguage.tr(context, 'Create'),
              variant: XtActionVariant.primary,
              height: 30,
              onPressed: _submitCreate,
            ),
            const SizedBox(width: 6),
            XtActionButton(
              label: AppLanguage.tr(context, 'Cancel'),
              variant: XtActionVariant.secondary,
              height: 30,
              onPressed: _cancelCreate,
            ),
          ],
        );
        return Padding(
          padding: const EdgeInsets.fromLTRB(10, 0, 10, 8),
          child: constraints.maxWidth < 380
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    field,
                    const SizedBox(height: 6),
                    Align(alignment: Alignment.centerRight, child: buttons),
                  ],
                )
              : Row(
                  children: [
                    Expanded(child: field),
                    const SizedBox(width: 8),
                    buttons,
                  ],
                ),
        );
      },
    );
  }

  Widget _buildDeleteBar(BuildContext context) {
    final target = _pendingDelete!;
    return Container(
      key: const ValueKey('sftp-delete-confirm'),
      margin: const EdgeInsets.fromLTRB(10, 0, 10, 8),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
      decoration: BoxDecoration(
        color: XtColors.dangerTint(context),
        borderRadius: BorderRadius.circular(XtRadius.field),
      ),
      child: Row(
        children: [
          Icon(
            LucideIcons.triangleAlert,
            size: 14,
            color: XtColors.dangerText(context),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              AppLanguage.tr(
                context,
                'Delete “{name}”? This cannot be undone.',
                {'name': target.name},
              ),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12.5,
                color: XtColors.dangerText(context),
              ),
            ),
          ),
          const SizedBox(width: 8),
          XtActionButton(
            label: AppLanguage.tr(context, 'Cancel'),
            variant: XtActionVariant.secondary,
            height: 28,
            onPressed: _cancelDelete,
          ),
          const SizedBox(width: 6),
          XtActionButton(
            label: AppLanguage.tr(context, 'Delete'),
            variant: XtActionVariant.danger,
            height: 28,
            onPressed: _confirmDelete,
          ),
        ],
      ),
    );
  }

  Widget _buildErrorBar(BuildContext context, String error) {
    return Container(
      margin: const EdgeInsets.fromLTRB(10, 0, 10, 8),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: XtColors.dangerTint(context),
        borderRadius: BorderRadius.circular(XtRadius.field),
      ),
      child: Text(
        error,
        maxLines: 3,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(fontSize: 12.5, color: XtColors.dangerText(context)),
      ),
    );
  }

  Widget _buildHeaderRow(BuildContext context, _FileColumns columns) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 6, 12, 4),
      child: Row(
        children: [
          // Matches the icon + gap slot in every data row.
          const SizedBox(width: 23),
          Expanded(child: _Header(AppLanguage.tr(context, 'Name'))),
          if (columns.size)
            SizedBox(
              width: _sizeColumnWidth,
              child: _Header(AppLanguage.tr(context, 'Size')),
            ),
          if (columns.modified)
            SizedBox(
              width: _modifiedColumnWidth,
              child: _Header(AppLanguage.tr(context, 'Modified')),
            ),
          if (columns.mode)
            SizedBox(
              width: _modeColumnWidth,
              child: _Header(AppLanguage.tr(context, 'Mode')),
            ),
        ],
      ),
    );
  }

  Widget _buildList(BuildContext context, bool compact, _FileColumns columns) {
    final snapshot = widget.snapshot;
    // Cached for [_revealIndex]: the arrow-key scroll math follows the row
    // height this build actually renders.
    _rowExtent = compact ? _compactEntryExtent : _entryExtent;
    // Right-clicking the empty background (or any non-row pixel) offers the
    // folder-level actions; rows install their own menu on top.
    final backgroundMenu = <XtMenuItem>[
      XtMenuItem(
        label: 'New folder',
        icon: LucideIcons.folderPlus,
        enabled: widget.onCreateFolder != null,
        onSelected: widget.onCreateFolder == null ? null : _startCreate,
      ),
      XtMenuItem(
        label: 'Upload',
        icon: LucideIcons.upload,
        enabled: widget.onUpload != null,
        onSelected: widget.onUpload,
      ),
      const XtMenuSeparator(),
      XtMenuItem(
        label: 'Refresh',
        icon: LucideIcons.refreshCw,
        enabled: widget.onRefresh != null,
        onSelected: widget.onRefresh,
      ),
    ];

    Widget body;
    if (snapshot.loading && snapshot.entries.isEmpty) {
      body = Center(
        child: Text(
          AppLanguage.tr(context, 'Loading folder…'),
          style: TextStyle(color: XtColors.textTertiary(context)),
        ),
      );
    } else if (snapshot.entries.isEmpty && snapshot.error != null) {
      body = const SizedBox.expand();
    } else if (snapshot.entries.isEmpty) {
      body = Center(
        child: Text(
          AppLanguage.tr(context, 'This folder is empty'),
          style: TextStyle(color: XtColors.textTertiary(context)),
        ),
      );
    } else {
      final views = _views;
      body = ListView.builder(
        key: const ValueKey('sftp-file-list'),
        controller: _listScroll,
        padding: const EdgeInsets.only(bottom: 8),
        itemExtent: compact ? _compactEntryExtent : _entryExtent,
        itemCount: views.length,
        itemBuilder: (context, index) {
          final view = views[index];
          final entry = view.entry;
          return _EntryRow(
            key: ValueKey('sftp-${entry.path}'),
            view: view,
            compact: compact,
            columns: columns,
            selected: entry.path == _selectedPath,
            onSelect: () => _select(entry),
            onOpen: () => _open(entry),
            onDownload: entry.isDir
                ? null
                : () => widget.onDownload?.call(entry),
            onDelete: entry.isDir ? null : () => _requestDelete(entry),
            onCopyPath: () => _copyPath(entry.path),
            onRefresh: widget.onRefresh,
          );
        },
      );
    }

    return XtContextMenu(
      items: backgroundMenu,
      child: RepaintBoundary(
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          // A click on the empty area clears the selection; rows win the arena
          // for clicks on themselves.
          onTap: () => _select(null),
          child: body,
        ),
      ),
    );
  }
}

/// A column caption in the file table.
class _Header extends StatelessWidget {
  final String text;
  const _Header(this.text);

  @override
  Widget build(BuildContext context) {
    return Text(
      text,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(fontSize: 11, color: XtColors.textTertiary(context)),
    );
  }
}

/// One file/folder row. Hover state is local to this widget so pointer movement
/// only rebuilds the row under the cursor.
class _EntryRow extends StatefulWidget {
  final _EntryView view;
  final bool compact;
  final _FileColumns columns;
  final bool selected;
  final VoidCallback onSelect;
  final VoidCallback onOpen;
  final VoidCallback? onDownload;
  final VoidCallback? onDelete;
  final VoidCallback onCopyPath;
  final VoidCallback? onRefresh;

  const _EntryRow({
    super.key,
    required this.view,
    required this.compact,
    required this.columns,
    required this.selected,
    required this.onSelect,
    required this.onOpen,
    required this.onDownload,
    required this.onDelete,
    required this.onCopyPath,
    required this.onRefresh,
  });

  @override
  State<_EntryRow> createState() => _EntryRowState();
}

class _EntryRowState extends State<_EntryRow> {
  bool _hover = false;

  List<XtMenuItem> _menu() {
    final entry = widget.view.entry;
    return [
      XtMenuItem(
        label: 'Open',
        icon: entry.isDir ? LucideIcons.folderOpen : LucideIcons.file,
        onSelected: widget.onOpen,
      ),
      if (!entry.isDir)
        XtMenuItem(
          label: 'Download',
          icon: LucideIcons.download,
          enabled: widget.onDownload != null,
          onSelected: widget.onDownload,
        ),
      const XtMenuSeparator(),
      XtMenuItem(
        label: 'Copy path',
        icon: LucideIcons.copy,
        onSelected: widget.onCopyPath,
      ),
      XtMenuItem(
        label: 'Refresh',
        icon: LucideIcons.refreshCw,
        enabled: widget.onRefresh != null,
        onSelected: widget.onRefresh,
      ),
      // Directory rows keep Delete out of the menu; the toolbar/Delete key
      // still covers folders (the brief keeps the folder menu navigation-only).
      if (!entry.isDir) ...[
        const XtMenuSeparator(),
        XtMenuItem(
          label: 'Delete',
          icon: LucideIcons.trash2,
          destructive: true,
          enabled: widget.onDelete != null,
          onSelected: widget.onDelete,
        ),
      ],
    ];
  }

  @override
  Widget build(BuildContext context) {
    final entry = widget.view.entry;
    final background = widget.selected
        ? XtColors.selected(context)
        : _hover
        ? XtColors.hover(context)
        : Colors.transparent;
    return XtContextMenu(
      items: _menu(),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          // Single click selects immediately (tap-down, no double-click delay);
          // double click opens/downloads, matching desktop file managers.
          onTapDown: (_) => widget.onSelect(),
          onDoubleTap: widget.onOpen,
          child: Container(
            color: background,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Row(
              children: [
                Icon(
                  entry.isDir ? LucideIcons.folder : LucideIcons.file,
                  size: 15,
                  color: entry.isDir
                      ? XtColors.textSecondary(context)
                      : XtColors.textTertiary(context),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: widget.compact
                      ? Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              entry.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12.5,
                                color: XtColors.textPrimary(context),
                                fontWeight: widget.selected
                                    ? FontWeight.w600
                                    : FontWeight.w400,
                              ),
                            ),
                            Text(
                              widget.view.size,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 11,
                                color: XtColors.textTertiary(context),
                              ),
                            ),
                          ],
                        )
                      : Text(
                          entry.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12.5,
                            color: XtColors.textPrimary(context),
                            fontWeight: widget.selected
                                ? FontWeight.w600
                                : FontWeight.w400,
                          ),
                        ),
                ),
                if (!widget.compact) ...[
                  if (widget.columns.size)
                    SizedBox(
                      width: _sizeColumnWidth,
                      child: _cell(context, widget.view.size),
                    ),
                  if (widget.columns.modified)
                    SizedBox(
                      width: _modifiedColumnWidth,
                      child: _cell(context, widget.view.modified),
                    ),
                  if (widget.columns.mode)
                    SizedBox(
                      width: _modeColumnWidth,
                      child: Text(
                        entry.permissions,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: _monoStyle(
                          context,
                          size: 11.5,
                          color: XtColors.textSecondary(context),
                        ),
                      ),
                    ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _cell(BuildContext context, String text) => Text(
    text,
    maxLines: 1,
    overflow: TextOverflow.ellipsis,
    style: TextStyle(fontSize: 12, color: XtColors.textSecondary(context)),
  );
}

/// Coalesced transfer progress. Collapsible on narrow windows, and wrapped in a
/// repaint boundary so a 10 Hz progress update never dirties the file list.
class _TransferStrip extends StatefulWidget {
  final List<SftpTransfer> transfers;
  final bool compact;

  const _TransferStrip({required this.transfers, this.compact = false});

  @override
  State<_TransferStrip> createState() => _TransferStripState();
}

class _TransferStripState extends State<_TransferStrip> {
  late bool _collapsed = widget.compact;

  @override
  Widget build(BuildContext context) {
    final transfers = widget.transfers;
    if (transfers.isEmpty) return const SizedBox.shrink();
    final latest = transfers.last;
    var active = 0;
    var failed = 0;
    for (final transfer in transfers) {
      if (transfer.state == 0) active++;
      if (transfer.state == 2) failed++;
    }
    final fraction = latest.total == 0
        ? 0.0
        : (latest.transferred / latest.total).clamp(0.0, 1.0);
    final failedColor = XtColors.danger(context);
    final activeColor = XtColors.accent(context);
    final summary = <String>[
      if (latest.state == 2)
        AppLanguage.tr(context, '{name}: {message}', {
          'name': latest.name,
          'message': latest.message,
        })
      else if (latest.state == 1)
        AppLanguage.tr(
          context,
          latest.upload ? '{name} uploaded' : '{name} downloaded',
          {'name': latest.name},
        )
      else
        AppLanguage.tr(context, '{name} · {percent}%', {
          'name': latest.name,
          'percent': (fraction * 100).round(),
        }),
      if (active > 0)
        AppLanguage.tr(context, '{count} active', {'count': active}),
      if (failed > 0)
        AppLanguage.tr(context, '{count} failed', {'count': failed}),
    ].join(' · ');

    return RepaintBoundary(
      child: Container(
        key: const ValueKey('sftp-transfer-strip'),
        padding: EdgeInsets.fromLTRB(
          12,
          _collapsed ? 3 : 8,
          12,
          _collapsed ? 3 : 10,
        ),
        decoration: BoxDecoration(
          border: Border(top: BorderSide(color: XtColors.hairline(context))),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(
                  latest.upload ? LucideIcons.upload : LucideIcons.download,
                  size: 14,
                  color: latest.state == 2 ? failedColor : activeColor,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    summary,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      color: latest.state == 2
                          ? failedColor
                          : XtColors.textPrimary(context),
                    ),
                  ),
                ),
                XtIconButton(
                  key: const ValueKey('sftp-transfer-toggle'),
                  icon: _collapsed
                      ? LucideIcons.chevronUp
                      : LucideIcons.chevronDown,
                  tooltip: AppLanguage.tr(
                    context,
                    _collapsed ? 'Show transfers' : 'Hide transfers',
                  ),
                  size: 24,
                  iconSize: 13,
                  onPressed: () => setState(() => _collapsed = !_collapsed),
                ),
              ],
            ),
            if (!_collapsed) ...[
              const SizedBox(height: 6),
              ClipRRect(
                borderRadius: BorderRadius.circular(2),
                child: LinearProgressIndicator(
                  value: latest.state == 0 ? fraction : 1,
                  minHeight: 3,
                  color: latest.state == 2 ? failedColor : activeColor,
                  backgroundColor: XtColors.sunken(context),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
