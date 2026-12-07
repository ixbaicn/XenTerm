import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shadcn_flutter/shadcn_flutter.dart';
import 'package:xenterm_app/bridge/native_bridge.dart';
import 'package:xenterm_app/data/hosts.dart';
import 'package:xenterm_app/screens/terminal/command_bar.dart';
import 'package:xenterm_app/screens/terminal/terminal_view.dart';
import 'package:xenterm_app/terminal/core_settings.dart';
import 'package:xenterm_app/theme/app_fonts.dart';
import 'package:xenterm_app/theme/app_theme.dart';

/// Records command-bar traffic so the bar can be driven without the FFI bridge.
class _FakeCommandSession implements TerminalSession {
  _FakeCommandSession({List<String> history = const []})
    : _history = [...history];

  /// Every byte buffer the bar asked the session to send.
  final List<List<int>> sent = [];

  /// Commands the bar pushed into the persisted history.
  final List<String> pushed = [];

  int historyLoads = 0;
  int clearCalls = 0;
  bool sendResult = true;
  List<String> _history;

  @override
  List<String> commandHistory() {
    historyLoads++;
    return List<String>.of(_history);
  }

  @override
  bool pushCommandHistory(String command) {
    pushed.add(command);
    _history = [..._history.where((entry) => entry != command), command];
    return true;
  }

  @override
  bool clearCommandHistory() {
    clearCalls++;
    _history = const [];
    return true;
  }

  @override
  bool send(List<int> bytes) {
    sent.add(List<int>.of(bytes));
    return sendResult;
  }

  @override
  bool paste(String text) => true;

  @override
  int get version => 1;

  @override
  int get gridVersion => 1;

  @override
  Map<String, dynamic>? snapshot() => null;

  @override
  bool sendMouse({
    required String kind,
    int button = -1,
    required int col,
    required int row,
  }) => true;

  @override
  bool resize(int cols, int rows) => true;

  @override
  bool answerPrompt(
    int promptId, {
    required bool accept,
    String? username,
    String? password,
    String? text,
  }) => true;

  @override
  bool answerTransferFiles(int promptId, List<String> files) => true;

  @override
  void close() {}
}

const _fieldKey = ValueKey('terminal-command-field');
const _historyKey = ValueKey('terminal-command-clear-history');

Widget _bar(TerminalSession session) => ShadcnApp(
  theme: ThemeData(colorScheme: xtDarkScheme()),
  home: Scaffold(
    child: Column(
      children: [
        const Spacer(),
        CommandBar(session: session),
      ],
    ),
  ),
);

const _hostModel = Host(id: 'cmdbar-test', label: 'Cmd', address: 'localhost');

Widget _pane({
  required TerminalSession session,
  required AppFonts fonts,
  required CoreSettingsController settings,
}) => ShadcnApp(
  theme: ThemeData(colorScheme: xtDarkScheme()),
  home: Scaffold(
    child: SizedBox(
      width: 900,
      height: 600,
      child: TerminalView(
        host: _hostModel,
        fonts: fonts,
        settings: settings,
        sessionStarter: () => session,
      ),
    ),
  ),
);

/// The field's live text. [EditableText] is what actually holds it, so this
/// reads the same source the user sees.
String _text(WidgetTester tester) => tester
    .widget<EditableText>(
      find.descendant(
        of: find.byKey(_fieldKey),
        matching: find.byType(EditableText),
      ),
    )
    .controller
    .text;

Future<void> _submit(WidgetTester tester, String command) async {
  await tester.enterText(find.byKey(_fieldKey), command);
  await tester.testTextInput.receiveAction(TextInputAction.done);
  await tester.pump();
}

