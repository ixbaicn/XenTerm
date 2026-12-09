/// Logs — real session transcripts recorded by the core when "Save session
/// logs" is enabled in Settings. Rows open a read-only viewer; deletion removes
/// the JSONL file. No plan/account content exists in this product.
library;

import 'package:flutter/services.dart';
import 'package:shadcn_flutter/shadcn_flutter.dart';

import '../../bridge/native_bridge.dart';
import '../../l10n/app_language.dart';
import '../../theme/app_theme.dart';
import '../../widgets/primitives.dart';
import '../../widgets/toolbar.dart';

typedef LogLoader = Future<List<SessionLogEntry>> Function();
typedef LogReader = Future<SessionLogContent> Function(String file);
typedef LogDeleter = Future<CoreWriteResult> Function(String file);

class LogsScreen extends StatefulWidget {
  final LogLoader? loadLogs;
  final LogReader? readLog;
  final LogDeleter? deleteLog;

  const LogsScreen({super.key, this.loadLogs, this.readLog, this.deleteLog});

  @override
  State<LogsScreen> createState() => _LogsScreenState();
}

class _LogsScreenState extends State<LogsScreen> {
  List<SessionLogEntry> _logs = const [];
  bool _loading = true;
  String? _error;
  SessionLogEntry? _open;
  SessionLogContent? _content;
  bool _reading = false;
  bool _confirmClear = false;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  Future<void> _reload({bool silent = false}) async {
    if (!silent) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final logs = await (widget.loadLogs ?? loadSessionLogsFromCore)();
      if (!mounted) return;
      setState(() {
        _logs = logs;
        _loading = false;
        _error = null;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = error is NativeBridgeError ? error.message : '$error';
      });
    }
  }

  Future<void> _openLog(SessionLogEntry entry) async {
    setState(() {
      _open = entry;
      _content = null;
      _reading = true;
      _error = null;
    });
    try {
      final content = await (widget.readLog ?? readSessionLogFromCore)(
        entry.file,
      );
      if (!mounted || _open?.file != entry.file) return;
      setState(() {
        _content = content;
        _reading = false;
        _error = null;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _reading = false;
        _error = error is NativeBridgeError ? error.message : '$error';
      });
    }
  }

  Future<void> _delete(SessionLogEntry entry) async {
    try {
      final result = await (widget.deleteLog ?? deleteSessionLogFromCore)(
        entry.file,
      );
      if (!result.ok) {
        if (!mounted) return;
        setState(() => _error = result.error ?? 'Could not delete the log');
        return;
      }
      if (_open?.file == entry.file) {
        setState(() {
          _open = null;
          _content = null;
        });
      }
      await _reload(silent: true);
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = '$error');
    }
  }

  Future<void> _deleteAll() async {
    final entries = [..._logs];
    for (final entry in entries) {
      try {
        await (widget.deleteLog ?? deleteSessionLogFromCore)(entry.file);
      } catch (_) {
        // Keep deleting the rest; the reload below surfaces what is left.
      }
    }
    if (!mounted) return;
    setState(() {
      _confirmClear = false;
      _open = null;
      _content = null;
    });
    await _reload(silent: true);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final narrow = constraints.maxWidth < XtBreakpoints.compact;
        void closeViewer() => setState(() {
          _open = null;
          _content = null;
        });
        // Below the compact breakpoint the two panes stop sharing the window:
        // the viewer takes over the whole page (with a back button) instead of
        // squeezing a ~200px list beside it.
        if (narrow && _open != null) {
          return _LogViewer(
            entry: _open!,
            content: _content,
            reading: _reading,
            // The full-page viewer replaces the list, so failures (bad read,
            // failed delete) must be surfaced here or they would be invisible.
            error: _error,
            onRetry: _error == null ? null : () => _openLog(_open!),
            narrow: true,
            onDelete: () => _delete(_open!),
            onClose: closeViewer,
          );
        }
        // The viewer takes at most 560px and always leaves the list room to
        // breathe, so a 940px-wide window keeps both panes usable.
        final viewerWidth = (constraints.maxWidth - 420).clamp(320.0, 560.0);
        return Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(34, 18, 34, 0),
                    child: Row(
                      children: [
                        Expanded(
                          child: Row(
                            children: [
                              Flexible(
                                child: Text(
                                  AppLanguage.tr(context, 'Session logs'),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.typography.semiBold.copyWith(
                                    fontSize: 16,
                                    color: XtColors.textPrimary(context),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Text(
                                '${_logs.length}',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: XtColors.textTertiary(context),
                                ),
                              ),
                            ],
                          ),
                        ),
                        if (narrow)
                          _LogsOverflowMenu(
                            hasLogs: _logs.isNotEmpty,
                            onRefresh: () => _reload(),
                            onClear: () => setState(() => _confirmClear = true),
                          )
                        else ...[
                          IconToggleButton(
                            key: const ValueKey('logs-refresh'),
                            icon: LucideIcons.refreshCw,
                            onPressed: () => _reload(),
                          ),
                          if (_logs.isNotEmpty) ...[
                            const SizedBox(width: 6),
                            IconToggleButton(
                              key: const ValueKey('logs-clear'),
                              icon: LucideIcons.trash2,
                              onPressed: () => setState(
                                () => _confirmClear = !_confirmClear,
                              ),
                            ),
                          ],
                        ],
                      ],
                    ),
                  ),
                  if (_confirmClear)
                    Container(
                      margin: const EdgeInsets.fromLTRB(34, 10, 34, 0),
                      padding: const EdgeInsets.fromLTRB(14, 10, 10, 10),
                      decoration: BoxDecoration(
                        color: XtColors.dangerTint(context),
                        borderRadius: BorderRadius.circular(XtRadius.field),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            LucideIcons.triangleAlert,
                            size: 16,
                            color: XtColors.dangerText(context),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              _logs.length == 1
                                  ? AppLanguage.tr(
                                      context,
                                      'Delete the only session log? This cannot be undone.',
                                    )
                                  : AppLanguage.tr(
                                      context,
                                      'Delete all {count} session logs? This cannot be undone.',
                                      {'count': _logs.length},
                                    ),
                              style: TextStyle(
                                fontSize: 13,
                                color: XtColors.textPrimary(context),
                              ),
                            ),
                          ),
                          XtActionButton(
                            key: const ValueKey('logs-clear-confirm'),
                            label: AppLanguage.tr(context, 'Delete all'),
                            variant: XtActionVariant.danger,
                            onPressed: _deleteAll,
                          ),
                          const SizedBox(width: 6),
                          XtActionButton(
                            label: AppLanguage.tr(context, 'Cancel'),
                            onPressed: () =>
                                setState(() => _confirmClear = false),
                          ),
                        ],
                      ),
                    ),
                  const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 34),
                    child: XtDivider(),
                  ),
                  Expanded(
                    // Right-clicking the empty part of the list refreshes it;
                    // a row's own menu wins when the click lands on a row.
                    child: XtContextMenu(
                      items: [
                        XtMenuItem(
                          label: 'Refresh',
                          icon: LucideIcons.refreshCw,
                          onSelected: () => _reload(),
                        ),
                      ],
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        child: _body(theme, narrow: narrow),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            if (_open != null)
              SizedBox(
                width: viewerWidth,
                child: _LogViewer(
                  entry: _open!,
                  content: _content,
                  reading: _reading,
                  error: _error,
                  onRetry: _error == null ? null : () => _openLog(_open!),
                  onDelete: () => _delete(_open!),
                  onClose: closeViewer,
                ),
              ),
          ],
        );
      },
    );
  }

  Widget _body(ThemeData theme, {bool narrow = false}) {
    if (_loading) {
      return Center(
        child: Text(
          AppLanguage.tr(context, 'Loading session logs…'),
          style: TextStyle(color: XtColors.textTertiary(context)),
        ),
      );
    }
    if (_error != null) {
      return Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          children: [
            Text(
              AppLanguage.tr(context, _error!),
              textAlign: TextAlign.center,
              style: TextStyle(color: XtColors.danger(context)),
            ),
            const SizedBox(height: 12),
            XtActionButton(
              label: AppLanguage.tr(context, 'Retry'),
              variant: XtActionVariant.secondary,
              onPressed: () => _reload(),
            ),
          ],
        ),
      );
    }
    if (_logs.isEmpty) {
      return XtEmptyState(
        icon: LucideIcons.clipboardList,
        title: AppLanguage.tr(context, 'No session logs yet'),
        message: AppLanguage.tr(
          context,
          'Enable “Save session logs” in Settings → Logs to record new sessions.',
        ),
      );
    }
    // Lazily built: the list used to instantiate every transcript row on the
    // first frame, however many sessions had been recorded.
    return ListView.builder(
      padding: const EdgeInsets.symmetric(horizontal: 34, vertical: 4),
      itemCount: _logs.length,
      itemBuilder: (context, index) {
        final entry = _logs[index];
        // Each row repaints on its own hover; keep that out of the list's
        // layer so mousing over one row never repaints the whole transcript
        // list.
        return RepaintBoundary(
          child: _LogRow(
            key: ValueKey('log-${entry.file}'),
            entry: entry,
            selected: _open?.file == entry.file,
            onTap: () => _openLog(entry),
            onDelete: () => _delete(entry),
            onRefresh: () => _reload(silent: true),
            compact: narrow,
          ),
        );
      },
    );
  }
}

