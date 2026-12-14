/// Settings — the desktop settings window. Every control here changes a real
/// value: terminal rendering reads the core settings live, font choices are
/// persisted by [AppFonts], the SFTP download folder is used by the file
/// browser, and "Save session logs" controls the core transcript writer.
///
/// Header 80px, a 220px tab sidebar and the tab content, all painted from the
/// shared theme tokens. Every control is the shared primitive (XtSwitchRow,
/// XtSelectRow, XtStepper, XtCard) rather than a screen-local copy.
library;

import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:shadcn_flutter/shadcn_flutter.dart';

import '../../bridge/native_bridge.dart'
    show
        CoreSettings,
        NativeBridge,
        NativeBridgeError,
        coreVersionSync,
        exportProfileFromCore,
        importProfileToCore;
import '../../l10n/app_language.dart';
import '../../terminal/core_settings.dart';
import '../../theme/app_field.dart';
import '../../platform/platform.dart';
import '../../theme/app_fonts.dart';
import '../../theme/app_theme.dart';
import '../../widgets/primitives.dart';

class SettingsScreen extends StatefulWidget {
  final bool lightTheme;
  final ValueChanged<bool> onThemeChanged;
  final AppFonts fonts;
  final CoreSettingsController settings;

  /// Test/alternate persistence hook; defaults to the shared controller.
  final Future<String?> Function(Map<String, dynamic> values)? saveSettings;

  /// Test/alternate hooks for the blocking WebDAV / update-check calls. The
  /// defaults run the real bridge on a background isolate.
  final Future<Map<String, dynamic>> Function({required bool upload})?
  webdavSync;
  final Future<Map<String, dynamic>> Function()? checkForUpdate;

  /// Test/alternate hooks for the one-click update path: start the download,
  /// poll its native state, install it. The defaults call the real bridge
  /// (start/install on a background isolate, status is a cheap native read).
  /// [exitApp] exists so widget tests can assert the post-install exit without
  /// terminating the test process; production uses [exit].
  final Future<bool> Function()? startUpdateDownload;
  final Future<Map<String, dynamic>> Function()? updateDownloadStatus;
  final Future<Map<String, dynamic>> Function()? installUpdate;
  final void Function(int code)? exitApp;

  const SettingsScreen({
    super.key,
    required this.lightTheme,
    required this.onThemeChanged,
    required this.fonts,
    required this.settings,
    this.saveSettings,
    this.webdavSync,
    this.checkForUpdate,
    this.startUpdateDownload,
    this.updateDownloadStatus,
    this.installUpdate,
    this.exitApp,
  });

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  bool _dataBusy = false;
  bool _dataError = false;
  String? _dataStatus;

  Future<void> _exportProfile() async {
    setState(() {
      _dataBusy = true;
      _dataStatus = null;
      _dataError = false;
    });
    try {
      final export = await exportProfileFromCore();
      final location = await getSaveLocation(
        suggestedName: 'xenterm-profile.json',
      );
      if (location == null) {
        if (mounted) setState(() => _dataBusy = false);
        return;
      }
      await File(location.path).writeAsString(export.json, flush: true);
      if (!mounted) return;
      setState(() {
        _dataBusy = false;
        final file = location.path.split(Platform.pathSeparator).last;
        _dataStatus = export.count == 1
            ? AppLanguage.tr(context, 'Exported 1 session to {file}', {
                'file': file,
              })
            : AppLanguage.tr(context, 'Exported {count} sessions to {file}', {
                'count': export.count,
                'file': file,
              });
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _dataBusy = false;
        _dataError = true;
        _dataStatus = '$error';
      });
    }
  }

  Future<void> _importProfile() async {
    setState(() {
      _dataBusy = true;
      _dataStatus = null;
      _dataError = false;
    });
    try {
      final file = await openFile();
      if (file == null) {
        if (mounted) setState(() => _dataBusy = false);
        return;
      }
      final raw = await File(file.path).readAsString();
      // Validate first, then commit — the core is append-only either way.
      final preview = await importProfileToCore(raw, dryRun: true);
      final applied = await importProfileToCore(raw);
      if (!mounted) return;
      setState(() {
        _dataBusy = false;
        _dataStatus = applied.added == 1
            ? AppLanguage.tr(
                context,
                'Imported 1 session ({skipped} already present, skipped)',
                {'skipped': preview.skipped},
              )
            : AppLanguage.tr(
                context,
                'Imported {count} sessions ({skipped} already present, skipped)',
                {'count': applied.added, 'skipped': preview.skipped},
              );
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _dataBusy = false;
        _dataError = true;
        _dataStatus = '$error';
      });
    }
  }

  static const _tabs = [
    'Terminal',
    'SFTP',
    'Logs',
    'MCP',
    'Sync',
    'Shortcuts',
    'About',
  ];

  int _tab = 0;
  String? _saveError;
  bool _saving = false;
  String? _copiedLink;
  Timer? _copyReset;

  // WebDAV: text fields are saved on submit/blur, never on every keystroke, so
  // a typing session is one core write instead of one per character.
  final _webdavUrl = TextEditingController();
  final _webdavUsername = TextEditingController();
  final _webdavPassword = TextEditingController();
  final _webdavRemotePath = TextEditingController();
  bool _webdavFieldsSynced = false;
  bool _webdavBusy = false;
  bool _webdavError = false;
  String? _webdavStatus;

  /// The most recent WebDAV field write that has not finished yet. A sync
  /// clicked before that write settles waits for it, otherwise the sync isolate
  /// can read the previous URL or credentials out of the core.
  Future<String?>? _pendingWebdavSave;

  // Update check: the last report from the core, kept so the card can keep
  // showing versions and the download URL after the check finishes.
  bool _updateBusy = false;
  bool _updateError = false;
  String? _updateStatus;
  Map<String, dynamic>? _updateResult;

  // One-click update: the native download state polled every second, plus the
  // install result. All of it resets when a new check runs.
  Timer? _updatePoll;
  bool _pollInFlight = false;
  String _downloadState = 'idle';
  bool _downloadBusy = false;
  int _downloadReceived = 0;
  int _downloadTotal = 0;
  String? _downloadPath;
  String? _downloadError;
  bool _installBusy = false;
  String? _installMessage;

  /// The core's canonical version string, resolved once.
  ///
  /// `coreVersionSync()` crosses the FFI bridge; calling it from `build` made
  /// every Settings rebuild (tab switch, save spinner) pay for a native call.
  String? _coreVersion;

  static const _defaultRemotePath = 'xenterm-connections.json';

  @override
  void initState() {
    super.initState();
    widget.settings.addListener(_changed);
    _coreVersion = coreVersionSync();
    _syncWebdavFields();
    if (!widget.settings.loaded) widget.settings.load();
  }

  @override
  void dispose() {
    _copyReset?.cancel();
    _updatePoll?.cancel();
    widget.settings.removeListener(_changed);
    _webdavUrl.dispose();
    _webdavUsername.dispose();
    _webdavPassword.dispose();
    _webdavRemotePath.dispose();
    super.dispose();
  }

  void _changed() {
    _syncWebdavFields();
    if (mounted) setState(() {});
  }

  /// Fills the WebDAV inputs once the core settings are available. A secret is
  /// never prefilled: the password field starts empty and stays empty after a
  /// save, and the core only reports whether one is stored.
  void _syncWebdavFields() {
    if (_webdavFieldsSynced || !widget.settings.loaded) return;
    _webdavFieldsSynced = true;
    final core = _core;
    _webdavUrl.text = core.webdavUrl;
    _webdavUsername.text = core.webdavUsername;
    _webdavRemotePath.text = core.webdavRemotePath.isEmpty
        ? _defaultRemotePath
        : core.webdavRemotePath;
  }

  CoreSettings get _core => widget.settings.settings;

