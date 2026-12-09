import 'package:flutter/gestures.dart' show kSecondaryButton;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shadcn_flutter/shadcn_flutter.dart';
import 'package:xenterm_app/bridge/native_bridge.dart';
import 'package:xenterm_app/screens/logs/logs_screen.dart';
import 'package:xenterm_app/theme/app_theme.dart';
import 'package:xenterm_app/widgets/primitives.dart';

Widget _app(Widget child) => ShadcnApp(
  theme: ThemeData(colorScheme: xtDarkScheme()),
  home: Scaffold(child: child),
);

Future<void> _pumpAt(WidgetTester tester, Widget screen, Size size) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(_app(screen));
  await tester.pumpAndSettle();
}

List<String?> _captureClipboard(WidgetTester tester) {
  final writes = <String?>[];
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    SystemChannels.platform,
    (call) async {
      if (call.method == 'Clipboard.setData') {
        writes.add(((call.arguments as Map)['text']) as String?);
      }
      return null;
    },
  );
  addTearDown(
    () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      null,
    ),
  );
  return writes;
}

Future<void> _rightClick(WidgetTester tester, Finder finder) async {
  await tester.tap(finder, buttons: kSecondaryButton);
  await tester.pumpAndSettle();
}

/// Fails unless [rect] is fully inside a [window] inset by 8 px.
void _expectInside(Rect rect, Size window, {double margin = 8}) {
  expect(rect.left, greaterThanOrEqualTo(margin - 0.01));
  expect(rect.top, greaterThanOrEqualTo(margin - 0.01));
  expect(rect.right, lessThanOrEqualTo(window.width - margin + 0.01));
  expect(rect.bottom, lessThanOrEqualTo(window.height - margin + 0.01));
}

SessionLogEntry _entry(String file, {int minutes = 0}) => SessionLogEntry(
  file: file,
  sessionId: 's1',
  name: 'gateway',
  host: '10.0.0.2',
  user: 'root',
  startedMs: DateTime(2026, 10, 18, 12, minutes).millisecondsSinceEpoch,
  size: 2048,
);