/// The compact toolbar's overflow menu: refresh and "delete all" live here once
/// the header is too narrow to show both icon buttons next to the title.
///
/// Right-aligned triggers used to need a local right-anchored follower so the
/// popup did not leave the window. [XtPopupAnchor] now clamps every popup to
/// the window, so this is just the shared anchor with `alignEnd`.
class _LogsOverflowMenu extends StatelessWidget {
  final bool hasLogs;
  final VoidCallback onRefresh;
  final VoidCallback onClear;

  const _LogsOverflowMenu({
    required this.hasLogs,
    required this.onRefresh,
    required this.onClear,
  });

  @override
  Widget build(BuildContext context) {
    return XtPopupAnchor(
      alignEnd: true,
      gap: 8,
      maxWidth: 200,
      builder: (context, open, toggle) => XtIconButton(
        key: const ValueKey('logs-overflow'),
        icon: LucideIcons.ellipsis,
        tooltip: AppLanguage.tr(context, 'More actions'),
        selected: open,
        onPressed: toggle,
      ),
      overlayBuilder: (context, close) => XtMenuPopup(
        width: 200,
        children: [
          XtMenuEntry(
            key: const ValueKey('logs-overflow-refresh'),
            icon: LucideIcons.refreshCw,
            label: AppLanguage.tr(context, 'Refresh'),
            onTap: () {
              close();
              onRefresh();
            },
          ),
          if (hasLogs)
            XtMenuEntry(
              key: const ValueKey('logs-overflow-clear'),
              icon: LucideIcons.trash2,
              label: AppLanguage.tr(context, 'Delete all'),
              danger: true,
              onTap: () {
                close();
                onClear();
              },
            ),
        ],
      ),
    );
  }
}