  /// Persists one settings write and reports whether it failed. The error is
  /// also surfaced on the page, but callers that chain a follow-up action (a
  /// sync after a WebDAV field edit) need to know the outcome themselves.
  Future<String?> _save(Map<String, dynamic> values) async {
    setState(() {
      _saving = true;
      _saveError = null;
    });
    final error =
        await (widget.saveSettings?.call(values) ??
            widget.settings.update(values));
    if (!mounted) return error;
    setState(() {
      _saving = false;
      _saveError = error;
    });
    return error;
  }

  Future<void> _chooseDownloadFolder() async {
    final directory = await getDirectoryPath();
    if (directory == null || directory.isEmpty) return;
    await _save({'download_dir': directory});
  }

  /// Commits one WebDAV text field. Empty values are meaningful for the URL,
  /// username and remote path; the password is only written when non-empty so
  /// clearing the box never wipes the saved secret. The write-only password is
  /// mirrored locally as `has_password`, which the core ignores on save.
  ///
  /// The successful save is what makes the field's draft its new baseline; the
  /// caller keeps the draft retryable when this returns an error.
  Future<String?> _saveWebdavField(String key, String value) async {
    if (key == 'webdav_password' && value.isEmpty) return null;
    final core = _core;
    final current = switch (key) {
      'webdav_url' => core.webdavUrl,
      'webdav_username' => core.webdavUsername,
      'webdav_remote_path' => core.webdavRemotePath,
      _ => null,
    };
    if (current != null && current == value) return null;
    final saving = _save({
      key: value,
      if (key == 'webdav_password') 'webdav_has_password': true,
    });
    _pendingWebdavSave = saving;
    final error = await saving;
    if (identical(_pendingWebdavSave, saving)) _pendingWebdavSave = null;
    if (!mounted) return error;
    // Only clear the box when it still holds exactly the value that was saved:
    // text typed while the write was in flight is a new, unsubmitted draft.
    if (key == 'webdav_password' &&
        error == null &&
        _webdavPassword.text == value) {
      _webdavPassword.clear();
    }
    return error;
  }

  /// Waits for the latest WebDAV field write, if one is still running. A blur
  /// right after Submit can queue the next write while the first is settling,
  /// so keep draining until nothing is pending. The same future is never
  /// awaited twice; the loop only re-arms when a new write replaced it.
  Future<String?> _awaitPendingWebdavSave() async {
    while (true) {
      final pending = _pendingWebdavSave;
      if (pending == null) return null;
      final error = await pending;
      if (identical(_pendingWebdavSave, pending)) _pendingWebdavSave = null;
      if (error != null) return error;
    }
  }

  Future<void> _runWebdavSync({required bool upload}) async {
    setState(() {
      _webdavBusy = true;
      _webdavStatus = null;
      _webdavError = false;
    });
    // The click that starts the sync can also be the blur that commits a field
    // edit. Let that write land first: the core must already hold the new URL
    // and credentials when the sync isolate reads them, and a failed write must
    // not be followed by a request to the old endpoint.
    final saveError = await _awaitPendingWebdavSave();
    if (!mounted) return;
    if (saveError != null) {
      setState(() {
        _webdavBusy = false;
        _webdavError = true;
        _webdavStatus = saveError;
      });
      return;
    }
    try {
      final result = await (widget.webdavSync ?? _webdavSyncFromCore)(
        upload: upload,
      );
      if (!mounted) return;
      if (result['ok'] != true) {
        setState(() {
          _webdavBusy = false;
          _webdavError = true;
          _webdavStatus =
              (result['error'] as String?) ??
              AppLanguage.tr(context, 'The sync could not be completed');
        });
        return;
      }
      final message = (result['message'] as String?) ?? '';
      final hint = upload
          ? AppLanguage.tr(context, 'Upload finished.')
          : AppLanguage.tr(
              context,
              'Reopen or refresh the session list to see the imported sessions.',
            );
      setState(() {
        _webdavBusy = false;
        _webdavError = false;
        _webdavStatus = message.isEmpty ? hint : '$message · $hint';
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _webdavBusy = false;
        _webdavError = true;
        _webdavStatus = '$error';
      });
    }
  }

  Future<void> _runUpdateCheck() async {
    _cancelUpdatePoll();
    setState(() {
      _updateBusy = true;
      _updateError = false;
      _updateStatus = null;
      _updateResult = null;
      _resetDownloadState();
    });
    try {
      final result = await (widget.checkForUpdate ?? _checkForUpdateFromCore)();
      if (!mounted) return;
      if (result['ok'] != true) {
        setState(() {
          _updateBusy = false;
          _updateError = true;
          _updateStatus =
              (result['error'] as String?) ??
              AppLanguage.tr(
                context,
                'The update check could not be completed',
              );
        });
        return;
      }
      setState(() {
        _updateBusy = false;
        _updateResult = result;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _updateBusy = false;
        _updateError = true;
        _updateStatus = '$error';
      });
    }
  }

  /// The lines under "Check now": the core's message, the version pair, the
  /// release page (also for the manual path) and, when a newer build exists,
  /// the one-click download/install controls.
  List<Widget> _updateDetails() {
    final result = _updateResult;
    if (result == null) return const [];
    final theme = Theme.of(context);
    final current = (result['current'] as String?) ?? '';
    final latest = (result['latest'] as String?) ?? '';
    final message = (result['message'] as String?) ?? '';
    final available = result['available'] == true;
    final url = (result['url'] as String?) ?? '';
    final canDownload =
        available && ((result['download_url'] as String?)?.isNotEmpty ?? false);
    return [
      if (message.isNotEmpty) _SettingsText(message),
      if (current.isNotEmpty || latest.isNotEmpty)
        _SettingsText(
          latest.isEmpty
              ? AppLanguage.tr(context, 'Current version: {current}', {
                  'current': current,
                })
              : AppLanguage.tr(
                  context,
                  'Current version: {current} · latest: {latest}',
                  {'current': current, 'latest': latest},
                ),
        ),
      if (url.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(top: 10),
          child: SelectableText(
            url,
            style: theme.typography.mono.copyWith(
              fontSize: 12,
              color: XtColors.accent(context),
            ),
          ),
        ),
      if (canDownload) ..._downloadControls(),
      if (_installMessage != null)
        _SettingsText(_installMessage!, color: XtColors.accent(context)),
      if (_downloadError != null)
        _SettingsText(_downloadError!, color: XtColors.danger(context)),
    ];
  }

  /// Runs the blocking core sync off the UI thread. The bridge call opens a
  /// network request, so it must never run on the frame that drew the button.
  static Future<Map<String, dynamic>> _webdavSyncFromCore({
    required bool upload,
  }) {
    return Isolate.run(() {
      final bridge = NativeBridge.tryLoad();
      if (bridge == null) {
        throw NativeBridgeError(NativeBridge.unavailableMessage());
      }
      return bridge.webdavSync(upload: upload);
    });
  }

  static Future<Map<String, dynamic>> _checkForUpdateFromCore() {
    return Isolate.run(() {
      final bridge = NativeBridge.tryLoad();
      if (bridge == null) {
        throw NativeBridgeError(NativeBridge.unavailableMessage());
      }
      return bridge.checkForUpdate();
    });
  }

  void _cancelUpdatePoll() {
    _updatePoll?.cancel();
    _updatePoll = null;
  }

  /// Back to "no download has started yet". Called from `setState` while a new
  /// check runs, so a package from the previous check can never be installed.
  void _resetDownloadState() {
    _cancelUpdatePoll();
    _downloadState = 'idle';
    _downloadBusy = false;
    _downloadReceived = 0;
    _downloadTotal = 0;
    _downloadPath = null;
    _downloadError = null;
    _installBusy = false;
    _installMessage = null;
  }

