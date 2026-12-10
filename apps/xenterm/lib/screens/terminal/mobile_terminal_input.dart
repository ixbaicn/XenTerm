/// Soft-keyboard input for the terminal on Android and iOS.
///
/// A desktop terminal gets every key as a `HardwareKeyboard` event; a phone
/// keyboard produces text instead (and an IME composition for Chinese/Japanese).
/// This widget owns an almost invisible `TextField` purely as the platform's
/// text-input client, then translates what the IME commits into the bytes a PTY
/// expects:
///
/// * appended characters are sent as UTF-8 (Ctrl sticky converts a letter to its
///   control code, like a hardware Ctrl press);
/// * a shorter value means the user deleted characters — one DEL (0x7F) each;
/// * an active composition is ignored until it commits, so typing pinyin does
///   not send the intermediate latin letters.
library;

import 'dart:convert';

import 'package:flutter/services.dart'
    show SystemChannels, TextInputAction, TextInputType;
import 'package:shadcn_flutter/shadcn_flutter.dart';

import '../../theme/app_theme.dart';

class MobileTerminalInput extends StatefulWidget {
  /// Sends raw bytes to the PTY.
  final ValueChanged<List<int>> onBytes;

  /// Becomes true while the soft keyboard is attached, so the accessory bar can
  /// stay out of the way of hardware-keyboard users.
  final ValueNotifier<bool>? keyboardVisible;

  const MobileTerminalInput({
    super.key,
    required this.onBytes,
    this.keyboardVisible,
  });

  @override
  State<MobileTerminalInput> createState() => MobileTerminalInputState();
}

class MobileTerminalInputState extends State<MobileTerminalInput> {
  /// A zero-width character kept at the front of the field.
  ///
  /// A soft-keyboard Backspace removes the last character of the field; when
  /// the field is empty there is nothing to remove and the IME reports no
  /// change, so a shell could never receive DEL. The sentinel keeps the field
  /// non-empty, and its deletion is the signal for "backspace on empty".
  static const String _sentinel = '\u200b';

  final TextEditingController _controller = TextEditingController(
    text: _sentinel,
  );
  final FocusNode _focus = FocusNode(debugLabel: 'terminal-ime');

  /// The text already sent to the PTY (sentinel excluded).
  String _sent = '';

  /// Set while [_controller] is rewritten programmatically. shadcn's TextField
  /// invokes `onChanged` synchronously from its controller listener, so without
  /// this guard the reset would diff the old baseline against the new field and
  /// send a burst of DELs that the user never typed.
  bool _resetting = false;

  bool _ctrl = false;

  bool get ctrl => _ctrl;

  set ctrl(bool value) {
    if (_ctrl == value) return;
    setState(() => _ctrl = value);
  }

  /// Opens the soft keyboard (terminal tap on mobile).
  void show() {
    if (!_focus.hasFocus) _focus.requestFocus();
    _controller.selection = TextSelection.collapsed(
      offset: _controller.text.length,
    );
    SystemChannels.textInput.invokeMethod<void>('TextInput.show');
  }

  void hide() {
    SystemChannels.textInput.invokeMethod<void>('TextInput.hide');
    _focus.unfocus();
  }

  @override
  void initState() {
    super.initState();
    _focus.addListener(_onFocusChanged);
  }

  void _onFocusChanged() {
    widget.keyboardVisible?.value = _focus.hasFocus;
  }

  @override
  void dispose() {
    _focus.removeListener(_onFocusChanged);
    _focus.dispose();
    _controller.dispose();
    super.dispose();
  }

  void _onChanged(String value) {
    if (_resetting) return;
    final editing = _controller.value;
    // Mid-composition text is not a committed keystroke yet: sending pinyin
    // letters before the candidate is picked would reach the shell as garbage.
    // The baseline stays at what was last committed, so the commit is diffed
    // against it once composition ends.
    if (editing.composing.isValid && !editing.composing.isCollapsed) {
      return;
    }

    var buffer = value.replaceAll(_sentinel, '');
    // Backspace with an empty buffer deletes the sentinel: that is the IME's
    // only observable signal for "delete one character past the buffer".
    if (!value.contains(_sentinel)) {
      _restoreSentinel();
      widget.onBytes(const [0x7f]);
      return;
    }

    final sentRunes = _sent.runes.toList(growable: false);
    final bufferRunes = buffer.runes.toList(growable: false);
    var common = 0;
    while (common < sentRunes.length &&
        common < bufferRunes.length &&
        sentRunes[common] == bufferRunes[common]) {
      common++;
    }
    // Count grapheme deletions in code points, not UTF-16 units: deleting one
    // emoji (two code units) is still one Backspace for the terminal.
    final deleted = sentRunes.length - common;
    if (deleted > 0) {
      widget.onBytes(List<int>.filled(deleted, 0x7f));
    }
    for (var index = common; index < bufferRunes.length; index++) {
      widget.onBytes(_encodeRune(bufferRunes[index], _ctrl));
    }
    _sent = buffer;

    // Keep the buffer bounded; the sentinel and the baseline start over.
    if (value.length > 4096) {
      _restoreSentinel();
    }
  }

