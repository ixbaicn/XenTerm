import 'package:flutter_test/flutter_test.dart';
import 'package:shadcn_flutter/shadcn_flutter.dart';
import 'package:xenterm_app/screens/terminal/mobile_terminal_input.dart';
import 'package:xenterm_app/theme/app_theme.dart';

Widget _app(Widget child) => ShadcnApp(
  theme: ThemeData(colorScheme: xtDarkScheme()),
  home: Scaffold(child: Center(child: child)),
);

void main() {
  testWidgets('committed IME text is sent as UTF-8 bytes', (tester) async {
    final sent = <List<int>>[];
    final key = GlobalKey<MobileTerminalInputState>();
    await tester.pumpWidget(
      _app(MobileTerminalInput(key: key, onBytes: sent.add)),
    );

    await tester.enterText(
      find.byKey(const ValueKey('terminal-ime-field')),
      'ls',
    );
    await tester.pump();

    expect(sent, [
      [0x6c],
      [0x73],
    ]);
    // The field keeps the typed text as an input buffer (so Backspace has
    // something to delete); the terminal paints the visible echo.
    final field = tester.widget<TextField>(
      find.byKey(const ValueKey('terminal-ime-field')),
    );
    expect(field.controller?.text, 'ls');
  });

  testWidgets('deleting characters sends DEL for each one', (tester) async {
    final sent = <List<int>>[];
    final key = GlobalKey<MobileTerminalInputState>();
    await tester.pumpWidget(
      _app(MobileTerminalInput(key: key, onBytes: sent.add)),
    );
    final field = find.byKey(const ValueKey('terminal-ime-field'));

    await tester.enterText(field, 'ab');
    await tester.pump();
    sent.clear();

    await tester.enterText(field, 'a');
    await tester.pump();
    expect(sent, [
      const [0x7f],
    ]);
  });

  testWidgets('sticky Ctrl turns a letter into its control code', (
    tester,
  ) async {
    final sent = <List<int>>[];
    final key = GlobalKey<MobileTerminalInputState>();
    await tester.pumpWidget(
      _app(MobileTerminalInput(key: key, onBytes: sent.add)),
    );
    key.currentState!.ctrl = true;

    await tester.enterText(
      find.byKey(const ValueKey('terminal-ime-field')),
      'c',
    );
    await tester.pump();

    expect(sent, [
      [0x03],
    ]);
  });

  testWidgets('the key bar sends the keys a phone keyboard lacks', (
    tester,
  ) async {
    final sent = <List<int>>[];
    bool? ctrl;
    await tester.pumpWidget(
      _app(
        MobileKeyBar(onBytes: sent.add, onCtrlChanged: (value) => ctrl = value),
      ),
    );

    await tester.tap(find.byKey(const ValueKey('mobile-key-esc')));
    await tester.tap(find.byKey(const ValueKey('mobile-key-tab')));
    await tester.tap(find.byKey(const ValueKey('mobile-key-up')));
    await tester.tap(find.byKey(const ValueKey('mobile-key-ctrl-c')));
    await tester.tap(find.byKey(const ValueKey('mobile-key-ctrl')));
    await tester.pump();

    expect(sent, [
      [27],
      [9],
      [27, 91, 65],
      [3],
    ]);
    expect(ctrl, isTrue);
  });
}
