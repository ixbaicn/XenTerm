/// The blocking connect-time prompt (host key / credentials / MFA) shared by
/// the terminal and the SFTP panel. The answer goes back through the bridge to
/// the paused auth flow.
library;

import 'package:file_selector/file_selector.dart';
import 'package:shadcn_flutter/shadcn_flutter.dart';

import '../../l10n/app_language.dart';
import '../../theme/app_field.dart';
import '../../theme/app_theme.dart';
import '../../widgets/primitives.dart';

class ConnectionPromptBanner extends StatefulWidget {
  final Map<String, dynamic> prompt;
  final void Function(
    bool accept, {
    String? username,
    String? password,
    String? text,
  })
  onAnswer;

  /// File selection for a remote `rz` upload; absent means the caller cannot
  /// answer file prompts (the transfer is then cancelled).
  ///
  /// The prompt id is captured before the picker opens and passed explicitly:
  /// the snapshot (and with it the prompt) can change while the native dialog
  /// is up, and the answer must still target the prompt that opened it. An
  /// empty list cancels the transfer.
  final void Function(int promptId, List<String> files)? onAnswerFiles;

  const ConnectionPromptBanner({
    super.key,
    required this.prompt,
    required this.onAnswer,
    this.onAnswerFiles,
  });

  @override
  State<ConnectionPromptBanner> createState() => ConnectionPromptBannerState();
}

class ConnectionPromptBannerState extends State<ConnectionPromptBanner> {
  late final TextEditingController _user = TextEditingController(
    text: '${widget.prompt['user'] ?? ''}',
  );
  final TextEditingController _password = TextEditingController();
  final TextEditingController _text = TextEditingController();

  @override
  void dispose() {
    _user.dispose();
    _password.dispose();
    _text.dispose();
    super.dispose();
  }

  /// The id of the prompt this banner currently shows.
  int get _promptId => (widget.prompt['id'] as num?)?.toInt() ?? 0;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final kind = widget.prompt['kind'] as String?;
    final fields = <Widget>[];
    if (kind == 'zmodem_files') {
      fields.add(
        Text(
          AppLanguage.tr(
            context,
            'The remote asked to upload files through rz. Choose the local files to send.',
          ),
          style: theme.typography.medium.copyWith(
            fontSize: 13,
            color: XtColors.textPrimary(context),
          ),
        ),
      );
    } else if (kind == 'zmodem_receive') {
      fields.add(
        Text(
          AppLanguage.tr(
            context,
            'Remote wants to send {name} ({size}) via sz',
            {
              'name': '${widget.prompt['name'] ?? ''}',
              'size': _formatSize(widget.prompt['size']),
            },
          ),
          style: theme.typography.medium.copyWith(
            fontSize: 13,
            color: XtColors.textPrimary(context),
          ),
        ),
      );
    } else if (kind == 'host_key') {
      fields.add(
        Text(
          widget.prompt['changed'] == true
              ? AppLanguage.tr(
                  context,
                  'Host key CHANGED for {host}:{port} — possible MITM.',
                  {
                    'host': '${widget.prompt['host']}',
                    'port': '${widget.prompt['port']}',
                  },
                )
              : AppLanguage.tr(context, 'Unknown host key for {host}:{port}', {
                  'host': '${widget.prompt['host']}',
                  'port': '${widget.prompt['port']}',
                }),
          style: theme.typography.medium.copyWith(
            fontSize: 13,
            color: XtColors.textPrimary(context),
          ),
        ),
      );
      fields.add(
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Text(
            '${widget.prompt['key_type']}  ${widget.prompt['fingerprint']}',
            style: theme.typography.normal.copyWith(
              fontSize: 12,
              color: XtColors.textSecondary(context),
            ),
          ),
        ),
      );
    } else if (kind == 'credential') {
      final needUser = widget.prompt['need_user'] == true;
      if (needUser) {
        fields.add(_promptField(_user, AppLanguage.tr(context, 'Username')));
      }
      if (widget.prompt['need_password'] == true) {
        fields.add(
          _promptField(
            _password,
            AppLanguage.tr(context, 'Password'),
            obscure: true,
          ),
        );
      }
    } else {
      fields.add(
        Text(
          '${widget.prompt['prompt'] ?? AppLanguage.tr(context, 'Verification code')}',
          style: theme.typography.medium.copyWith(
            fontSize: 13,
            color: XtColors.textPrimary(context),
          ),
        ),
      );
      fields.add(
        _promptField(
          _text,
          AppLanguage.tr(context, 'Code'),
          obscure: widget.prompt['echo'] == false,
        ),
      );
    }

    return XtCard(
      padding: const EdgeInsets.all(12),
      radius: XtRadius.field,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ...fields,
          const SizedBox(height: 10),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              XtActionButton(
                label: AppLanguage.tr(context, 'Cancel'),
                onPressed: () => widget.onAnswer(false),
              ),
              const SizedBox(width: 8),
              if (kind == 'zmodem_files')
                XtActionButton(
                  label: AppLanguage.tr(context, 'Choose files…'),
                  variant: XtActionVariant.primary,
                  onPressed: () async {
                    // The native picker is asynchronous and the core may replace
                    // the prompt while it is open; remember which prompt opened
                    // it and answer that id instead of whatever is current when
                    // the dialog closes.
                    final promptId = _promptId;
                    final picked = await openFiles(
                      confirmButtonText: AppLanguage.tr(context, 'Send'),
                    );
                    if (!mounted) return;
                    if (picked.isEmpty) {
                      _cancelFileSelection(promptId);
                      return;
                    }
                    widget.onAnswerFiles?.call(promptId, [
                      for (final file in picked) file.path,
                    ]);
                  },
                )
              else if (kind == 'zmodem_receive')
                XtActionButton(
                  label: AppLanguage.tr(context, 'Accept'),
                  variant: XtActionVariant.primary,
                  onPressed: () => widget.onAnswer(true),
                )
              else
                XtActionButton(
                  label: AppLanguage.tr(
                    context,
                    kind == 'host_key' ? 'Trust' : 'Continue',
                  ),
                  variant: XtActionVariant.primary,
                  onPressed: () => widget.onAnswer(
                    true,
                    username: _user.text,
                    password: _password.text,
                    text: _text.text,
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _promptField(
    TextEditingController controller,
    String hint, {
    bool obscure = false,
  }) {
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: XtField(
        controller: controller,
        obscure: obscure,
        placeholder: hint,
      ),
    );
  }

  /// Cancels the file prompt [promptId].
  ///
  /// The terminal passes an empty list, which the core reads as "user
  /// cancelled" and closes the prompt with. The SFTP panel has no file
  /// callback, so it falls back to the shared answer path.
  void _cancelFileSelection(int promptId) {
    final onAnswerFiles = widget.onAnswerFiles;
    if (onAnswerFiles != null) {
      onAnswerFiles(promptId, const <String>[]);
    } else {
      widget.onAnswer(false);
    }
  }
}

/// Human-readable byte count for the `zmodem_receive` prompt banner.
String _formatSize(Object? raw) {
  final bytes = raw is num ? raw.toInt() : int.tryParse('$raw') ?? 0;
  if (bytes < 1024) return '$bytes B';
  const units = ['KB', 'MB', 'GB', 'TB'];
  var value = bytes / 1024;
  var unit = 0;
  while (value >= 1024 && unit < units.length - 1) {
    value /= 1024;
    unit++;
  }
  final text = value >= 10
      ? value.toStringAsFixed(0)
      : value.toStringAsFixed(1);
  return '$text ${units[unit]}';
}
