import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shadcn_flutter/shadcn_flutter.dart';
import 'package:xenterm_app/bridge/native_bridge.dart';
import 'package:xenterm_app/data/hosts.dart';
import 'package:xenterm_app/screens/terminal/terminal_view.dart';
import 'package:xenterm_app/terminal/core_settings.dart';
import 'package:xenterm_app/theme/app_fonts.dart';
import 'package:xenterm_app/theme/app_theme.dart';

/// Records the scroll requests the pane makes to the core.
class _FakeScrollSession implements TerminalSession {
  _FakeScrollSession({
    this.tracking = false,
    this.scrollOffset = 0,
    this.historyRows = 0,
  });

  bool tracking;
  int scrollOffset;
  int historyRows;

  /// Disconnect reason the next snapshot reports, or null while connected.
  String? closed;

  /// Every `scroll(lines)` argument, in order.
  final List<int> scrolls = [];

  /// Every mouse gesture forwarded to the (fake) remote application.
  final List<String> events = [];

  /// Grid size of the last resize, so page-scroll amounts can be checked.
  int lastRows = 0;

  int versionValue = 1;
  int gridVersionValue = 1;
  int versionReads = 0;
  int snapshots = 0;

  @override
  int get version {
    versionReads++;
    return versionValue;
  }

  @override
  int get gridVersion => gridVersionValue;

  @override
  Map<String, dynamic>? snapshot() {
    snapshots++;
    return {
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
      'rowCount': lastRows > 0 ? lastRows : 24,
      'cursor': [0, 4],
      'mouseTracking': tracking,
      'scrollOffset': scrollOffset,
      'historyRows': historyRows,
      if (closed != null) 'closed': closed,
    };
  }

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
  bool scroll(int lines) {
    scrolls.add(lines);
    // A real session keeps its native handle after the connection dropped:
    // the scrollback moves and the change counters advance either way.
    scrollOffset = (scrollOffset + lines).clamp(0, historyRows);
    versionValue++;
    gridVersionValue++;
    return true;
  }

