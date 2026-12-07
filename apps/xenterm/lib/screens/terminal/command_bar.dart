/// The command bar under the terminal canvas: one line of shell input plus the
/// persisted command history that Up/Down walk.
///
/// This is the desktop UI's old quick-command bar. Submitting writes
/// `command\r` to the PTY and records the command in the Rust core's persisted
/// history; the line ends in CR (not LF) because that is what a terminal's
/// Enter key sends — the core's `encode_command_bar_input` makes the same
/// choice for the local Windows shell, where LF would insert a newline instead
/// of running the command. Trailing whitespace is trimmed the same way, and an
/// empty bar still sends the bare CR so Enter at an empty prompt reaches the
/// shell.
///
/// History is owned by the core (it survives restarts and is shared with the
/// quick-command panel), so the bar loads it once when it gets a session and
/// only calls back for push/clear. Up/Down walk it inside the field; the text
/// being typed is kept as a draft and restored when Down passes the newest
/// entry.
library;

import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:shadcn_flutter/shadcn_flutter.dart';

import '../../l10n/app_language.dart';
import '../../theme/app_field.dart';
import '../../theme/app_theme.dart';
import '../../widgets/primitives.dart';
import 'terminal_view.dart';

/// A compact command input strip for the bottom of a terminal pane.
///
/// The session is nullable so the strip can stay visible (disabled) while a
/// pane has no session, e.g. after a failed start or in a bridge-less test
/// host. It never touches terminal focus itself: the pane decides where the
/// keyboard goes after [onSent].
class CommandBar extends StatefulWidget {
  /// The live session commands are sent to and history is read from.
  final TerminalSession? session;

  /// Called after a submission was accepted, so the pane can pull the echoed
  /// output immediately and hand the keyboard back to the terminal.
  final VoidCallback? onSent;

  const CommandBar({super.key, this.session, this.onSent});

  @override
  State<CommandBar> createState() => _CommandBarState();
}

class _CommandBarState extends State<CommandBar> {
  /// Mirrors the core's history cap (`push_command_history`), so the local copy
  /// cannot grow past what a reopen would load.
  static const int _maxHistory = 200;

  final TextEditingController _controller = TextEditingController();
  final FocusNode _focus = FocusNode(debugLabel: 'command-bar');

  /// Persisted history, oldest first — the order the core returns it in.
  List<String> _history = const [];

  /// Walk position: `_history.length` means "not browsing", i.e. the field
  /// holds the draft rather than a history entry.
  int _historyIndex = 0;

  /// Text typed but not submitted, restored when Down walks past the newest.
  String _draft = '';

  @override
  void initState() {
    super.initState();
    _reloadHistory();
  }

  @override
  void didUpdateWidget(CommandBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    // A reconnect swaps the session; its persisted history is the same store,
    // but reload so a fresh core (or a test) is picked up exactly once.
    if (!identical(oldWidget.session, widget.session)) _reloadHistory();
  }

  void _reloadHistory() {
    final session = widget.session;
    _history = session?.commandHistory() ?? const [];
    _historyIndex = _history.length;
    _draft = '';
  }

  @override
  void dispose() {
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  /// Submits the field. Keeps the text on a rejected send so the user can retry
  /// instead of silently losing the command.
  void _submit([String? value]) {
    final session = widget.session;
    if (session == null) return;
    final command = (value ?? _controller.text).trimRight();
    if (!session.send(utf8.encode('$command\r'))) return;
    if (command.isNotEmpty) {
      session.pushCommandHistory(command);
      setState(() {
        _remember(command);
        _historyIndex = _history.length;
      });
    } else {
      _historyIndex = _history.length;
    }
    _controller.clear();
    _draft = '';
    widget.onSent?.call();
  }

  /// Records a command locally the way the core does: no duplicates ("last
  /// used" moves to the end) and a bounded size.
  void _remember(String command) {
    final next = [..._history]..removeWhere((entry) => entry == command);
    next.add(command);
    if (next.length > _maxHistory) {
      next.removeRange(0, next.length - _maxHistory);
    }
    _history = next;
  }

  /// Bare arrows only: modified arrows keep their text-editing meaning.
  KeyEventResult _onKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final keyboard = HardwareKeyboard.instance;
    if (keyboard.isAltPressed ||
        keyboard.isControlPressed ||
        keyboard.isMetaPressed ||
        keyboard.isShiftPressed) {
      return KeyEventResult.ignored;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowUp) {
      _historyUp();
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
      _historyDown();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  /// Walks to the previous history entry, saving the draft on the way out.
  void _historyUp() {
    if (_history.isEmpty) return;
    if (_historyIndex >= _history.length) _draft = _controller.text;
    if (_historyIndex > 0) _historyIndex--;
    _setText(_history[_historyIndex]);
  }

  /// Walks forward; past the newest entry the saved draft returns.
  void _historyDown() {
    if (_history.isEmpty || _historyIndex >= _history.length) return;
    _historyIndex++;
    _setText(
      _historyIndex < _history.length ? _history[_historyIndex] : _draft,
    );
  }

  void _setText(String value) {
    _controller.value = TextEditingValue(
      text: value,
      selection: TextSelection.collapsed(offset: value.length),
    );
  }

  /// Keeps the draft current while the field is not showing a history entry.
  void _onChanged(String value) {
    if (_historyIndex >= _history.length) _draft = value;
  }

  void _clearHistory() {
    final session = widget.session;
    if (session == null) return;
    if (!session.clearCommandHistory()) return;
    setState(() {
      _history = const [];
      _historyIndex = 0;
      _draft = '';
    });
  }

  @override
  Widget build(BuildContext context) {
    final enabled = widget.session != null;
    return Container(
      key: const ValueKey('terminal-command-bar'),
      padding: const EdgeInsets.fromLTRB(10, 6, 10, 6),
      decoration: BoxDecoration(
        color: XtColors.surface(context),
        border: Border(top: BorderSide(color: XtColors.hairline(context))),
      ),
      child: Row(
        children: [
          Expanded(
            // `Focus` sits above the field so bare Up/Down are consumed here
            // before the text field's own editing shortcuts see them.
            child: Focus(
              onKeyEvent: _onKeyEvent,
              child: XtField(
                key: const ValueKey('terminal-command-field'),
                controller: _controller,
                focusNode: _focus,
                enabled: enabled,
                height: 32,
                fontSize: 13,
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 5,
                ),
                placeholder: AppLanguage.tr(context, 'Command'),
                leading: Icon(
                  LucideIcons.chevronRight,
                  size: 14,
                  color: XtColors.textTertiary(context),
                ),
                onChanged: _onChanged,
                onSubmitted: _submit,
              ),
            ),
          ),
          const SizedBox(width: 8),
          XtActionButton(
            key: const ValueKey('terminal-command-send'),
            icon: LucideIcons.send,
            label: AppLanguage.tr(context, 'Send'),
            variant: XtActionVariant.primary,
            height: 32,
            iconSize: 13,
            onPressed: enabled ? () => _submit() : null,
          ),
          const SizedBox(width: 4),
          XtIconButton(
            key: const ValueKey('terminal-command-clear-history'),
            icon: LucideIcons.trash2,
            tooltip: AppLanguage.tr(context, 'Clear history'),
            size: 32,
            iconSize: 14,
            onPressed: enabled && _history.isNotEmpty ? _clearHistory : null,
          ),
        ],
      ),
    );
  }
}