  /// Rewrites the field to just the sentinel without emitting bytes.
  ///
  /// The baseline is cleared *before* the controller write, and [_resetting]
  /// suppresses the synchronous `onChanged` that shadcn's TextField fires from
  /// its controller listener.
  void _restoreSentinel() {
    _sent = '';
    _resetting = true;
    _controller.value = const TextEditingValue(
      text: _sentinel,
      selection: TextSelection.collapsed(offset: 1),
    );
    _resetting = false;
  }

  /// Turns a typed character into the bytes a PTY expects.
  ///
  /// Ctrl+letter is the classic `& 0x1f` control code; Ctrl+@ is NUL and
  /// Ctrl+? is DEL, matching the hardware-keyboard encoding in the terminal
  /// view (both are the two cases `& 0x1f` gets wrong).
  static List<int> _encodeRune(int rune, bool ctrl) {
    if (ctrl) {
      if (rune == 0x40) return const [0x00]; // Ctrl+@
      if (rune == 0x3f) return const [0x7f]; // Ctrl+?
      if (rune == 0x20) return const [0x00]; // Ctrl+Space
      if ((rune >= 0x41 && rune <= 0x5f) || (rune >= 0x61 && rune <= 0x7a)) {
        return [rune & 0x1f];
      }
    }
    if (rune == 0x0d || rune == 0x0a) return [13];
    return utf8.encode(String.fromCharCode(rune));
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 1,
      height: 1,
      child: Opacity(
        opacity: 0.01,
        child: TextField(
          key: const ValueKey('terminal-ime-field'),
          controller: _controller,
          focusNode: _focus,
          keyboardType: TextInputType.text,
          textInputAction: TextInputAction.done,
          autocorrect: false,
          enableSuggestions: false,
          enableIMEPersonalizedLearning: false,
          onChanged: _onChanged,
          onSubmitted: (_) => widget.onBytes(const [13]),
          style: const TextStyle(fontSize: 1),
        ),
      ),
    );
  }
}

/// The touch key bar above the soft keyboard: the keys a phone keyboard does
/// not have but a shell needs.
class MobileKeyBar extends StatefulWidget {
  final ValueChanged<List<int>> onBytes;

  /// Called when Ctrl toggles so the IME can apply it to the next typed letter.
  final ValueChanged<bool>? onCtrlChanged;
  final bool ctrl;

  const MobileKeyBar({
    super.key,
    required this.onBytes,
    this.onCtrlChanged,
    this.ctrl = false,
  });

  @override
  State<MobileKeyBar> createState() => _MobileKeyBarState();
}

class _MobileKeyBarState extends State<MobileKeyBar> {
  Widget _key(
    String label,
    List<int> bytes, {
    Key? key,
    bool primary = false,
    VoidCallback? onTap,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2),
      child: GestureDetector(
        key: key,
        behavior: HitTestBehavior.opaque,
        onTap: onTap ?? () => widget.onBytes(bytes),
        child: Container(
          height: 36,
          constraints: const BoxConstraints(minWidth: 44),
          padding: const EdgeInsets.symmetric(horizontal: 8),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: primary
                ? XtColors.selected(context)
                : XtColors.surface(context),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: XtColors.hairline(context)),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 12.5,
              color: XtColors.textPrimary(context),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      color: XtColors.chrome(context),
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            _key('Esc', const [27], key: const ValueKey('mobile-key-esc')),
            _key('Tab', const [9], key: const ValueKey('mobile-key-tab')),
            _key(
              'Ctrl',
              const [],
              key: const ValueKey('mobile-key-ctrl'),
              primary: widget.ctrl,
              onTap: () => widget.onCtrlChanged?.call(!widget.ctrl),
            ),
            _key('Alt', const [27], key: const ValueKey('mobile-key-alt')),
            _key('←', const [
              27,
              91,
              68,
            ], key: const ValueKey('mobile-key-left')),
            _key('↑', const [27, 91, 65], key: const ValueKey('mobile-key-up')),
            _key('↓', const [
              27,
              91,
              66,
            ], key: const ValueKey('mobile-key-down')),
            _key('→', const [
              27,
              91,
              67,
            ], key: const ValueKey('mobile-key-right')),
            _key('Home', const [
              27,
              91,
              72,
            ], key: const ValueKey('mobile-key-home')),
            _key('End', const [
              27,
              91,
              70,
            ], key: const ValueKey('mobile-key-end')),
            _key('PgUp', const [
              27,
              91,
              53,
              126,
            ], key: const ValueKey('mobile-key-pgup')),
            _key('PgDn', const [
              27,
              91,
              54,
              126,
            ], key: const ValueKey('mobile-key-pgdn')),
            _key('^C', const [3], key: const ValueKey('mobile-key-ctrl-c')),
            _key(
              '⌄',
              const [],
              key: const ValueKey('mobile-key-hide'),
              onTap: () =>
                  SystemChannels.textInput.invokeMethod<void>('TextInput.hide'),
            ),
          ],
        ),
      ),
    );
  }
}
