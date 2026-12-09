import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shadcn_flutter/shadcn_flutter.dart';
import 'package:xenterm_app/bridge/native_bridge.dart';
import 'package:xenterm_app/data/hosts.dart';
import 'package:xenterm_app/screens/terminal/terminal_view.dart';
import 'package:xenterm_app/terminal/core_settings.dart';
import 'package:xenterm_app/theme/app_fonts.dart';
import 'package:xenterm_app/theme/app_theme.dart';

/// Records the pointer reports the pane forwards to the core.
class _FakeMouseSession implements TerminalSession {
  final List<String> events = [];
  final List<String> answers = [];
  bool tracking;
  Map<String, dynamic>? prompt;
  int versionValue = 1;

  _FakeMouseSession({required this.tracking, this.prompt});

  @override
  int get version => versionValue;

  @override
  int get gridVersion => 1;

  @override
  Map<String, dynamic>? snapshot() => {
    'rows': [
      {
        'runs': [
          {
            'c': 4,
            't': 'test',
            's': {'fg': null, 'bg': null, 'b': false, 'i': false},
          },
        ],
        'text': 'test',
      },
    ],
    'cols': 80,
    'rowCount': 24,
    'cursor': [0, 4],
    'mouseTracking': tracking,
    if (prompt != null) 'prompt': prompt,
  };

  @override
  bool send(List<int> bytes) => true;

  @override
  bool paste(String text) => true;

  @override
  List<String> commandHistory() => const [];

  @override
  bool pushCommandHistory(String command) => true;

  @override
  bool clearCommandHistory() => true;

  @override
  bool sendMouse({
    required String kind,
    int button = -1,
    required int col,
    required int row,
  }) {
    events.add('$kind:$button');
    return true;
  }

  @override
  bool scroll(int lines) => true;

  @override
  bool resize(int cols, int rows) => true;

  @override
  bool answerPrompt(
    int promptId, {
    required bool accept,
    String? username,
    String? password,
    String? text,
  }) {
    answers.add('$promptId:${accept ? 'accept' : 'cancel'}');
    return true;
  }

  @override
  bool answerTransferFiles(int promptId, List<String> files) => true;

  @override
  void close() {}
}

const _host = Host(id: 'mouse-test', label: 'Mouse', address: 'localhost');

Widget _app(
  TerminalSession session,
  CoreSettingsController controller,
  AppFonts fonts,
) => ShadcnApp(
  theme: ThemeData(colorScheme: xtDarkScheme()),
  home: Scaffold(
    child: SizedBox(
      width: 900,
      height: 600,
      child: TerminalView(
        host: _host,
        fonts: fonts,
        settings: controller,
        sessionStarter: () => session,
      ),
    ),
  ),
);

CoreSettingsController _settings({required bool mouseTracking}) {
  final controller = CoreSettingsController()
    ..settings = CoreSettings(mouseTracking: mouseTracking)
    ..loaded = true;
  return controller;
}