  @override
  bool resize(int cols, int rows) {
    lastRows = rows;
    return true;
  }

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

const _host = Host(id: 'scroll-test', label: 'Scroll', address: 'localhost');

Widget _app(
  TerminalSession session,
  CoreSettingsController controller,
  AppFonts fonts, {
  Size size = const Size(900, 600),
}) => ShadcnApp(
  theme: ThemeData(colorScheme: xtDarkScheme()),
  home: Scaffold(
    child: SizedBox(
      width: size.width,
      height: size.height,
      child: TerminalView(
        host: _host,
        fonts: fonts,
        settings: controller,
        sessionStarter: () => session,
      ),
    ),
  ),
);

CoreSettingsController _settings() => CoreSettingsController()
  ..settings = const CoreSettings()
  ..loaded = true;

Future<_FakeScrollSession> _mount(
  WidgetTester tester, {
  bool tracking = false,
  int scrollOffset = 0,
  int historyRows = 0,
  Size size = const Size(900, 600),
}) async {
  final session = _FakeScrollSession(
    tracking: tracking,
    scrollOffset: scrollOffset,
    historyRows: historyRows,
  );
  final fonts = AppFonts();
  addTearDown(fonts.dispose);
  await tester.pumpWidget(_app(session, _settings(), fonts, size: size));
  // The initial pump pulls the first snapshot (mouseTracking, scroll fields).
  await tester.pump(const Duration(milliseconds: 20));
  return session;
}

Offset _center(WidgetTester tester) =>
    tester.getCenter(find.byKey(const ValueKey('terminal-view')));

/// Gives the pane primary focus so the global key handler consumes keys.
Future<void> _focusTerminal(WidgetTester tester) async {
  await tester.tap(find.byKey(const ValueKey('terminal-view')));
  await tester.pump();
}

Future<void> _wheel(WidgetTester tester, double dy) async {
  final pointer = TestPointer(1, PointerDeviceKind.mouse);
  await tester.sendEventToBinding(pointer.hover(_center(tester)));
  await tester.sendEventToBinding(pointer.scroll(Offset(0, dy)));
  await tester.pump();
}

Future<void> _shiftKey(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
  await tester.sendKeyDownEvent(key);
  await tester.sendKeyUpEvent(key);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
  await tester.pump();
}

void main() {
  testWidgets('wheel scrolls local history when the remote does not track', (
    tester,
  ) async {
    final session = await _mount(tester);

    await _wheel(tester, 30); // wheel down → toward the live prompt
    await _wheel(tester, -30); // wheel up → back into history

    expect(session.events, isEmpty, reason: 'no remote mouse report expected');
    expect(session.scrolls, [-3, 3]);
  });

  testWidgets('a scroll after the connection dropped still refreshes the '
      'frozen frame', (tester) async {
    final session = await _mount(tester, historyRows: 100);
    expect(session.snapshots, 1, reason: 'the first pump pulls one snapshot');
    expect(
      find.byKey(const ValueKey('terminal-scroll-indicator')),
      findsNothing,
      reason: 'the live prompt has no position bar',
    );

    // The native handle survives the disconnect, but periodic polling stops.
    session.closed = 'connection reset';
    session.versionValue += 1;
    await tester.pump(const Duration(milliseconds: 16));
    await tester.pump(const Duration(milliseconds: 16));
    expect(session.snapshots, 2, reason: 'the disconnect is observed once');
    expect(find.text('Disconnected'), findsOneWidget);

    final readsBefore = session.versionReads;
    await _wheel(tester, -30); // wheel up → back into history

    expect(session.scrolls, [3]);
    expect(
      session.versionReads,
      greaterThan(readsBefore),
      reason: 'closed polling is off, so the scroll pulls its own snapshot',
    );
    expect(session.snapshots, 3);
    final painter =
        tester
                .widget<CustomPaint>(
                  find.byKey(const ValueKey('terminal-canvas')),
                )
                .painter
            as TerminalPainter;
    expect(
      (painter.screen?['scrollOffset'] as num?)?.toInt(),
      3,
      reason: 'the frozen frame follows the new core offset',
    );
    expect(
      find.byKey(const ValueKey('terminal-scroll-indicator')),
      findsOneWidget,
      reason: 'the position bar reflects the scrolled-back view',
    );

    // The one-shot refresh must not bring periodic polling back.
    await tester.pump(const Duration(seconds: 2));
    expect(
      session.versionReads,
      readsBefore + 1,
      reason: 'a disconnected pane must not resume timer polling',
    );
    expect(session.snapshots, 3);
  });

  testWidgets('wheel is still forwarded while the remote tracks the mouse', (
    tester,
  ) async {
    final session = await _mount(tester, tracking: true);

    await _wheel(tester, 30);
    await _wheel(tester, -30);

    expect(session.events, contains('wheelDown:-1'));
    expect(session.events, contains('wheelUp:-1'));
    expect(
      session.scrolls,
      isEmpty,
      reason: 'a mouse-aware application owns the wheel, not the local view',
    );
  });

  testWidgets('Shift+PageUp/Down scroll by one screen minus a row', (
    tester,
  ) async {
    final session = await _mount(tester);
    await _focusTerminal(tester);
    final page = session.lastRows - 1;
    expect(page, greaterThan(1));

    await _shiftKey(tester, LogicalKeyboardKey.pageUp);
    await _shiftKey(tester, LogicalKeyboardKey.pageDown);

    expect(session.scrolls, [page, -page]);
  });

  testWidgets('an open context menu keeps terminal shortcuts out and Escape '
      'returns focus', (tester) async {
    final session = await _mount(tester);
    await _focusTerminal(tester);
    final page = session.lastRows - 1;

    await tester.tapAt(
      _center(tester),
      buttons: kSecondaryMouseButton,
      kind: PointerDeviceKind.mouse,
    );
    await tester.pumpAndSettle();
    expect(find.text('Copy visible screen'), findsOneWidget);

    // The menu owns primary focus while it is open, so the pane's global key
    // handler (gated on that focus) must not forward the chord to the shell.
    await _shiftKey(tester, LogicalKeyboardKey.pageUp);
    expect(session.scrolls, isEmpty);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('Copy visible screen'), findsNothing);

    // Escape handed focus back to the pane, so the shortcut works again.
    await _shiftKey(tester, LogicalKeyboardKey.pageUp);
    expect(session.scrolls, [page]);
  });

  testWidgets('plain PageUp is still sent to the remote application', (
    tester,
  ) async {
    final session = await _mount(tester);
    await _focusTerminal(tester);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.pageUp);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.pageUp);
    await tester.pump();

    expect(
      session.scrolls,
      isEmpty,
      reason: 'only the Shift chord belongs to the local scrollback',
    );
  });

  testWidgets('Ctrl+Shift+Home/End jump to the oldest row and the prompt', (
    tester,
  ) async {
    final session = await _mount(tester);
    await _focusTerminal(tester);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.home);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.home);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();

    expect(session.scrolls.single, greaterThan(0));
    expect(session.scrolls.single, greaterThanOrEqualTo(1 << 20));

    session.scrolls.clear();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.end);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.end);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();

    expect(session.scrolls.single, lessThanOrEqualTo(-(1 << 20)));
  });

  testWidgets('a scrolled-back snapshot draws the position bar, no overflow', (
    tester,
  ) async {
    await _mount(tester, scrollOffset: 5, historyRows: 100);

    expect(tester.takeException(), isNull);
    expect(
      find.byKey(const ValueKey('terminal-scroll-indicator')),
      findsOneWidget,
    );
  });

  testWidgets('the position bar stays hidden at the live prompt', (
    tester,
  ) async {
    await _mount(tester, scrollOffset: 0, historyRows: 100);

    expect(
      find.byKey(const ValueKey('terminal-scroll-indicator')),
      findsNothing,
    );
  });

  testWidgets('a squeezed pane with history does not overflow', (tester) async {
    // Shorter than the indicator's minimum thumb: the bar must clamp, not
    // throw or paint outside its box.
    await _mount(
      tester,
      scrollOffset: 3,
      historyRows: 40,
      size: const Size(240, 56),
    );

    expect(tester.takeException(), isNull);
    expect(
      find.byKey(const ValueKey('terminal-scroll-indicator')),
      findsOneWidget,
    );
  });
}