  /// Starts the native download and then polls its state once per second
  /// until it is `ready` or `failed`.
  Future<void> _startUpdateDownload() async {
    final result = _updateResult;
    if (result == null || result['available'] != true) return;
    _cancelUpdatePoll();
    setState(() {
      _downloadBusy = true;
      _downloadState = 'downloading';
      _downloadReceived = 0;
      _downloadTotal = (result['asset_size'] as num?)?.toInt() ?? 0;
      _downloadPath = null;
      _downloadError = null;
      _installMessage = null;
    });
    try {
      final started =
          await (widget.startUpdateDownload ?? _startUpdateDownloadFromCore)();
      if (!mounted) return;
      if (!started) {
        // The core records why in its status (no plan, unsafe URL, ...).
        await _pollUpdateStatus();
        return;
      }
      _updatePoll = Timer.periodic(
        const Duration(seconds: 1),
        (_) => unawaited(_pollUpdateStatus()),
      );
      await _pollUpdateStatus();
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _downloadBusy = false;
        _downloadState = 'failed';
        _downloadError = '$error';
      });
    }
  }

  /// Reads the native status once and stops polling at a terminal state.
  /// The native read is an in-process JSON snapshot, cheap enough for a 1s
  /// Timer; the actual transfer runs on a native thread.
  Future<void> _pollUpdateStatus() async {
    if (_pollInFlight) return;
    _pollInFlight = true;
    try {
      final status =
          await (widget.updateDownloadStatus ??
              _updateDownloadStatusFromCore)();
      if (!mounted) return;
      final state = (status['state'] as String?) ?? 'failed';
      final received = (status['received'] as num?)?.toInt() ?? 0;
      final total = (status['total'] as num?)?.toInt() ?? 0;
      setState(() {
        _downloadState = state;
        _downloadReceived = received;
        _downloadTotal = total;
        _downloadPath = status['path'] as String?;
        _downloadError = status['error'] as String?;
        _downloadBusy = state == 'downloading';
        if (state == 'ready' || state == 'failed') {
          _cancelUpdatePoll();
        }
      });
    } catch (error) {
      if (!mounted) return;
      _cancelUpdatePoll();
      setState(() {
        _downloadBusy = false;
        _downloadState = 'failed';
        _downloadError = '$error';
      });
    } finally {
      _pollInFlight = false;
    }
  }

  /// Installs the verified package. Windows and macOS replace the running app,
  /// so the process exits once the message had a frame to render; Linux asks
  /// for a restart instead.
  Future<void> _installUpdate() async {
    setState(() {
      _installBusy = true;
      _installMessage = null;
      _downloadError = null;
    });
    try {
      final result = await (widget.installUpdate ?? _installUpdateFromCore)();
      if (!mounted) return;
      if (result['ok'] != true) {
        setState(() {
          _installBusy = false;
          _downloadError =
              (result['error'] as String?) ??
              AppLanguage.tr(context, 'The update could not be installed');
        });
        return;
      }
      final message = (result['message'] as String?) ?? '';
      setState(() {
        _installBusy = false;
        _installMessage = message.isEmpty
            ? AppLanguage.tr(context, 'The update has been installed.')
            : message;
      });
      final quit =
          Platform.isWindows || Platform.isMacOS || widget.exitApp != null;
      if (quit) {
        // Give the status a frame, then exit so the installer can replace the
        // files this process still has open.
        await Future<void>.delayed(const Duration(milliseconds: 600));
        if (!mounted) return;
        final exitApp = widget.exitApp;
        if (exitApp != null) {
          exitApp(0);
        } else {
          exit(0);
        }
      }
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _installBusy = false;
        _downloadError = '$error';
      });
    }
  }

  static Future<bool> _startUpdateDownloadFromCore() {
    return Isolate.run(() {
      final bridge = NativeBridge.tryLoad();
      if (bridge == null) {
        throw NativeBridgeError(NativeBridge.unavailableMessage());
      }
      return bridge.startUpdateDownload();
    });
  }

  static Future<Map<String, dynamic>> _updateDownloadStatusFromCore() async {
    final bridge = NativeBridge.tryLoad();
    if (bridge == null) {
      throw NativeBridgeError(NativeBridge.unavailableMessage());
    }
    return bridge.updateDownloadStatus();
  }

  static Future<Map<String, dynamic>> _installUpdateFromCore() {
    return Isolate.run(() {
      final bridge = NativeBridge.tryLoad();
      if (bridge == null) {
        throw NativeBridgeError(NativeBridge.unavailableMessage());
      }
      return bridge.installUpdate();
    });
  }

  /// "12.3 MB" for the progress line; bytes stay exact in the tooltip-less
  /// text below it when the total is small.
  static String _formatBytes(int bytes) {
    const units = ['B', 'KB', 'MB', 'GB'];
    var value = bytes.toDouble();
    var unit = 0;
    while (value >= 1024 && unit < units.length - 1) {
      value /= 1024;
      unit++;
    }
    final digits = unit == 0 ? 0 : (value >= 100 ? 0 : 1);
    return '${value.toStringAsFixed(digits)} ${units[unit]}';
  }

  /// The progress / install controls under the version line. The native side
  /// owns which package was chosen; this only reflects its state.
  List<Widget> _downloadControls() {
    final theme = Theme.of(context);
    final result = _updateResult;
    final assetSize = (result?['asset_size'] as num?)?.toInt() ?? 0;
    final total = _downloadTotal > 0 ? _downloadTotal : assetSize;
    final double? progress = total > 0
        ? (_downloadReceived / total).clamp(0.0, 1.0).toDouble()
        : null;
    final percent = progress == null ? null : (progress * 100).floor();
    switch (_downloadState) {
      case 'downloading':
        return [
          const SizedBox(height: 12),
          Text(
            AppLanguage.tr(context, 'Downloading the update…'),
            style: theme.typography.normal.copyWith(
              fontSize: 13,
              color: XtColors.textSecondary(context),
            ),
          ),
          const SizedBox(height: 8),
          ClipRRect(
            borderRadius: BorderRadius.circular(3),
            child: LinearProgressIndicator(value: progress),
          ),
          const SizedBox(height: 6),
          Text(
            percent == null
                ? _formatBytes(_downloadReceived)
                : '${_formatBytes(_downloadReceived)} / '
                      '${_formatBytes(total)} · $percent%',
            style: theme.typography.mono.copyWith(
              fontSize: 12,
              color: XtColors.textSecondary(context),
            ),
          ),
        ];
      case 'ready':
        return [
          const SizedBox(height: 12),
          Text(
            AppLanguage.tr(
              context,
              'The update package is downloaded and SHA-256 verified.',
            ),
            style: theme.typography.normal.copyWith(
              fontSize: 13,
              color: XtColors.textSecondary(context),
            ),
          ),
          if (_downloadPath != null)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: SelectableText(
                _downloadPath!,
                style: theme.typography.mono.copyWith(
                  fontSize: 11,
                  color: XtColors.textTertiary(context),
                ),
              ),
            ),
          const SizedBox(height: 12),
          Row(
            children: [
              XtActionButton(
                key: const ValueKey('setting-update-install'),
                label: AppLanguage.tr(context, 'Install and restart'),
                icon: LucideIcons.play,
                variant: XtActionVariant.primary,
                onPressed: _installBusy ? null : _installUpdate,
              ),
              if (_installBusy) ...[
                const SizedBox(width: 12),
                const SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(strokeWidth: 1.5),
                ),
              ],
            ],
          ),
        ];
      case 'failed':
        return [
          const SizedBox(height: 12),
          XtActionButton(
            key: const ValueKey('setting-update-download'),
            label: AppLanguage.tr(context, 'Retry download'),
            icon: LucideIcons.refreshCw,
            variant: XtActionVariant.secondary,
            onPressed: _downloadBusy ? null : _startUpdateDownload,
          ),
        ];
      default:
        return [
          const SizedBox(height: 12),
          XtActionButton(
            key: const ValueKey('setting-update-download'),
            label: AppLanguage.tr(context, 'Download and install'),
            icon: LucideIcons.download,
            variant: XtActionVariant.primary,
            onPressed: _downloadBusy ? null : _startUpdateDownload,
          ),
        ];
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      color: XtColors.chrome(context),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            height: 80,
            padding: const EdgeInsets.fromLTRB(20, 25, 20, 0),
            decoration: BoxDecoration(
              border: Border(
                bottom: BorderSide(color: XtColors.hairline(context)),
              ),
            ),
            alignment: Alignment.topLeft,
            child: Row(
              children: [
                Text(
                  AppLanguage.tr(context, 'Settings'),
                  style: theme.typography.bold.copyWith(
                    fontSize: 24,
                    height: 45 / 24,
                    color: XtColors.textPrimary(context),
                  ),
                ),
                const Spacer(),
                if (_saving)
                  const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(strokeWidth: 1.5),
                  ),
              ],
            ),
          ),
          Expanded(
            child: LayoutBuilder(
              builder: (context, constraints) {
                final content = RepaintBoundary(
                  child: ColoredBox(
                    color: XtColors.page(context),
                    // The content column is capped at 700 and centred; the
                    // surrounding ListView scrolls so a short window never
                    // clips the last card, and the horizontal padding keeps the
                    // card off the window edge at narrow widths.
                    child: ListView(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 60),
                      children: [
                        // The error slot is always present so showing or
                        // clearing a save error never shifts the tab content
                        // by one index — that remounts every field below and
                        // would silently reset their committed baseline and
                        // in-progress drafts.
                        if (_saveError != null)
                          _SectionCard(
                            children: [
                              _SettingsText(
                                _saveError!,
                                color: XtColors.danger(context),
                              ),
                            ],
                          )
                        else
                          const SizedBox.shrink(),
                        ..._contentFor(_tab),
                      ],
                    ),
                  ),
                );
                // Very narrow windows cannot afford a 176px vertical rail next
                // to a 700px card column: switch to a horizontal, scrollable
                // tab strip above the content.
                if (constraints.maxWidth < XtBreakpoints.compact) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      RepaintBoundary(
                        child: SizedBox(
                          height: 52,
                          child: ListView.separated(
                            scrollDirection: Axis.horizontal,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 8,
                            ),
                            itemCount: _tabs.length,
                            separatorBuilder: (_, _) =>
                                const SizedBox(width: 6),
                            itemBuilder: (context, index) => XtActionButton(
                              label: AppLanguage.tr(context, _tabs[index]),
                              variant: index == _tab
                                  ? XtActionVariant.primary
                                  : XtActionVariant.secondary,
                              onPressed: () => setState(() => _tab = index),
                            ),
                          ),
                        ),
                      ),
                      Expanded(child: content),
                    ],
                  );
                }
                // Sidebar and content are separate layers: hovering a tab
                // never repaints the 700px card column and vice versa.
                final sidebarWidth = constraints.maxWidth < 1000
                    ? 176.0
                    : 220.0;
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    RepaintBoundary(
                      child: _TabSidebar(
                        width: sidebarWidth,
                        tabs: _tabs,
                        active: _tab,
                        onSelect: (i) => setState(() => _tab = i),
                      ),
                    ),
                    Expanded(child: content),
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  /// About tab: the real application icon, the canonical build version exactly
  /// as the Rust core reports it, a compact feature summary and the project
  /// links. Credits for people are intentionally not surfaced (that list only
  /// grows and belongs in the repository docs). Tapping a link copies it to the
  /// clipboard: the app deliberately ships without a URL-launcher dependency.
  void _copyLink(String label, String url) {
    Clipboard.setData(ClipboardData(text: url));
    _copyReset?.cancel();
    setState(() => _copiedLink = label);
    _copyReset = Timer(const Duration(seconds: 2), () {
      if (mounted) setState(() => _copiedLink = null);
    });
  }

  List<Widget> _aboutTab() {
    final theme = Theme.of(context);
    final version = _coreVersion;
    const repo = 'https://github.com/ixbaicn/XenTerm';
    final links = <(String, String, IconData)>[
      ('Source code', repo, LucideIcons.github),
      ('Issue tracker', '$repo/issues', LucideIcons.bug),
      ('Releases', '$repo/releases', LucideIcons.tag),
      ('License', '$repo/blob/main/LICENSE', LucideIcons.scale),
    ];
    final features = <(IconData, String, String)>[
      (LucideIcons.server, 'SSH / SFTP', 'File browsing and transfers'),
      (
        LucideIcons.cable,
        'Telnet / Serial',
        'Network devices and serial consoles',
      ),
      (LucideIcons.arrowLeftRight, 'Port forwarding', 'Tunnels and jump hosts'),
      (LucideIcons.braces, 'MCP / CLI', 'Automation without a JVM'),
    ];
    return [
      _SectionCard(
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(14),
                child: Image.asset(
                  'assets/app_icon.png',
                  width: 64,
                  height: 64,
                  // Decode at the largest size we can paint (3x for a 1.5x
                  // window) instead of the 256px source, so opening the About
                  // tab does not decode a full-size bitmap on its first frame.
                  cacheWidth: 192,
                  cacheHeight: 192,
                  gaplessPlayback: true,
                  filterQuality: FilterQuality.high,
                ),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      'XenTerm',
                      style: theme.typography.bold.copyWith(
                        fontSize: 20,
                        height: 1.2,
                        color: XtColors.textPrimary(context),
                      ),
                    ),
                    const SizedBox(height: 4),
                    // The canonical build identity, verbatim from the core
                    // (`xt-vX.Y.Z` or `xt-<channel>-<hash>-T<timestamp>`).
                    // Never localised: users paste it into bug reports and MCP
                    // clients see the same string.
                    Text(
                      version ?? '—',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.typography.mono.copyWith(
                        fontSize: 12,
                        color: XtColors.textSecondary(context),
                      ),
                    ),
                    const SizedBox(height: 10),
                    const Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        XtBadge(label: 'Rust'),
                        XtBadge(label: 'Flutter'),
                        XtBadge(label: 'MCP'),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 18),
          Text(
            AppLanguage.tr(
              context,
              'A lightweight SSH / SFTP / Telnet / serial terminal with a Rust '
              'core and a Flutter desktop UI.',
            ),
            style: theme.typography.normal.copyWith(
              fontSize: 13,
              height: 1.6,
              color: XtColors.textSecondary(context),
            ),
          ),
        ],
      ),
      // Mobile updates come from the App Store / Play, not from the desktop
      // release feed, so the whole one-click update section is desktop-only.
      if (isDesktopPlatform)
        _SectionCard(
        title: 'Updates',
        children: [
          XtSwitchRow(
            key: const ValueKey('setting-update-check-enabled'),
            label: 'Check for updates automatically',
            description:
                'Look for newer releases on GitHub when the app starts. Manual '
                'checks always work, even when this is off.',
            value: _core.updateCheckEnabled,
            onChanged: (value) => _save({'update_check_enabled': value}),
          ),
          Padding(
            padding: const EdgeInsets.only(top: 20),
            child: Row(
              children: [
                XtActionButton(
                  key: const ValueKey('setting-update-check-now'),
                  label: AppLanguage.tr(context, 'Check now'),
                  icon: LucideIcons.refreshCw,
                  variant: XtActionVariant.secondary,
                  onPressed: _updateBusy ? null : _runUpdateCheck,
                ),
                if (_updateBusy) ...[
                  const SizedBox(width: 12),
                  const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(strokeWidth: 1.5),
                  ),
                ],
              ],
            ),
          ),
          ..._updateDetails(),
          if (_updateStatus != null)
            _SettingsText(
              _updateStatus!,
              color: _updateError ? XtColors.danger(context) : null,
            )
          else if (_updateResult == null)
            const _SettingsText(
              'The check reads release metadata from GitHub. When a newer build '
              'exists, XenTerm downloads the matching package for this system, '
              'verifies its SHA-256 and installs it without leaving the app.',
            ),
        ],
      ),
      _SectionCard(
        title: 'Features',
        children: [
          const SizedBox(height: 2),
          for (var row = 0; row < features.length; row += 2)
            Padding(
              padding: EdgeInsets.only(top: row == 0 ? 10 : 18),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: _AboutFeature(
                      icon: features[row].$1,
                      title: features[row].$2,
                      detail: features[row].$3,
                    ),
                  ),
                  const SizedBox(width: 24),
                  Expanded(
                    child: row + 1 < features.length
                        ? _AboutFeature(
                            icon: features[row + 1].$1,
                            title: features[row + 1].$2,
                            detail: features[row + 1].$3,
                          )
                        : const SizedBox.shrink(),
                  ),
                ],
              ),
            ),
        ],
      ),
      _SectionCard(
        title: 'Developer & credits',
        children: [
          _SettingsText('Maintained by 小白 and the XenTerm contributors.'),
          _SettingsText(
            'Thanks to xue-ding-e and noerror6 for their contributions, and to '
            'the open-source projects this app is built on: Flutter, '
            'shadcn_flutter, Rust, russh, rio-vt, Lucide, Simple Icons and '
            'Twemoji.',
          ),
        ],
      ),
      _SectionCard(
        title: 'Links',
        children: [
          Padding(
            // Aligned with the link labels below.
            padding: const EdgeInsets.fromLTRB(8, 6, 8, 6),
            child: Text(
              AppLanguage.tr(
                context,
                'Tap a link to copy it to the clipboard.',
              ),
              style: theme.typography.normal.copyWith(
                fontSize: 12,
                color: XtColors.textTertiary(context),
              ),
            ),
          ),
          for (final (label, url, icon) in links)
            _LinkRow(
              label: label,
              url: url,
              icon: icon,
              copied: _copiedLink == label,
              onTap: () => _copyLink(label, url),
            ),
        ],
      ),
    ];
  }

  List<Widget> _contentFor(int tab) => switch (tab) {
    0 => _terminalTab(),
    1 => _sftpTab(),
    2 => _logsTab(),
    3 => isMobilePlatform ? _desktopOnlyTab('MCP') : _mcpTab(),
    4 => isMobilePlatform ? _desktopOnlyTab('WebDAV sync') : _syncTab(),
    5 => _shortcutsTab(),
    _ => _aboutTab(),
  };

  List<Widget> _terminalTab() {
    final fonts = widget.fonts;
    final core = _core;
    final language = AppLanguage.maybeOf(context);
    return [
      // Language is global, so it sits first: switching it rebuilds the whole
      // shell while every value below stays untouched.
      _SectionCard(
        title: 'Language',
        children: [
          XtSelectRow<String>(
            key: const ValueKey('setting-language'),
            label: 'Interface language',
            value: language?.code ?? 'en',
            options: const {'en': 'English', 'zh': '简体中文'},
            onChanged: (code) => language?.onChanged(code),
          ),
        ],
      ),
      _SectionCard(
        title: 'Terminal settings',
        children: [
          XtSelectRow<String>(
            label: 'Cursor style',
            value: switch (core.cursorStyle) {
              'bar' => 'Bar',
              'underline' => 'Underline',
              _ => 'Block',
            },
            options: const {
              'Block': 'Block',
              'Bar': 'Bar',
              'Underline': 'Underline',
            },
            onChanged: (value) => _save({
              'cursor_style': switch (value) {
                'Bar' => 'bar',
                'Underline' => 'underline',
                _ => 'block',
              },
            }),
          ),
          XtSelectRow<String>(
            label: 'Line spacing',
            value: switch (core.lineSpacing) {
              <= 0.92 => 'Compact',
              >= 1.08 => 'Relaxed',
              _ => 'Normal',
            },
            options: const {
              'Compact': 'Compact',
              'Normal': 'Normal',
              'Relaxed': 'Relaxed',
            },
            onChanged: (value) => _save({
              'line_spacing': switch (value) {
                'Compact' => 0.85,
                'Relaxed' => 1.15,
                _ => 1.0,
              },
            }),
          ),
          XtSwitchRow(
            key: const ValueKey('setting-padding'),
            label: 'Inset terminal text',
            description: 'Keep a small margin around the character grid',
            value: core.padding,
            onChanged: (value) => _save({'padding': value}),
          ),
          XtSwitchRow(
            key: const ValueKey('setting-bold'),
            label: 'Use a bold face for terminal text',
            value: core.bold,
            onChanged: (value) => _save({'bold': value}),
          ),
          XtSwitchRow(
            key: const ValueKey('setting-mouse-tracking'),
            label: 'Forward mouse events to terminal applications',
            description:
                'Send clicks, drags and wheel scrolls to applications that ask '
                'for mouse reporting (htop, mc, …). Off keeps every pointer '
                'event in the desktop UI.',
            value: core.mouseTracking,
            onChanged: (value) => _save({'mouse_tracking': value}),
          ),
          XtSwitchRow(
            key: const ValueKey('setting-command-bar'),
            label: 'Show the command bar',
            description:
                'Display the quick-command input row under the terminal. Turn '
                'this off to hide it.',
            value: !core.hideCmdBar,
            onChanged: (value) => _save({'hide_cmd_bar': !value}),
          ),
        ],
      ),
      _SectionCard(
        children: [
          XtSelectRow<String>(
            label: 'Font',
            value: fonts.terminalFamily.isEmpty
                ? 'Default'
                : _familyLabel(fonts.terminalFamily),
            options: _fontChoice(fonts),
            onChanged: (value) => setState(() {
              fonts.setTerminalFamily(
                value == 'Default' ? '' : _familyValue(value),
              );
            }),
          ),
          _StepperRow(
            label: 'Text Size',
            keyPrefix: 'terminal',
            value: fonts.terminalSize,
            onChanged: fonts.setTerminalSize,
            min: 10,
            max: 28,
          ),
        ],
      ),
      _SectionCard(
        title: 'Terminal theme',
        children: [
          XtSelectRow<String>(
            label: 'Theme',
            value: widget.lightTheme ? 'Light' : 'Dark',
            options: const {'Dark': 'Dark', 'Light': 'Light'},
            onChanged: (value) => widget.onThemeChanged(value == 'Light'),
          ),
        ],
      ),
      _SectionCard(
        title: 'Interface',
        children: [
          XtSelectRow<String>(
            label: 'Font',
            value: fonts.uiFamily.isEmpty
                ? 'Default'
                : _familyLabel(fonts.uiFamily),
            options: _fontChoice(fonts),
            onChanged: (value) => setState(() {
              fonts.setUiFamily(value == 'Default' ? '' : _familyValue(value));
            }),
          ),
          _StepperRow(
            label: 'Text Size',
            keyPrefix: 'interface',
            value: fonts.uiSize,
            onChanged: fonts.setUiSize,
            min: 11,
            max: 22,
          ),
          _DestinationRow(
            label: 'Import font (TTF/OTF)',
            onTap: () async {
              await fonts.importFont();
              if (mounted) setState(() {});
            },
          ),
          if (fonts.error != null)
            _SettingsText(fonts.error!, color: XtColors.danger(context))
          else
            const _SettingsText(
              'Imported fonts are stored in this device\'s app data.',
            ),
        ],
      ),
    ];
  }

  List<Widget> _sftpTab() => [
    _SectionCard(
      title: 'SFTP settings',
      children: [
        XtSwitchRow(
          key: const ValueKey('setting-sftp-follow'),
          label: 'Follow the terminal directory',
          description: 'Open the file browser at the shell\'s current folder when supported',
          value: _core.sftpFollowCd,
          onChanged: (value) => _save({'sftp_follow_cd': value}),
        ),
        _PathRow(
          label: 'Download folder',
          value: _core.downloadDir.isEmpty
              ? 'Ask for a folder each time'
              : _core.downloadDir,
          onChoose: _chooseDownloadFolder,
        ),
        if (_core.downloadDir.isNotEmpty)
          _DestinationRow(
            label: 'Clear download folder',
            onTap: () => _save({'download_dir': ''}),
          ),
        XtSwitchRow(
          key: const ValueKey('setting-download-always-ask'),
          label: 'Always ask where to save downloads',
          description:
              'Ignore the configured folder and open the picker for every '
              'download.',
          value: _core.downloadAlwaysAsk,
          onChanged: (value) => _save({'download_always_ask': value}),
        ),
        const _SettingsText(
          'Downloaded files are written to this folder; the picker appears when '
          'no folder is set or "Always ask" is on.',
        ),
      ],
    ),
  ];

  /// MCP service settings. These feed the same profile the stdio/HTTP MCP
  /// service reads (`xenterm mcp serve`); the desktop app itself never starts
  /// a listener, so this page only grants/withdraws permissions.
  List<Widget> _mcpTab() {
    final core = _core;
    final full = core.mcpAccessMode == 'full';
    return [
      _SectionCard(
        title: 'MCP server',
        children: [
          XtSwitchRow(
            key: const ValueKey('setting-mcp-enabled'),
            label: 'Enable MCP server',
            description:
                'Allow the stdio/HTTP MCP service (xenterm mcp serve) to use '
                'this profile. Off by default.',
            value: core.mcpEnabled,
            onChanged: (value) => _save({'mcp_enabled': value}),
          ),
          XtSelectRow<String>(
            key: const ValueKey('setting-mcp-access-mode'),
            label: 'Access mode',
            value: full ? 'Full access' : 'Restricted',
            options: const {
              'Restricted': 'Restricted',
              'Full access': 'Full access',
            },
            onChanged: (value) => _save({
              'mcp_access_mode': value == 'Full access' ? 'full' : 'restricted',
            }),
          ),
          const _SettingsText(
            'Full access grants every permission below. The desktop app does '
            'not start an MCP server; these settings apply to the service '
            'started with "xenterm mcp serve".',
          ),
        ],
      ),
      _SectionCard(
        title: 'Permissions',
        children: [
          XtSwitchRow(
            key: const ValueKey('setting-mcp-credentials'),
            label: 'Use saved credentials',
            description:
                'Let MCP tools use passwords and keys already stored by '
                'XenTerm. Secrets are never returned to clients.',
            value: full || core.mcpUseSavedCredentials,
            onChanged: full
                ? null
                : (value) => _save({'mcp_use_saved_credentials': value}),
          ),
          XtSwitchRow(
            key: const ValueKey('setting-mcp-commands'),
            label: 'Run commands on saved sessions',
            description:
                'Allow non-interactive commands on saved SSH sessions under '
                'each session account.',
            value: full || core.mcpAllowCommands,
            onChanged: full
                ? null
                : (value) => _save({'mcp_allow_commands': value}),
          ),
          XtSwitchRow(
            key: const ValueKey('setting-mcp-transfers'),
            label: 'Transfer files',
            description:
                'Allow uploading local files and downloading remote files '
                'through MCP.',
            value: full || core.mcpAllowFileTransfers,
            onChanged: full
                ? null
                : (value) => _save({'mcp_allow_file_transfers': value}),
          ),
          const _SettingsText(
            'Every permission is independent and off by default; enabling one '
            'never grants another. Use the CLI permission mode for unattended '
            'automation.',
          ),
        ],
      ),
      _SectionCard(
        title: 'Execution history',
        children: [
          XtSwitchRow(
            key: const ValueKey('setting-mcp-execution-log'),
            label: 'Record command and file operations',
            description:
                'Personal history of CLI/MCP operations. Off by default; '
                'enabling history never grants access, and command output is '
                'not stored.',
            value: core.mcpExecutionLogEnabled,
            onChanged: (value) => _save({'mcp_execution_log_enabled': value}),
          ),
          if (core.mcpExecutionLogEnabled)
            _StepperRow(
              label: 'Retention (days)',
              keyPrefix: 'mcp-retention',
              value: core.mcpExecutionLogRetentionDays.toDouble(),
              onChanged: (value) =>
                  _save({'mcp_execution_log_retention_days': value.round()}),
              min: 1,
              max: 365,
            ),
        ],
      ),
    ];
  }

  /// WebDAV sync. The core owns the network request and the import; this page
  /// only selects the endpoint and triggers one manual upload or download.
  /// A tab that only has meaning on the desktop build (the MCP service and
  /// the WebDAV sync both live in the desktop-side core).
  List<Widget> _desktopOnlyTab(String feature) => [
    _SectionCard(
      children: [
        _SettingsText(
          AppLanguage.tr(
            context,
            '{feature} is available in the desktop app.',
            {'feature': feature},
          ),
        ),
      ],
    ),
  ];

  List<Widget> _syncTab() {
    final core = _core;
    final hasPassword = core.webdavHasPassword;
    return [
      _SectionCard(
        title: 'WebDAV sync',
        children: [
          XtSwitchRow(
            key: const ValueKey('setting-webdav-enabled'),
            label: 'Enable WebDAV sync',
            description:
                'Allow this profile to upload its saved sessions to a WebDAV '
                'server and import the copy stored there.',
            value: core.webdavEnabled,
            onChanged: (value) => _save({'webdav_enabled': value}),
          ),
          _SettingsFieldRow(
            fieldKey: 'setting-webdav-url',
            label: 'Server URL',
            hint: 'https://dav.example.com/remote.php/dav/files/me',
            controller: _webdavUrl,
            onCommit: (value) => _saveWebdavField('webdav_url', value),
          ),
          _SettingsFieldRow(
            fieldKey: 'setting-webdav-username',
            label: 'Username',
            hint: 'WebDAV user name',
            controller: _webdavUsername,
            onCommit: (value) => _saveWebdavField('webdav_username', value),
          ),
          _SettingsFieldRow(
            fieldKey: 'setting-webdav-password',
            label: 'Password',
            hint: hasPassword
                ? 'Password is saved — leave blank to keep it'
                : 'Password (stored encrypted by the core)',
            obscure: true,
            controller: _webdavPassword,
            onCommit: (value) => _saveWebdavField('webdav_password', value),
          ),
          _SettingsText(
            hasPassword
                ? 'A password is already saved for this profile. Leave the '
                      'field blank to keep it, or type a new password to '
                      'replace it. The saved password is never shown here.'
                : 'Leave the password field blank to sync without one. A '
                      'password you type is stored encrypted by the core and is '
                      'never shown again.',
          ),
          _SettingsFieldRow(
            fieldKey: 'setting-webdav-remote-path',
            label: 'Remote file',
            hint: _defaultRemotePath,
            controller: _webdavRemotePath,
            onCommit: (value) => _saveWebdavField('webdav_remote_path', value),
          ),
          XtSwitchRow(
            key: const ValueKey('setting-webdav-invalid-certs'),
            label: 'Accept invalid certificates',
            description:
                'Skip TLS verification for this server. Only use it with a '
                'self-signed certificate you control.',
            value: core.webdavAcceptInvalidCerts,
            onChanged: (value) => _save({'webdav_accept_invalid_certs': value}),
          ),
          Padding(
            padding: const EdgeInsets.only(top: 20),
            child: Row(
              children: [
                XtActionButton(
                  key: const ValueKey('setting-webdav-upload'),
                  label: AppLanguage.tr(context, 'Upload to server'),
                  icon: LucideIcons.upload,
                  variant: XtActionVariant.secondary,
                  onPressed: _webdavBusy
                      ? null
                      : () => _runWebdavSync(upload: true),
                ),
                const SizedBox(width: 10),
                XtActionButton(
                  key: const ValueKey('setting-webdav-download'),
                  label: AppLanguage.tr(context, 'Download from server'),
                  icon: LucideIcons.download,
                  variant: XtActionVariant.secondary,
                  onPressed: _webdavBusy
                      ? null
                      : () => _runWebdavSync(upload: false),
                ),
                if (_webdavBusy) ...[
                  const SizedBox(width: 12),
                  const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(strokeWidth: 1.5),
                  ),
                ],
              ],
            ),
          ),
          if (_webdavStatus != null)
            _SettingsText(
              _webdavStatus!,
              color: _webdavError ? XtColors.danger(context) : null,
            ),
          const _SettingsText(
            'Upload writes every saved session to the remote file as JSON. '
            'Download imports the remote copy; existing sessions are kept and '
            'only new ones are added. A download applies immediately, so reopen '
            'or refresh the session list to see the imported hosts.',
          ),
        ],
      ),
    ];
  }

  List<Widget> _logsTab() => [
    _SectionCard(
      title: 'Session logs',
      children: [
        XtSwitchRow(
          key: const ValueKey('setting-session-logs'),
          label: 'Save session logs',
          description:
              'Record new terminal sessions as text transcripts. Existing '
              'sessions are not recorded retroactively.',
          value: _core.sessionLogs,
          onChanged: (value) => _save({'session_logs': value}),
        ),
        const _SettingsText(
          'Transcripts are stored in the app data folder and appear in Logs, '
          'where they can be opened or deleted. Nothing is uploaded.',
        ),
      ],
    ),
    _SectionCard(
      title: 'Profile data',
      children: [
        _DestinationRow(
          key: const ValueKey('settings-export'),
          label: 'Export sessions (JSON)',
          onTap: _dataBusy ? null : _exportProfile,
        ),
        _DestinationRow(
          key: const ValueKey('settings-import'),
          label: 'Import sessions (JSON)',
          onTap: _dataBusy ? null : _importProfile,
        ),
        if (_dataStatus != null)
          _SettingsText(
            _dataStatus!,
            color: _dataError == true ? XtColors.danger(context) : null,
          )
        else
          const _SettingsText(
            'Exports carry every saved host; secrets are written in the '
            'portable encrypted form. Importing never overwrites existing '
            'sessions — new ones are appended.',
          ),
      ],
    ),
  ];

  List<Widget> _shortcutsTab() => const [
    _SectionCard(
      title: 'Keyboard shortcuts',
      children: [
        _ShortcutRow(
          keys: 'Ctrl+Shift+F',
          action: 'Search the terminal buffer',
        ),
        _ShortcutRow(
          keys: 'Ctrl+L',
          action: 'Clear the screen (sent to the shell)',
        ),
        _ShortcutRow(keys: 'Ctrl+C', action: 'Interrupt the running command'),
        _ShortcutRow(keys: 'Shift+Tab', action: 'Backtab'),
        _ShortcutRow(
          keys: 'Home / End / PgUp / PgDn',
          action: 'Move through the terminal buffer',
        ),
        _ShortcutRow(keys: 'Enter', action: 'Run the command'),
      ],
    ),
  ];

  // Font families are stored as family identifiers; show their display names.
  Map<String, String> _fontChoice(AppFonts fonts) => {
    for (final label in _fontOptions(fonts)) label: label,
  };

  List<String> _fontOptions(AppFonts fonts) => [
    'Default',
    for (final f in fonts.imported) f.name,
  ];

  String _familyLabel(String family) {
    for (final f in widget.fonts.imported) {
      if (f.family == family) return f.name;
    }
    return 'Default';
  }

  String _familyValue(String label) {
    for (final f in widget.fonts.imported) {
      if (f.name == label) return f.family;
    }
    return '';
  }
}