class _LogRow extends StatefulWidget {
  final SessionLogEntry entry;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback onDelete;
  final VoidCallback onRefresh;
  final bool compact;

  const _LogRow({
    super.key,
    required this.entry,
    required this.selected,
    required this.onTap,
    required this.onDelete,
    required this.onRefresh,
    this.compact = false,
  });

  @override
  State<_LogRow> createState() => _LogRowState();
}

class _LogRowState extends State<_LogRow> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final entry = widget.entry;
    final row = MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: XtMotion.micro,
          curve: XtMotion.easeOut,
          height: 56,
          margin: const EdgeInsets.only(bottom: 2),
          padding: const EdgeInsets.symmetric(horizontal: 8),
          decoration: BoxDecoration(
            color: widget.selected
                ? XtColors.selected(context)
                : (_hover ? XtColors.hover(context) : Colors.transparent),
            borderRadius: BorderRadius.circular(XtRadius.card),
          ),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _formatDate(entry.started),
                      style: TextStyle(
                        fontSize: 13,
                        color: XtColors.textPrimary(context),
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      [
                        entry.name.isEmpty ? entry.host : entry.name,
                        if (entry.user.isNotEmpty) entry.user,
                        _formatSize(entry.size),
                      ].join('  ·  '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11.5,
                        color: XtColors.textSecondary(context),
                      ),
                    ),
                  ],
                ),
              ),
              // The hover delete chip stays out of narrow rows; the row's
              // context menu still exposes Delete without crowding the text.
              if (_hover && !widget.compact)
                XtActionButton(
                  key: ValueKey('log-row-delete-${entry.file}'),
                  icon: LucideIcons.trash2,
                  variant: XtActionVariant.danger,
                  tooltip: AppLanguage.tr(context, 'Delete log'),
                  height: 30,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  onPressed: widget.onDelete,
                ),
            ],
          ),
        ),
      ),
    );
    return XtContextMenu(
      items: [
        XtMenuItem(
          label: 'Open',
          icon: LucideIcons.fileText,
          onSelected: widget.onTap,
        ),
        XtMenuItem(
          // The core only reports the transcript's file name here, so the menu
          // must not claim to copy a full path.
          label: 'Copy file name',
          icon: LucideIcons.copy,
          onSelected: () => Clipboard.setData(ClipboardData(text: entry.file)),
        ),
        const XtMenuSeparator(),
        XtMenuItem(
          label: 'Delete',
          icon: LucideIcons.trash2,
          destructive: true,
          onSelected: widget.onDelete,
        ),
        XtMenuItem(
          label: 'Refresh',
          icon: LucideIcons.refreshCw,
          onSelected: widget.onRefresh,
        ),
      ],
      child: row,
    );
  }

  static String _formatDate(DateTime value) {
    String two(int n) => n.toString().padLeft(2, '0');
    return '${value.year}-${two(value.month)}-${two(value.day)} '
        '${two(value.hour)}:${two(value.minute)}';
  }

  static String _formatSize(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
}

