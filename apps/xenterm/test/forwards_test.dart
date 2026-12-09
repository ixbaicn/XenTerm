import 'package:flutter/gestures.dart' show PointerDeviceKind, kSecondaryButton;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shadcn_flutter/shadcn_flutter.dart';
import 'package:xenterm_app/bridge/native_bridge.dart';
import 'package:xenterm_app/data/hosts.dart';
import 'package:xenterm_app/screens/forwards/forwards_screen.dart';
import 'package:xenterm_app/theme/app_theme.dart';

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

Future<void> _hover(WidgetTester tester, Finder finder) async {
  final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
  await mouse.addPointer();
  await mouse.moveTo(tester.getCenter(finder));
  await tester.pumpAndSettle();
}

const _host = Host(
  id: 'h1',
  label: 'gateway',
  address: '10.0.0.2',
  username: 'root',
  protocol: 'ssh',
);

const _rule = ForwardRule(
  sessionId: 'h1',
  sessionName: 'gateway',
  sessionKind: 'ssh',
  index: 0,
  kind: 'local',
  name: 'Web',
  bindAddr: '127.0.0.1',
  bindPort: 8080,
  host: '10.0.0.3',
  hostPort: 80,
);

void main() {
  testWidgets('forward rules load and can be deleted', (tester) async {
    var rules = <ForwardRule>[_rule];
    String? deleted;
    await _pumpAt(
      tester,
      ForwardsScreen(
        loadForwards: () async => rules,
        loadHosts: () async => const [_host],
        deleteForward: ({required sessionId, required index}) async {
          deleted = '$sessionId/$index';
          rules = [];
          return const CoreWriteResult(ok: true);
        },
      ),
      const Size(1400, 900),
    );
    expect(find.text('Web'), findsOneWidget);
    expect(find.text('Local'), findsOneWidget);
    expect(find.textContaining('127.0.0.1:8080'), findsOneWidget);

    await _hover(tester, find.byKey(const ValueKey('forward-h1-0')));
    // The delete action appears only on hover; it is the second action.
    await tester.tap(find.byIcon(LucideIcons.trash2).last);
    await tester.pumpAndSettle();
    expect(deleted, 'h1/0');
    expect(find.text('No forwarding rules'), findsOneWidget);
  });

  testWidgets('a new rule is validated and saved through the bridge callback', (
    tester,
  ) async {
    final saved = <Map<String, Object?>>[];
    var rules = <ForwardRule>[];
    await _pumpAt(
      tester,
      ForwardsScreen(
        loadForwards: () async => rules,
        loadHosts: () async => const [_host],
        saveForward:
            ({
              required sessionId,
              required index,
              required kind,
              required name,
              required bindAddr,
              required bindPort,
              required host,
              required hostPort,
            }) async {
              saved.add({
                'sessionId': sessionId,
                'index': index,
                'kind': kind,
                'name': name,
                'bindAddr': bindAddr,
                'bindPort': bindPort,
                'host': host,
                'hostPort': hostPort,
              });
              rules = const [
                ForwardRule(
                  sessionId: 'h1',
                  sessionName: 'gateway',
                  sessionKind: 'ssh',
                  index: 0,
                  kind: 'local',
                  name: 'DB',
                  bindAddr: '127.0.0.1',
                  bindPort: 15432,
                  host: '10.0.0.5',
                  hostPort: 5432,
                ),
              ];
              return const CoreWriteResult(ok: true, id: '0');
            },
      ),
      const Size(1400, 900),
    );
    await tester.tap(find.text('New rule'));
    await tester.pumpAndSettle();
    TextField field(String key) => tester.widget<TextField>(
      find.descendant(
        of: find.byKey(ValueKey(key)),
        matching: find.byType(TextField),
      ),
    );
    await tester.enterText(
      find.descendant(
        of: find.byKey(const ValueKey('forward-name')),
        matching: find.byType(EditableText),
      ),
      'DB',
    );
    await tester.enterText(
      find.descendant(
        of: find.byKey(const ValueKey('forward-bind-port')),
        matching: find.byType(EditableText),
      ),
      '15432',
    );
    await tester.enterText(
      find.descendant(
        of: find.byKey(const ValueKey('forward-target-host')),
        matching: find.byType(EditableText),
      ),
      '10.0.0.5',
    );
    await tester.enterText(
      find.descendant(
        of: find.byKey(const ValueKey('forward-target-port')),
        matching: find.byType(EditableText),
      ),
      '5432',
    );
    expect(field('forward-bind-port'), isNotNull);
    await tester.tap(find.byKey(const ValueKey('forward-save')));
    await tester.pumpAndSettle();
    expect(saved.single['sessionId'], 'h1');
    expect(saved.single['kind'], 'local');
    expect(saved.single['bindPort'], '15432');
    expect(saved.single['host'], '10.0.0.5');
    expect(saved.single['hostPort'], '5432');
    expect(find.text('DB'), findsOneWidget);
  });

  testWidgets('narrow windows fold the delete chip and open a full-width '
      'editor on double click', (tester) async {
    await _pumpAt(
      tester,
      ForwardsScreen(
        loadForwards: () async => const [_rule],
        loadHosts: () async => const [_host],
      ),
      const Size(600, 800),
    );
    expect(tester.takeException(), isNull);
    final card = find.byKey(const ValueKey('forward-h1-0'));
    await _hover(tester, card);
    expect(find.byKey(const ValueKey('forward-edit-h1-0')), findsOneWidget);
    // Delete folded away: the context menu still offers it.
    expect(find.byKey(const ValueKey('forward-delete-h1-0')), findsNothing);

    // Double click on the text area opens the editor over the whole page.
    await tester.tap(card);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tap(card);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('forward-name')), findsOneWidget);
    expect(tester.getSize(find.byType(ForwardEditor)).width, greaterThan(500));
    expect(tester.takeException(), isNull);

    await tester.tap(find.byIcon(LucideIcons.x));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('forward-h1-0')), findsOneWidget);
  });

  testWidgets('right click copies the endpoint and deletes the rule', (
    tester,
  ) async {
    final clipboard = _captureClipboard(tester);
    var rules = <ForwardRule>[_rule];
    String? deleted;
    await _pumpAt(
      tester,
      ForwardsScreen(
        loadForwards: () async => rules,
        loadHosts: () async => const [_host],
        deleteForward: ({required sessionId, required index}) async {
          deleted = '$sessionId/$index';
          rules = [];
          return const CoreWriteResult(ok: true);
        },
      ),
      const Size(1400, 900),
    );

    await _rightClick(tester, find.byKey(const ValueKey('forward-h1-0')));
    expect(find.text('Edit'), findsOneWidget);
    expect(find.text('Copy endpoint'), findsOneWidget);
    expect(find.text('Delete'), findsOneWidget);
    expect(find.text('Refresh'), findsOneWidget);

    await tester.tap(find.text('Copy endpoint'));
    await tester.pumpAndSettle();
    expect(clipboard, ['127.0.0.1:8080 → 10.0.0.3:80']);

    await _rightClick(tester, find.byKey(const ValueKey('forward-h1-0')));
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(deleted, 'h1/0');
    expect(find.text('No forwarding rules'), findsOneWidget);
  });

  testWidgets('right clicking blank space offers refresh and a new rule', (
    tester,
  ) async {
    var loads = 0;
    await _pumpAt(
      tester,
      ForwardsScreen(
        loadForwards: () async {
          loads++;
          return const [_rule];
        },
        loadHosts: () async => const [_host],
      ),
      const Size(1400, 900),
    );
    await tester.tapAt(const Offset(400, 700), buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    expect(find.text('Refresh'), findsOneWidget);
    // The toolbar's "New rule" plus the blank-area menu entry.
    expect(find.text('New rule'), findsNWidgets(2));
    await tester.tap(find.text('Refresh'));
    await tester.pumpAndSettle();
    expect(loads, 2);
  });

  testWidgets('a 900x700 window keeps the rules and the drawer usable', (
    tester,
  ) async {
    await _pumpAt(
      tester,
      ForwardsScreen(
        loadForwards: () async => const [_rule],
        loadHosts: () async => const [_host],
      ),
      const Size(900, 700),
    );
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('New rule'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('forward-name')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the editor draft survives crossing the narrow breakpoint', (
    tester,
  ) async {
    await _pumpAt(
      tester,
      ForwardsScreen(
        loadForwards: () async => const [_rule],
        loadHosts: () async => const [_host],
      ),
      const Size(1400, 900),
    );
    await tester.tap(find.text('New rule'));
    await tester.pumpAndSettle();

    Finder field(String key) => find.descendant(
      of: find.byKey(ValueKey(key)),
      matching: find.byType(EditableText),
    );
    String fieldText(String key) =>
        tester.widget<EditableText>(field(key)).controller.text;
    await tester.enterText(field('forward-name'), 'draft rule');
    await tester.enterText(field('forward-bind-port'), '15432');
    await tester.enterText(field('forward-target-host'), '10.0.0.9');
    await tester.pumpAndSettle();

    // Side drawer (>=720) -> full-page editor (<720): the mounted editor must
    // be reparented, keeping its unsaved name / port / target.
    tester.view.physicalSize = const Size(600, 800);
    await tester.pumpAndSettle();
    expect(find.byType(ForwardEditor), findsOneWidget);
    expect(fieldText('forward-name'), 'draft rule');
    expect(fieldText('forward-bind-port'), '15432');
    expect(fieldText('forward-target-host'), '10.0.0.9');

    // Full page -> side drawer: the same draft comes back.
    tester.view.physicalSize = const Size(1400, 900);
    await tester.pumpAndSettle();
    expect(fieldText('forward-name'), 'draft rule');
    expect(fieldText('forward-bind-port'), '15432');
    expect(fieldText('forward-target-host'), '10.0.0.9');
    expect(tester.takeException(), isNull);
  });
}