// ── The 220px tab sidebar ───────────────────────────────────────────────
class _TabSidebar extends StatelessWidget {
  final double width;
  final List<String> tabs;
  final int active;
  final ValueChanged<int> onSelect;

  const _TabSidebar({
    required this.width,
    required this.tabs,
    required this.active,
    required this.onSelect,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      width: width,
      decoration: BoxDecoration(
        color: XtColors.chrome(context),
        border: Border(right: BorderSide(color: XtColors.hairline(context))),
      ),
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 0; i < tabs.length; i++)
            _TabItem(
              label: AppLanguage.tr(context, tabs[i]),
              selected: i == active,
              onTap: () => onSelect(i),
            ),
        ],
      ),
    );
  }
}

class _TabItem extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;

  const _TabItem({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      child: XtHoverRow(
        selected: selected,
        onTap: onTap,
        height: 36,
        radius: XtRadius.field,
        padding: const EdgeInsets.symmetric(horizontal: 15),
        child: Align(
          alignment: Alignment.centerLeft,
          child: Text(
            label,
            style: theme.typography.normal.copyWith(
              fontSize: 13,
              color: selected
                  ? XtColors.textPrimary(context)
                  : XtColors.textSecondary(context),
            ),
          ),
        ),
      ),
    );
  }
}