void main() {
  testWidgets('remote mouse tracking forwards press, drag and release', (
    tester,
  ) async {
    final session = _FakeMouseSession(tracking: true);
    final fonts = AppFonts();
    addTearDown(fonts.dispose);
    await tester.pumpWidget(
      _app(session, _settings(mouseTracking: true), fonts),
    );
    // The initial pump pulls the first snapshot (mouseTracking: true).
    await tester.pump(const Duration(milliseconds: 20));

    final center = tester.getCenter(
      find.byKey(const ValueKey('terminal-view')),
    );
    final gesture = await tester.startGesture(
      center,
      kind: PointerDeviceKind.mouse,
    );
    await gesture.moveBy(const Offset(24, 20));
    await gesture.up();
    await tester.pump();

    expect(session.events.first, startsWith('press:0'));
    expect(session.events, contains('move:0'));
    expect(session.events.last, startsWith('release:0'));
  });

  testWidgets('the mouse-forwarding setting keeps pointer events local', (
    tester,
  ) async {
    final session = _FakeMouseSession(tracking: true);
    final fonts = AppFonts();
    addTearDown(fonts.dispose);
    await tester.pumpWidget(
      _app(session, _settings(mouseTracking: false), fonts),
    );
    await tester.pump(const Duration(milliseconds: 20));

    final center = tester.getCenter(
      find.byKey(const ValueKey('terminal-view')),
    );
    final gesture = await tester.startGesture(
      center,
      kind: PointerDeviceKind.mouse,
    );
    await gesture.moveBy(const Offset(24, 20));
    await gesture.up();
    await tester.pump();

    expect(session.events, isEmpty);
  });

  testWidgets('wheel events are forwarded while the remote tracks the mouse', (
    tester,
  ) async {
    final session = _FakeMouseSession(tracking: true);
    final fonts = AppFonts();
    addTearDown(fonts.dispose);
    await tester.pumpWidget(
      _app(session, _settings(mouseTracking: true), fonts),
    );
    await tester.pump(const Duration(milliseconds: 20));

    final center = tester.getCenter(
      find.byKey(const ValueKey('terminal-view')),
    );
    final pointer = TestPointer(1, PointerDeviceKind.mouse);
    await tester.sendEventToBinding(pointer.hover(center));
    await tester.sendEventToBinding(pointer.scroll(const Offset(0, 30)));
    await tester.pump();

    expect(session.events, contains('wheelDown:-1'));
  });

  testWidgets(
    'clicks on the connection prompt are not forwarded to the remote',
    (tester) async {
      final session = _FakeMouseSession(
        tracking: true,
        prompt: const {
          'id': 5,
          'kind': 'zmodem_receive',
          'name': 'report.zip',
          'size': 2048,
        },
      );
      final fonts = AppFonts();
      addTearDown(fonts.dispose);
      await tester.pumpWidget(
        _app(session, _settings(mouseTracking: true), fonts),
      );
      await tester.pump(const Duration(milliseconds: 20));
      expect(
        find.textContaining('Remote wants to send report.zip'),
        findsOneWidget,
      );

      await tester.tap(find.text('Accept'));
      await tester.pump();

      expect(session.answers, [
        '5:accept',
      ], reason: 'the prompt answer is sent');
      expect(
        session.events,
        isEmpty,
        reason: 'the banner is outside the mouse-forwarding listener',
      );
    },
  );

  testWidgets('a cancelled gesture releases the remote press', (tester) async {
    final session = _FakeMouseSession(tracking: true);
    final fonts = AppFonts();
    addTearDown(fonts.dispose);
    await tester.pumpWidget(
      _app(session, _settings(mouseTracking: true), fonts),
    );
    await tester.pump(const Duration(milliseconds: 20));

    final center = tester.getCenter(
      find.byKey(const ValueKey('terminal-view')),
    );
    final gesture = await tester.startGesture(
      center,
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    expect(session.events, contains('press:0'));

    await gesture.cancel();
    await tester.pump();

    expect(
      session.events.last,
      'release:0',
      reason: 'a cancelled drag must not leave the remote button held down',
    );
  });

  testWidgets('a press is released after mouse tracking is turned off', (
    tester,
  ) async {
    final session = _FakeMouseSession(tracking: true);
    final fonts = AppFonts();
    addTearDown(fonts.dispose);
    await tester.pumpWidget(
      _app(session, _settings(mouseTracking: true), fonts),
    );
    await tester.pump(const Duration(milliseconds: 20));

    final center = tester.getCenter(
      find.byKey(const ValueKey('terminal-view')),
    );
    final gesture = await tester.startGesture(
      center,
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    expect(session.events, contains('press:0'));

    // The remote application disables mouse tracking while the button is held.
    session.tracking = false;
    session.versionValue = 2;
    await tester.pump(const Duration(milliseconds: 16));
    expect(session.events, isNot(contains('release:0')));

    await gesture.up();
    await tester.pump();

    expect(
      session.events.last,
      'release:0',
      reason: 'the release follows the press that was actually forwarded',
    );
  });
}