void main() {
  testWidgets('Enter sends CR-terminated bytes, pushes history and clears', (
    tester,
  ) async {
    final session = _FakeCommandSession();
    await tester.pumpWidget(_bar(session));
    await tester.pump();
    expect(
      session.historyLoads,
      1,
      reason: 'persisted history loads once when the bar mounts',
    );

    await _submit(tester, 'cmd');

    expect(session.sent, hasLength(1));
    expect(
      session.sent.single,
      utf8.encode('cmd\r'),
      reason: 'Enter is CR, the byte the core command bar encodes',
    );
    expect(session.pushed, ['cmd'], reason: 'the command is persisted');
    expect(_text(tester), isEmpty, reason: 'the field clears after a send');
  });

  testWidgets('Up recalls history and Down walks back to the draft', (
    tester,
  ) async {
    final session = _FakeCommandSession(history: ['ls', 'pwd']);
    await tester.pumpWidget(_bar(session));
    await tester.pump();

    await tester.enterText(find.byKey(_fieldKey), 'draft');
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pump();
    expect(_text(tester), 'pwd', reason: 'newest history entry first');

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pump();
    expect(_text(tester), 'ls', reason: 'older entries follow');

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    expect(_text(tester), 'pwd');

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    expect(_text(tester), 'draft', reason: 'the unsubmitted draft comes back');
  });

  testWidgets('clearing history calls the backend and forgets recall', (
    tester,
  ) async {
    final session = _FakeCommandSession(history: ['ls']);
    await tester.pumpWidget(_bar(session));
    await tester.pump();

    await tester.tap(find.byKey(_historyKey));
    await tester.pump();
    expect(session.clearCalls, 1);

    await tester.enterText(find.byKey(_fieldKey), 'draft');
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pump();
    expect(
      _text(tester),
      'draft',
      reason: 'an emptied history has nothing to recall',
    );
  });

  testWidgets('a submit records the trimmed command, not the raw field text', (
    tester,
  ) async {
    final session = _FakeCommandSession();
    await tester.pumpWidget(_bar(session));
    await tester.pump();

    await _submit(tester, 'git status   ');

    expect(session.sent.single, utf8.encode('git status\r'));
    expect(session.pushed, ['git status']);
  });

  testWidgets('the pane shows the bar by default and hides it via hideCmdBar', (
    tester,
  ) async {
    final session = _FakeCommandSession();
    final fonts = AppFonts();
    addTearDown(fonts.dispose);
    final settings = CoreSettingsController()
      ..settings = const CoreSettings()
      ..loaded = true;
    addTearDown(settings.dispose);

    await tester.pumpWidget(
      _pane(session: session, fonts: fonts, settings: settings),
    );
    await tester.pump(const Duration(milliseconds: 20));
    expect(
      find.byKey(const ValueKey('terminal-command-bar')),
      findsOneWidget,
      reason: 'CoreSettings.hideCmdBar defaults to false',
    );
    expect(session.historyLoads, 1);

    // The Settings screen only flips the controller value; the open pane must
    // follow its listener.
    settings.settings = const CoreSettings(hideCmdBar: true);
    settings.notifyListeners();
    await tester.pump();
    expect(find.byKey(const ValueKey('terminal-command-bar')), findsNothing);

    settings.settings = const CoreSettings();
    settings.notifyListeners();
    await tester.pump();
    expect(find.byKey(const ValueKey('terminal-command-bar')), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 1));
  });

  testWidgets('a submitted bar sends through the pane session', (tester) async {
    final session = _FakeCommandSession(history: ['git status']);
    final fonts = AppFonts();
    addTearDown(fonts.dispose);
    final settings = CoreSettingsController()
      ..settings = const CoreSettings()
      ..loaded = true;
    addTearDown(settings.dispose);

    await tester.pumpWidget(
      _pane(session: session, fonts: fonts, settings: settings),
    );
    await tester.pump(const Duration(milliseconds: 20));

    await _submit(tester, 'cmd');

    expect(session.sent.single, utf8.encode('cmd\r'));
    expect(session.pushed, ['cmd']);

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 1));
  });
}