void main() {
  testWidgets('logs list, open and delete real transcripts', (tester) async {
    var logs = <SessionLogEntry>[_entry('a.jsonl')];
    String? opened;
    String? deleted;
    await _pumpAt(
      tester,
      LogsScreen(
        loadLogs: () async => logs,
        readLog: (file) async {
          opened = file;
          return const SessionLogContent(
            text: 'PS C:\\Users\\me> echo hi\nhi\n',
            meta: {'name': 'gateway'},
          );
        },
        deleteLog: (file) async {
          deleted = file;
          logs = [];
          return const CoreWriteResult(ok: true);
        },
      ),
      const Size(1400, 900),
    );
    expect(find.text('2026-10-18 12:00'), findsOneWidget);
    expect(find.textContaining('gateway'), findsOneWidget);
    expect(find.textContaining('root'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('log-a.jsonl')));
    await tester.pumpAndSettle();
    expect(opened, 'a.jsonl');
    expect(find.textContaining('echo hi'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('log-delete')));
    await tester.pumpAndSettle();
    expect(deleted, 'a.jsonl');
    expect(find.text('No session logs yet'), findsOneWidget);
  });

  testWidgets('empty logs point at the settings switch', (tester) async {
    await _pumpAt(
      tester,
      LogsScreen(loadLogs: () async => const []),
      const Size(1400, 900),
    );
    expect(find.text('No session logs yet'), findsOneWidget);
    expect(find.textContaining('Save session logs'), findsOneWidget);
  });

  testWidgets('narrow windows fold the toolbar into an overflow menu', (
    tester,
  ) async {
    var loads = 0;
    await _pumpAt(
      tester,
      LogsScreen(
        loadLogs: () async {
          loads++;
          return [_entry('a.jsonl'), _entry('b.jsonl', minutes: 5)];
        },
      ),
      const Size(600, 800),
    );
    expect(tester.takeException(), isNull);
    // Nothing is clipped in the narrow toolbar: the two icon buttons collapse
    // into one overflow menu.
    expect(find.byKey(const ValueKey('logs-refresh')), findsNothing);
    final overflow = find.byKey(const ValueKey('logs-overflow'));
    expect(overflow, findsOneWidget);

    await tester.tap(overflow);
    await tester.pumpAndSettle();
    expect(find.text('Refresh'), findsOneWidget);
    expect(find.text('Delete all'), findsOneWidget);
    _expectInside(
      tester.getRect(find.byType(XtMenuPopup)),
      const Size(600, 800),
    );

    await tester.tap(find.text('Refresh'));
    await tester.pumpAndSettle();
    expect(loads, 2);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'a log row exposes Open/Copy file name/Delete/Refresh on right click',
    (tester) async {
      var logs = <SessionLogEntry>[_entry('a.jsonl')];
      final clipboard = _captureClipboard(tester);
      String? deleted;
      await _pumpAt(
        tester,
        LogsScreen(
          loadLogs: () async => logs,
          deleteLog: (file) async {
            deleted = file;
            logs = [];
            return const CoreWriteResult(ok: true);
          },
        ),
        const Size(1400, 900),
      );

      await _rightClick(tester, find.byKey(const ValueKey('log-a.jsonl')));
      expect(find.text('Open'), findsOneWidget);
      expect(find.text('Copy file name'), findsOneWidget);
      expect(find.text('Delete'), findsOneWidget);
      expect(find.text('Refresh'), findsOneWidget);

      await tester.tap(find.text('Copy file name'));
      await tester.pumpAndSettle();
      expect(clipboard, ['a.jsonl']);

      await _rightClick(tester, find.byKey(const ValueKey('log-a.jsonl')));
      await tester.tap(find.text('Delete'));
      await tester.pumpAndSettle();
      expect(deleted, 'a.jsonl');
      expect(find.text('No session logs yet'), findsOneWidget);
    },
  );

  testWidgets('a 900x700 window keeps the list and the viewer usable', (
    tester,
  ) async {
    await _pumpAt(
      tester,
      LogsScreen(
        loadLogs: () async => [_entry('a.jsonl')],
        readLog: (file) async =>
            const SessionLogContent(text: 'hello', meta: {}),
      ),
      const Size(900, 700),
    );
    expect(tester.takeException(), isNull);
    await tester.tap(find.byKey(const ValueKey('log-a.jsonl')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('log-copy')), findsOneWidget);
    expect(find.byKey(const ValueKey('log-a.jsonl')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('right clicking blank list space refreshes without row actions', (
    tester,
  ) async {
    var loads = 0;
    await _pumpAt(
      tester,
      LogsScreen(
        loadLogs: () async {
          loads++;
          return [_entry('a.jsonl')];
        },
      ),
      const Size(1400, 900),
    );
    await tester.tapAt(const Offset(400, 600), buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    expect(find.text('Refresh'), findsOneWidget);
    // The row menu must not leak into the blank area.
    expect(find.text('Copy file name'), findsNothing);
    await tester.tap(find.text('Refresh'));
    await tester.pumpAndSettle();
    expect(loads, 2);
  });

  testWidgets('narrow windows open a log full width with a back action', (
    tester,
  ) async {
    await _pumpAt(
      tester,
      LogsScreen(
        loadLogs: () async => [_entry('a.jsonl')],
        readLog: (file) async =>
            const SessionLogContent(text: 'hello transcript', meta: {}),
      ),
      const Size(600, 800),
    );
    await tester.tap(find.byKey(const ValueKey('log-a.jsonl')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('log-back')), findsOneWidget);
    expect(find.textContaining('hello transcript'), findsOneWidget);
    // The list is gone: the viewer owns the page instead of sharing it.
    expect(find.byKey(const ValueKey('log-a.jsonl')), findsNothing);
    expect(tester.takeException(), isNull);

    await tester.tap(find.byKey(const ValueKey('log-back')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('log-a.jsonl')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the narrow full-page viewer reports read failures and retries', (
    tester,
  ) async {
    var attempts = 0;
    await _pumpAt(
      tester,
      LogsScreen(
        loadLogs: () async => [_entry('a.jsonl')],
        readLog: (file) async {
          attempts++;
          if (attempts == 1) throw Exception('unreadable transcript');
          return const SessionLogContent(text: 'hello transcript', meta: {});
        },
      ),
      const Size(600, 800),
    );
    await tester.tap(find.byKey(const ValueKey('log-a.jsonl')));
    await tester.pumpAndSettle();
    // The list's error surface is behind the full-page viewer, so the viewer
    // itself must carry the failure and the retry action.
    expect(find.textContaining('unreadable transcript'), findsOneWidget);
    expect(find.byKey(const ValueKey('log-retry')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('log-retry')));
    await tester.pumpAndSettle();
    expect(attempts, 2);
    expect(find.textContaining('hello transcript'), findsOneWidget);
    expect(find.textContaining('unreadable transcript'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a truncated transcript warns and builds only visible lines', (
    tester,
  ) async {
    // 2000 lines is what a real transcript tail looks like; the viewer must
    // virtualise it instead of laying out one giant Text.
    final text = List.generate(2000, (i) => 'line $i').join('\n');
    await _pumpAt(
      tester,
      LogsScreen(
        loadLogs: () async => [_entry('big.jsonl')],
        readLog: (file) async => SessionLogContent(
          text: text,
          meta: const {},
          truncated: true,
        ),
      ),
      const Size(1400, 900),
    );
    await tester.tap(find.byKey(const ValueKey('log-big.jsonl')));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('log-truncated')), findsOneWidget);
    // The list is lazy: the top line is built, the last one is far off screen.
    expect(find.text('line 0'), findsOneWidget);
    expect(find.text('line 1999'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a failed delete keeps the transcript and reports the error', (
    tester,
  ) async {
    await _pumpAt(
      tester,
      LogsScreen(
        loadLogs: () async => [_entry('a.jsonl')],
        readLog: (file) async =>
            const SessionLogContent(text: 'hello transcript', meta: {}),
        deleteLog: (file) async =>
            const CoreWriteResult(ok: false, error: 'file is locked'),
      ),
      const Size(600, 800),
    );
    await tester.tap(find.byKey(const ValueKey('log-a.jsonl')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('log-delete')));
    await tester.pumpAndSettle();
    expect(find.text('file is locked'), findsOneWidget);
    // The failed delete must not blank the transcript that is still open.
    expect(find.textContaining('hello transcript'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