/// A read-only path with a real folder picker.
class _PathRow extends StatelessWidget {
  final String label;
  final String value;
  final VoidCallback onChoose;

  const _PathRow({
    required this.label,
    required this.value,
    required this.onChoose,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 20),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  AppLanguage.tr(context, label),
                  style: theme.typography.medium.copyWith(
                    fontSize: 13,
                    color: XtColors.textPrimary(context),
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  AppLanguage.tr(context, value),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.typography.normal.copyWith(
                    fontSize: 13,
                    color: XtColors.textTertiary(context),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          XtActionButton(
            label: AppLanguage.tr(context, 'Choose…'),
            variant: XtActionVariant.secondary,
            onPressed: onChoose,
          ),
        ],
      ),
    );
  }
}

/// One accurate shortcut entry (no fake alternative key bindings).
class _ShortcutRow extends StatelessWidget {
  final String keys;
  final String action;

  const _ShortcutRow({required this.keys, required this.action});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 14),
      child: Row(
        children: [
          XtKeyChip(label: keys),
          const SizedBox(width: 14),
          Expanded(
            child: Text(
              AppLanguage.tr(context, action),
              style: theme.typography.normal.copyWith(
                fontSize: 13,
                color: XtColors.textSecondary(context),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ── Section card: max-width 700, 20 padding, surface fill, radius 10 ────
class _SectionCard extends StatelessWidget {
  final String? title;
  final List<Widget> children;

  const _SectionCard({this.title, required this.children});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 700),
        child: XtCard(
          margin: const EdgeInsets.only(top: 30),
          padding: const EdgeInsets.all(20),
          radius: XtRadius.field,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (title != null)
                Text(
                  AppLanguage.tr(context, title!),
                  style: theme.typography.normal.copyWith(
                    fontSize: 16,
                    height: 1.75,
                    color: XtColors.textPrimary(context),
                  ),
                ),
              ...children,
            ],
          ),
        ),
      ),
    );
  }
}

