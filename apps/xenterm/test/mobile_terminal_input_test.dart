import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shadcn_flutter/shadcn_flutter.dart';
import 'package:xenterm_app/screens/terminal/mobile_terminal_input.dart';
import 'package:xenterm_app/theme/app_theme.dart';

Widget _app(Widget child) => ShadcnApp(
  theme: ThemeData(colorScheme: xtDarkScheme()),
  home: Scaffold(child: Center(child: child)),
);

const _sentinel = '\u200b';

void main() {
  testWidgets('committed IME text is sent as UTF-8 bytes', (tester) async {
    final sent = <List<int>>[];
    await tester.pumpWidget(
      _app(MobileTerminalInput(onBytes: sent.add)),
    );

    await tester.enterText(
      find.byKey(const ValueKey('terminal-ime-field')),
      '${_sentinel}ls',
    );
    await tester.pump();

    expect(sent, [
      [0x6c],
      [0x73],
    ]);
    // The field keeps the typed text (plus the zero-width sentinel) as the
    // input buffer so Backspace has something to delete.
    final field = tester.widget<TextField>(
      find.byKey(const ValueKey('terminal-ime-field')),
    );
    expect(field.controller?.text, '${_sentinel}ls');
  });

  testWidgets('deleting a committed character sends one DEL', (tester) async {
    final sent = <List<int>>[];
    await tester.pumpWidget(
      _app(MobileTerminalInput(onBytes: sent.add)),
    );
    final field = find.byKey(const ValueKey('terminal-ime-field'));

    await tester.enterText(field, '${_sentinel}ab');
    await tester.pump();
    sent.clear();

    await tester.enterText(field, '${_sentinel}a');
    await tester.pump();
    expect(sent, [const [0x7f]]);
  });

  testWidgets('Backspace with an empty buffer still sends DEL', (tester) async {
    final sent = <List<int>>[];
    await tester.pumpWidget(
      _app(MobileTerminalInput(onBytes: sent.add)),
    );
    final field = find.byKey(const ValueKey('terminal-ime-field'));

    // An empty IME value means the sentinel itself was deleted by Backspace.
    await tester.enterText(field, '');
    await tester.pump();

    expect(sent, [const [0x7f]]);
    final widget = tester.widget<TextField>(
      find.byKey(const ValueKey('terminal-ime-field')),
    );
    // The sentinel is restored so the next Backspace is observable again.
    expect(widget.controller?.text, _sentinel);
  });

  testWidgets('deleting one supplementary character sends one DEL', (
    tester,
  ) async {
    final sent = <List<int>>[];
    await tester.pumpWidget(
      _app(MobileTerminalInput(onBytes: sent.add)),
    );
    final field = find.byKey(const ValueKey('terminal-ime-field'));

    await tester.enterText(field, '${_sentinel}a😀');
    await tester.pump();
    sent.clear();

    // 😀 is two UTF-16 code units but one code point: one Backspace.
    await tester.enterText(field, '${_sentinel}a');
    await tester.pump();
    expect(sent, [const [0x7f]]);
  });

  testWidgets('sticky Ctrl turns a letter into its control code', (tester) async {
    final sent = <List<int>>[];
    final key = GlobalKey<MobileTerminalInputState>();
    await tester.pumpWidget(
      _app(MobileTerminalInput(key: key, onBytes: sent.add)),
    );
    key.currentState!.ctrl = true;

    await tester.enterText(
      find.byKey(const ValueKey('terminal-ime-field')),
      '${_sentinel}c',
    );
    await tester.pump();

    expect(sent, [
      [0x03],
    ]);
  });

  testWidgets('Ctrl+@ is NUL and Ctrl+? is DEL', (tester) async {
    final sent = <List<int>>[];
    final key = GlobalKey<MobileTerminalInputState>();
    await tester.pumpWidget(
      _app(MobileTerminalInput(key: key, onBytes: sent.add)),
    );
    key.currentState!.ctrl = true;
    final field = find.byKey(const ValueKey('terminal-ime-field'));

    await tester.enterText(field, '$_sentinel' '@');
    await tester.pump();
    await tester.enterText(field, '$_sentinel' '?');
    await tester.pump();

    // Deleting '@' before sending '?' is one DEL; then Ctrl+? is DEL too.
    expect(sent.first, const [0x00]);
    expect(sent.last, const [0x7f]);
  });

  testWidgets('the key bar sends the keys a phone keyboard lacks', (
    tester,
  ) async {
    final sent = <List<int>>[];
    bool? ctrl;
    await tester.pumpWidget(
      _app(
        MobileKeyBar(
          onBytes: sent.add,
          onCtrlChanged: (value) => ctrl = value,
        ),
      ),
    );

    for (final key in const [
      'mobile-key-esc',
      'mobile-key-tab',
      'mobile-key-up',
      'mobile-key-pgup',
      'mobile-key-pgdn',
      'mobile-key-ctrl-c',
      'mobile-key-ctrl',
    ]) {
      final finder = find.byKey(ValueKey(key));
      await tester.ensureVisible(finder);
      await tester.tap(finder);
      await tester.pump();
    }
    await tester.pump();

    expect(sent, [
      [27],
      [9],
      [27, 91, 65],
      [27, 91, 53, 126],
      [27, 91, 54, 126],
      [3],
    ]);
    expect(ctrl, isTrue);
  });

  testWidgets('trimming the input buffer does not send DELs', (tester) async {
    final sent = <List<int>>[];
    await tester.pumpWidget(
      _app(MobileTerminalInput(onBytes: sent.add)),
    );
    final field = find.byKey(const ValueKey('terminal-ime-field'));

    // Cross the internal 4096-character trim boundary in one IME update.
    final padding = 'x' * 4096;
    await tester.enterText(field, '$_sentinel$padding');
    await tester.pump();
    // The typed characters are sent; the local trim itself is silent.
    expect(sent.where((bytes) => bytes.length == 1 && bytes[0] == 0x7f), isEmpty);
    sent.clear();

    // The field was reset to the sentinel, so the next character is appended
    // to an empty buffer and must not be diffed into a DEL burst.
    await tester.enterText(field, '${_sentinel}a');
    await tester.pump();
    expect(sent, [
      [0x61],
    ]);
  });

  testWidgets('an IME composition is only sent after it commits', (
    tester,
  ) async {
    final sent = <List<int>>[];
    await tester.pumpWidget(
      _app(MobileTerminalInput(onBytes: sent.add)),
    );
    await tester.showKeyboard(
      find.byKey(const ValueKey('terminal-ime-field')),
    );
    await tester.pump();

    // Pinyin in progress: the field shows it, but nothing reaches the PTY.
    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: '${_sentinel}nihao',
        selection: TextSelection.collapsed(offset: 6),
        composing: TextRange(start: 1, end: 6),
      ),
    );
    await tester.pump();
    expect(sent, isEmpty);

    // Candidate picked: the committed characters are sent as UTF-8.
    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: '$_sentinel' '你好',
        selection: TextSelection.collapsed(offset: 3),
      ),
    );
    await tester.pump();
    expect(sent, [
      utf8.encode('你'),
      utf8.encode('好'),
    ]);
  });
}
