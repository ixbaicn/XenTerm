/// Shared, observable core settings for the Flutter shell.
///
/// `CoreSettings` is the Rust core's persisted configuration; the terminal
/// renderer and Settings screen both read this controller, so a change made in
/// Settings immediately re-renders open terminals and is written to
/// `sessions.db`.
library;

import 'package:flutter/foundation.dart';

import '../bridge/native_bridge.dart';

class CoreSettingsController extends ChangeNotifier {
  /// [loadSettings] / [saveSettings] are seams for tests and alternate hosts;
  /// production leaves them at the bridge-backed defaults.
  CoreSettingsController({
    Future<CoreSettings> Function()? loadSettings,
    Future<CoreWriteResult> Function(Map<String, dynamic> values)? saveSettings,
  }) : _loadSettings = loadSettings ?? loadSettingsFromCore,
       _saveSettings = saveSettings ?? saveSettingsToCore;

  final Future<CoreSettings> Function() _loadSettings;
  final Future<CoreWriteResult> Function(Map<String, dynamic> values)
  _saveSettings;

  CoreSettings settings = const CoreSettings();
  bool loaded = false;
  String? error;

  Future<void> load() async {
    try {
      settings = await _loadSettings();
      loaded = true;
      error = null;
    } catch (failure) {
      // The bridge is absent in widget tests and on unsupported hosts; the
      // in-memory defaults still drive the UI.
      error = failure is NativeBridgeError ? failure.message : '$failure';
    }
    notifyListeners();
  }

  /// Applies [values] optimistically and persists them. Returns an error text
  /// when the core rejected the write; the previous values are restored then.
  Future<String?> update(Map<String, dynamic> values) async {
    final previous = settings;
    settings = _merge(previous, values);
    loaded = true;
    notifyListeners();
    try {
      final result = await _saveSettings(values);
      if (!result.ok) {
        settings = previous;
        notifyListeners();
        return result.error ?? 'Could not save the setting';
      }
    } catch (failure) {
      settings = previous;
      notifyListeners();
      return '$failure';
    }
    // The core projects *effective* MCP permissions: in Full mode it reports
    // commands/transfers/saved credentials as granted even though the stored
    // restricted gates are unchanged. Switching back to Restricted therefore
    // has to re-read those gates, or the UI keeps the Full-mode `true` bits.
    // Only a mode change needs this, so it cannot loop with the listener.
    final mode = values['mcp_access_mode'];
    if (mode is String && mode != previous.mcpAccessMode) {
      await _reloadEffective();
    }
    return null;
  }

  /// Best-effort re-read of the core projection after a save. A failed read
  /// leaves the optimistic values in place: the write itself already succeeded.
  Future<void> _reloadEffective() async {
    try {
      settings = await _loadSettings();
      loaded = true;
      error = null;
    } catch (_) {
      // Keep what _merge produced; the next load/poll will catch up.
    }
    notifyListeners();
  }

  static CoreSettings _merge(
    CoreSettings current,
    Map<String, dynamic> values,
  ) {
    return CoreSettings(
      sessionLogs: values['session_logs'] as bool? ?? current.sessionLogs,
      cursorStyle: values['cursor_style'] as String? ?? current.cursorStyle,
      lineSpacing:
          (values['line_spacing'] as num?)?.toDouble() ?? current.lineSpacing,
      padding: values['padding'] as bool? ?? current.padding,
      bold: values['bold'] as bool? ?? current.bold,
      sftpFollowCd:
          values['sftp_follow_cd'] as bool? ?? current.sftpFollowCd,
      downloadDir: values['download_dir'] as String? ?? current.downloadDir,
      mouseTracking:
          values['mouse_tracking'] as bool? ?? current.mouseTracking,
      downloadAlwaysAsk:
          values['download_always_ask'] as bool? ?? current.downloadAlwaysAsk,
      mcpEnabled: values['mcp_enabled'] as bool? ?? current.mcpEnabled,
      mcpAccessMode:
          values['mcp_access_mode'] as String? ?? current.mcpAccessMode,
      mcpUseSavedCredentials:
          values['mcp_use_saved_credentials'] as bool? ??
              current.mcpUseSavedCredentials,
      mcpAllowCommands:
          values['mcp_allow_commands'] as bool? ?? current.mcpAllowCommands,
      mcpAllowFileTransfers:
          values['mcp_allow_file_transfers'] as bool? ??
              current.mcpAllowFileTransfers,
      mcpExecutionLogEnabled:
          values['mcp_execution_log_enabled'] as bool? ??
              current.mcpExecutionLogEnabled,
      mcpExecutionLogRetentionDays:
          ((values['mcp_execution_log_retention_days'] as num?)?.toInt() ??
                  current.mcpExecutionLogRetentionDays)
              // The core clamps the log retention to 1..=365; mirror it locally
              // so the stepper never shows a value the core would not store.
              .clamp(1, 365),
      hideCmdBar: values['hide_cmd_bar'] as bool? ?? current.hideCmdBar,
      updateCheckEnabled:
          values['update_check_enabled'] as bool? ?? current.updateCheckEnabled,
      webdavEnabled:
          values['webdav_enabled'] as bool? ?? current.webdavEnabled,
      webdavUrl: values['webdav_url'] as String? ?? current.webdavUrl,
      webdavUsername:
          values['webdav_username'] as String? ?? current.webdavUsername,
      webdavRemotePath:
          values['webdav_remote_path'] as String? ?? current.webdavRemotePath,
      webdavAcceptInvalidCerts:
          values['webdav_accept_invalid_certs'] as bool? ??
              current.webdavAcceptInvalidCerts,
      webdavHasPassword:
          values['webdav_has_password'] as bool? ?? current.webdavHasPassword,
    );
  }
}