/// "Text Size" with a minus/plus pair and a centred numeric field.
class _StepperRow extends StatelessWidget {
  final String label;
  final double value;
  final ValueChanged<double> onChanged;
  final double min;
  final double max;
  final String keyPrefix;

  const _StepperRow({
    required this.label,
    required this.value,
    required this.onChanged,
    required this.min,
    required this.max,
    required this.keyPrefix,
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
          // The two step buttons are the shared XtIconButton, so settings and
          // the terminal tools panel cannot drift apart. Their ValueKeys stay
          // because the widget tests drive them.
          XtIconButton(
            key: ValueKey('$keyPrefix-minus'),
            icon: LucideIcons.minus,
            size: 34,
            iconSize: 14,
            onPressed: value > min ? () => onChanged(value - 1) : null,
          ),
          SizedBox(
            width: 51,
            child: Text(
              '${value.round()}',
              textAlign: TextAlign.center,
              style: theme.typography.normal.copyWith(
                fontSize: 13,
                color: XtColors.textPrimary(context),
              ),
            ),
          ),
          XtIconButton(
            key: ValueKey('$keyPrefix-plus'),
            icon: LucideIcons.plus,
            size: 34,
            iconSize: 14,
            onPressed: value < max ? () => onChanged(value + 1) : null,
          ),
        ],
      ),
    );
  }
}