class _LogViewer extends StatelessWidget {
  final SessionLogEntry entry;
  final SessionLogContent? content;
  final bool reading;

  /// Last failure (open/read/delete). Shown inside the viewer so the narrow
  /// full-page mode still reports it; [content] stays visible when a delete
  /// fails.
  final String? error;
  final VoidCallback? onRetry;
  final VoidCallback onDelete;
  final VoidCallback onClose;
  final bool narrow;

  /// The transcript split once per build: the list builder must not re-split a
  /// multi-megabyte string for every row it builds.
  List<String> get _lines => content?.text.split('\n') ?? const <String>[];

  const _LogViewer({
    required this.entry,
    required this.content,
    required this.reading,
    this.error,
    this.onRetry,
    required this.onDelete,
    required this.onClose,
    this.narrow = false,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      decoration: BoxDecoration(
        color: XtColors.page(context),
        border: narrow
            ? null
            : Border(left: BorderSide(color: XtColors.hairline(context))),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.fromLTRB(16, 10, 10, 10),
            decoration: BoxDecoration(
              border: Border(
                bottom: BorderSide(color: XtColors.hairline(context)),
              ),
            ),
            child: Row(
              children: [
                if (narrow) ...[
                  XtActionButton(
                    key: const ValueKey('log-back'),
                    icon: LucideIcons.arrowLeft,
                    tooltip: AppLanguage.tr(context, 'Back to session logs'),
                    height: 30,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    onPressed: onClose,
                  ),
                  const SizedBox(width: 8),
                ],
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        entry.name.isEmpty ? entry.host : entry.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.typography.semiBold.copyWith(
                          fontSize: 15,
                          color: XtColors.textPrimary(context),
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '${_LogRowState._formatDate(entry.started)}'
                        '${entry.user.isEmpty ? '' : '  ·  ${entry.user}'}'
                        '  ·  ${_LogRowState._formatSize(entry.size)}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11.5,
                          color: XtColors.textTertiary(context),
                        ),
                      ),
                    ],
                  ),
                ),
                XtActionButton(
                  key: const ValueKey('log-copy'),
                  icon: LucideIcons.copy,
                  tooltip: AppLanguage.tr(context, 'Copy transcript'),
                  height: 30,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  onPressed: content == null
                      ? null
                      : () => Clipboard.setData(
                          ClipboardData(text: content!.text),
                        ),
                ),
                const SizedBox(width: 4),
                XtActionButton(
                  key: const ValueKey('log-delete'),
                  icon: LucideIcons.trash2,
                  variant: XtActionVariant.danger,
                  tooltip: AppLanguage.tr(context, 'Delete log'),
                  height: 30,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  onPressed: onDelete,
                ),
                const SizedBox(width: 4),
                XtActionButton(
                  icon: LucideIcons.x,
                  tooltip: AppLanguage.tr(context, 'Close viewer'),
                  height: 30,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  onPressed: onClose,
                ),
              ],
            ),
          ),
          if (error != null)
            Container(
              margin: const EdgeInsets.fromLTRB(16, 10, 16, 0),
              padding: const EdgeInsets.fromLTRB(10, 8, 8, 8),
              decoration: BoxDecoration(
                color: XtColors.dangerTint(context),
                borderRadius: BorderRadius.circular(XtRadius.field),
              ),
              child: Row(
                children: [
                  Icon(
                    LucideIcons.circleAlert,
                    size: 15,
                    color: XtColors.dangerText(context),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      AppLanguage.tr(context, error!),
                      style: TextStyle(
                        fontSize: 12,
                        color: XtColors.dangerText(context),
                      ),
                    ),
                  ),
                  if (onRetry != null) ...[
                    const SizedBox(width: 8),
                    XtActionButton(
                      key: const ValueKey('log-retry'),
                      label: AppLanguage.tr(context, 'Retry'),
                      variant: XtActionVariant.secondary,
                      height: 26,
                      onPressed: onRetry,
                    ),
                  ],
                ],
              ),
            ),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
              child: Container(
                decoration: BoxDecoration(
                  color: XtColors.sunken(context),
                  borderRadius: BorderRadius.circular(XtRadius.card),
                  border: Border.all(color: XtColors.hairline(context)),
                ),
                child: reading
                    ? Center(
                        child: Text(
                          AppLanguage.tr(context, 'Opening transcript…'),
                          style: TextStyle(
                            color: XtColors.textTertiary(context),
                          ),
                        ),
                      )
                    : (content == null && error != null)
                    // The banner above already carries the failure and Retry.
                    ? const SizedBox.shrink()
                    : (content?.text.isEmpty ?? true)
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(24),
                          child: Text(
                            content?.closeReason == null ||
                                    content!.closeReason!.isEmpty
                                ? AppLanguage.tr(
                                    context,
                                    'This session produced no terminal output.',
                                  )
                                : AppLanguage.tr(
                                    context,
                                    'Session closed: {reason}',
                                    {'reason': content!.closeReason!},
                                  ),
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: 13,
                              color: XtColors.textTertiary(context),
                            ),
                          ),
                        ),
                      )
                    : Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (content!.truncated)
                            Container(
                              key: const ValueKey('log-truncated'),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 16,
                                vertical: 8,
                              ),
                              color: XtColors.sunken(context),
                              child: Text(
                                AppLanguage.tr(
                                  context,
                                  'Only the most recent output is shown; '
                                  'earlier lines were dropped.',
                                ),
                                style: TextStyle(
                                  fontSize: 11.5,
                                  color: XtColors.textTertiary(context),
                                ),
                              ),
                            ),
                          // A transcript is the one payload that can reach
                          // megabytes: render it line by line so only the
                          // visible rows are laid out, instead of one Text
                          // holding the whole session.
                          Expanded(
                            child: ListView.builder(
                              padding: const EdgeInsets.all(16),
                              itemCount: _lines.length,
                              itemBuilder: (context, index) => Text(
                                _lines[index],
                                style: TextStyle(
                                  fontFamily: 'Consolas',
                                  fontFamilyFallback: const [
                                    'Menlo',
                                    'Courier New',
                                  ],
                                  fontSize: 12.5,
                                  height: 1.5,
                                  color: XtColors.textPrimary(context),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
