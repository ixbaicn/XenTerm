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
/// quick-command panel), so the bar loads it when it gets a session and calls
/// back for push/clear. Several panes can be mounted at once (tabs, split
/// views) and their fields are all `Offstage`-kept alive, so a push/clear in
/// one bar must refresh the others: every successful write bumps
/// [CommandBar.historyRevision], a process-wide counter each bar listens to.
/// Up/Down walk the history inside the field; the text being typed is kept as
/// a draft and restored when Down passes the newest entry.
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

  /// Bumped after every successful persisted-history write (push or clear).
  ///
  /// The core store is process-wide, so every mounted bar has to re-read it:
  /// panes stay alive in `Offstage` while their tab is hidden, and without a
  /// shared signal bar A could add or clear entries that bar B never sees.
  /// Deliberately never disposed: it lives as long as the process, like the
  /// core store it announces changes for.
  static final ValueNotifier<int> historyRevision = ValueNotifier<int>(0);

  static void _bumpHistoryRevision() {
    historyRevision.value = historyRevision.value + 1;
  }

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

  /// Non-null when the last command was sent but the history write failed; the
  /// bar reports it inline instead of silently dropping it.
  String? _statusError;

  @override
  void initState() {
    super.initState();
    CommandBar.historyRevision.addListener(_onHistoryRevision);
    _reloadHistory();
  }

  @override
  void didUpdateWidget(CommandBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    // A reconnect swaps the session; its persisted history is the same store,
    // but reload so a fresh core (or a test) is picked up exactly once.
    if (!identical(oldWidget.session, widget.session)) {
      _statusError = null;
      _reloadHistory();
    }
  }

  /// Another bar pushed or cleared the shared history: re-read it, keeping the
  /// draft intact and the walk position as close as the new list allows.
  void _onHistoryRevision() {
    if (!mounted) return;
    setState(() => _reloadHistory(preservePosition: true));
  }

  void _reloadHistory({bool preservePosition = false}) {
    final session = widget.session;
    final wasBrowsing = _historyIndex < _history.length;
    final index = _historyIndex;
    _history = session?.commandHistory() ?? const [];
    if (!preservePosition) {
      _historyIndex = _history.length;
      _draft = '';
      return;
    }
    if (wasBrowsing && _history.isNotEmpty) {
      // Stay on the same slot of the (possibly reordered) list; an entry that
      // disappeared under the cursor clamps to the newest remaining one.
      _historyIndex = index.clamp(0, _history.length - 1);
      _setText(_history[_historyIndex]);
      return;
    }
    // The field was holding the draft. Never overwrite what is being typed;
    // after a clear there is nothing left to walk either.
    _historyIndex = _history.length;
  }

  @override
  void dispose() {
    CommandBar.historyRevision.removeListener(_onHistoryRevision);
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
      // The command already reached the shell. A failed history write must not
      // resend it, so only the inline status reports the failure.
      final saved = session.pushCommandHistory(command);
      setState(() {
        // Only a persisted command joins the local list: a failed write means
        // the store never gained it, so recall must not pretend it did.
        if (saved) _remember(command);
        _historyIndex = _history.length;
        _draft = '';
        _statusError = saved
            ? null
            : AppLanguage.tr(
                context,
                'Command sent, but the history could not be saved',
              );
      });
      _controller.clear();
      _draft = '';
      if (saved) CommandBar._bumpHistoryRevision();
    } else {
      setState(() {
        _historyIndex = _history.length;
        _statusError = null;
      });
      _controller.clear();
      _draft = '';
    }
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
      _statusError = null;
    });
    // Tell the other live bars to drop their now-stale copies too.
    CommandBar._bumpHistoryRevision();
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
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Expanded(
                // `Focus` sits above the field so bare Up/Down are consumed
                // here before the text field's own editing shortcuts see them.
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
                onPressed: enabled && _history.isNotEmpty
                    ? _clearHistory
                    : null,
              ),
            ],
          ),
          // A history write failure is reported here, under the field, so it
          // stays visible without resending the command or blocking the pane.
          if (_statusError != null)
            Padding(
              padding: const EdgeInsets.only(left: 24, top: 4),
              child: Row(
                children: [
                  Icon(
                    LucideIcons.circleAlert,
                    size: 12,
                    color: XtColors.dangerText(context),
                  ),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Text(
                      _statusError!,
                      key: const ValueKey('terminal-command-error'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11,
                        color: XtColors.dangerText(context),
                      ),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