/// A destination row: label left, chevron right.
class _DestinationRow extends StatelessWidget {
  final String label;

  /// Null disables the row (shown muted, not tappable) while a long export or
  /// import runs.
  final VoidCallback? onTap;

  const _DestinationRow({super.key, required this.label, this.onTap});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return MouseRegion(
      cursor: onTap == null ? MouseCursor.defer : SystemMouseCursors.click,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.only(top: 20),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  AppLanguage.tr(context, label),
                  style: theme.typography.medium.copyWith(
                    fontSize: 13,
                    color: onTap == null
                        ? XtColors.textDisabled(context)
                        : XtColors.textPrimary(context),
                  ),
                ),
              ),
              Icon(
                LucideIcons.chevronRight,
                size: 15,
                color: XtColors.textTertiary(context),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// One feature summary on the About page: a real icon, a title and a short
/// detail line. Two of these form a row in the 700px settings column.
class _AboutFeature extends StatelessWidget {
  final IconData icon;
  final String title;
  final String detail;

  const _AboutFeature({
    required this.icon,
    required this.title,
    required this.detail,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: 30,
          height: 30,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: XtColors.selected(context),
            borderRadius: BorderRadius.circular(XtRadius.menu),
          ),
          child: Icon(icon, size: 15, color: XtColors.textSecondary(context)),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                AppLanguage.tr(context, title),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.typography.medium.copyWith(
                  fontSize: 13,
                  color: XtColors.textPrimary(context),
                ),
              ),
              const SizedBox(height: 2),
              Text(
                AppLanguage.tr(context, detail),
                style: theme.typography.normal.copyWith(
                  fontSize: 12,
                  height: 1.35,
                  color: XtColors.textTertiary(context),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// One About link row: a real destination icon, label and copy affordance. The
/// URL is the clipboard payload, not body copy — raw URLs wrap badly and add
/// noise to a settings card.
class _LinkRow extends StatelessWidget {
  final String label;
  final String url;
  final IconData icon;
  final bool copied;
  final VoidCallback onTap;

  const _LinkRow({
    required this.label,
    required this.url,
    required this.icon,
    required this.copied,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return XtHoverRow(
      onTap: onTap,
      height: 38,
      margin: const EdgeInsets.only(top: 2),
      padding: const EdgeInsets.symmetric(horizontal: 8),
      radius: XtRadius.menu,
      child: Row(
        children: [
          Icon(icon, size: 15, color: XtColors.textSecondary(context)),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              AppLanguage.tr(context, label),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.typography.medium.copyWith(
                fontSize: 13,
                color: XtColors.textPrimary(context),
              ),
            ),
          ),
          if (copied)
            Text(
              AppLanguage.tr(context, 'Copied'),
              style: theme.typography.normal.copyWith(
                fontSize: 12,
                color: XtColors.accent(context),
              ),
            ),
          const SizedBox(width: 6),
          Icon(
            copied ? LucideIcons.check : LucideIcons.copy,
            size: 14,
            color: copied
                ? XtColors.accent(context)
                : XtColors.textTertiary(context),
          ),
        ],
      ),
    );
  }
}

/// A labelled settings text field. It commits on Enter and when the field loses
/// focus, so one edit becomes one core write instead of one per keystroke; text
/// pushed in from outside the field (settings load, a cleared password) becomes
/// the new baseline and is never echoed back as a save. A commit that fails
/// leaves the draft uncommitted so the same value can be retried.
class _SettingsFieldRow extends StatefulWidget {
  final String fieldKey;
  final String label;
  final String hint;
  final TextEditingController controller;

  /// Persists the text and resolves to null on success or to the error message
  /// that should keep the edit retryable.
  final Future<String?> Function(String) onCommit;
  final bool obscure;

  const _SettingsFieldRow({
    required this.fieldKey,
    required this.label,
    required this.hint,
    required this.controller,
    required this.onCommit,
    this.obscure = false,
  });

  @override
  State<_SettingsFieldRow> createState() => _SettingsFieldRowState();
}

class _SettingsFieldRowState extends State<_SettingsFieldRow> {
  late final FocusNode _focus = FocusNode();

  /// Text last seen from the core, set eagerly in [initState]. It only moves
  /// forward once a write actually succeeded.
  String _committed = '';

  /// True while a commit is in flight, so one edit cannot issue two writes.
  bool _committing = false;

  /// The text a submit/blur asked to save while a write was already in flight.
  /// It is replayed once that write succeeds, but never as an auto-submit of a
  /// different draft typed afterwards.
  String? _queuedCommitText;

  @override
  void initState() {
    super.initState();
    _committed = widget.controller.text;
    _focus.addListener(_onFocusChanged);
    widget.controller.addListener(_onTextChanged);
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onTextChanged);
    _focus.dispose();
    super.dispose();
  }

  void _onFocusChanged() {
    if (!_focus.hasFocus) _commit();
  }

  void _onTextChanged() {
    if (!_focus.hasFocus) _committed = widget.controller.text;
  }

  Future<void> _commit() async {
    if (_committing) {
      _queuedCommitText = widget.controller.text;
      return;
    }
    final text = widget.controller.text;
    if (text == _committed) return;
    _committing = true;
    String? error;
    try {
      error = await widget.onCommit(text);
    } finally {
      _committing = false;
    }
    if (!mounted) return;
    // A failed write keeps [_committed] at the last value the core accepted, so
    // Enter/blur can retry the same draft; a successful one makes it the new
    // baseline and repeated submits of that value are deduped.
    if (error == null) _committed = text;
    final queued = _queuedCommitText;
    _queuedCommitText = null;
    // Replay only the edit that was already submitted or blurred, and only
    // after a success: text typed since then stays an unsaved draft, and a
    // failed write waits for the next explicit submit/blur instead of looping.
    if (error == null &&
        queued != null &&
        queued != _committed &&
        widget.controller.text == queued) {
      await _commit();
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            AppLanguage.tr(context, widget.label),
            style: theme.typography.medium.copyWith(
              fontSize: 13,
              color: XtColors.textPrimary(context),
            ),
          ),
          const SizedBox(height: 6),
          XtField(
            key: ValueKey(widget.fieldKey),
            controller: widget.controller,
            focusNode: _focus,
            placeholder: AppLanguage.tr(context, widget.hint),
            obscure: widget.obscure,
            onSubmitted: (_) => _commit(),
          ),
        ],
      ),
    );
  }
}

/// SettingsText: 13px secondary body, 15px top margin.
class _SettingsText extends StatelessWidget {
  final String text;
  final Color? color;

  const _SettingsText(this.text, {this.color});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 15),
      child: Text(
        AppLanguage.tr(context, text),
        style: theme.typography.normal.copyWith(
          fontSize: 13,
          color: color ?? XtColors.textSecondary(context),
        ),
      ),
    );
  }
}
