import 'package:flutter/gestures.dart' show kSecondaryButton;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shadcn_flutter/shadcn_flutter.dart';
import 'package:xenterm_app/bridge/native_bridge.dart';
import 'package:xenterm_app/screens/snippets/snippets_screen.dart';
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

const _nginx = QuickCommand(
  index: 0,
  name: 'Reload nginx',
  command: 'sudo nginx -s reload',
  group: 'ops',
);

const _deploy = QuickCommand(
  index: 1,
  name: 'Deploy',
  command: 'git pull && deploy',
  group: 'release',
);

void main() {
  testWidgets('snippets load from the injected store and open on tap', (
    tester,
  ) async {
    await _pumpAt(
      tester,
      SnippetsScreen(loadSnippets: () async => [_nginx]),
      const Size(1400, 900),
    );
    expect(find.text('Reload nginx'), findsOneWidget);
    expect(find.text('sudo nginx -s reload'), findsOneWidget);

    // This screen is the manager; running happens in the terminal sidebar.
    await tester.tap(find.byKey(const ValueKey('snippet-0')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('snippet-command')), findsOneWidget);
    expect(find.byKey(const ValueKey('snippet-run')), findsNothing);
  });

  testWidgets('a new snippet is written through the injected saver', (
    tester,
  ) async {
    final saved = <Map<String, Object?>>[];
    var current = <QuickCommand>[];
    await _pumpAt(
      tester,
      SnippetsScreen(
        loadSnippets: () async => current,
        saveSnippet:
            ({
              required index,
              required name,
              required command,
              required group,
              required sendEnter,
            }) async {
              saved.add({
                'index': index,
                'name': name,
                'command': command,
                'group': group,
                'sendEnter': sendEnter,
              });
              current = [
                QuickCommand(
                  index: 0,
                  name: name,
                  command: command,
                  group: group,
                  sendEnter: sendEnter,
                ),
              ];
              return const CoreWriteResult(ok: true, id: '0');
            },
      ),
      const Size(1400, 900),
    );
    await tester.tap(find.text('New snippet'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.descendant(
        of: find.byKey(const ValueKey('snippet-name')),
        matching: find.byType(EditableText),
      ),
      'Deploy',
    );
    await tester.enterText(
      find.descendant(
        of: find.byKey(const ValueKey('snippet-command')),
        matching: find.byType(EditableText),
      ),
      'git pull && deploy',
    );
    await tester.enterText(
      find.descendant(
        of: find.byKey(const ValueKey('snippet-group')),
        matching: find.byType(EditableText),
      ),
      'release',
    );
    await tester.tap(find.byKey(const ValueKey('snippet-save')));
    await tester.pumpAndSettle();
    expect(saved.single['index'], -1);
    expect(saved.single['name'], 'Deploy');
    expect(saved.single['command'], 'git pull && deploy');
    expect(saved.single['group'], 'release');
    expect(saved.single['sendEnter'], isTrue);
    expect(find.text('Deploy'), findsOneWidget);
  });

  testWidgets('the editor deletes an existing snippet through its callback', (
    tester,
  ) async {
    var deleted = 0;
    await _pumpAt(
      tester,
      SnippetEditor(
        snippet: _nginx,
        onSave: ({
          required index,
          required name,
          required command,
          required group,
          required sendEnter,
        }) async => null,
        onDelete: (snippet) async {
          deleted = snippet.index;
          return null;
        },
        onClose: () {},
      ),
      const Size(900, 800),
    );
    await tester.tap(find.byKey(const ValueKey('snippet-delete')));
    await tester.pumpAndSettle();
    expect(deleted, 0);
  });

  testWidgets('wide windows reflow snippet cards into two columns', (
    tester,
  ) async {
    await _pumpAt(
      tester,
      SnippetsScreen(loadSnippets: () async => const [_nginx, _deploy]),
      const Size(1600, 1000),
    );
    expect(tester.takeException(), isNull);
    final first = find.byKey(const ValueKey('snippet-0'));
    final second = find.byKey(const ValueKey('snippet-1'));
    // Same run => side by side, and neither card is the full window width.
    expect(tester.getTopLeft(first).dy, tester.getTopLeft(second).dy);
    expect(
      tester.getTopLeft(second).dx,
      greaterThan(tester.getTopLeft(first).dx),
    );
    expect(tester.getSize(first).width, lessThan(800));
  });

  testWidgets('narrow windows use one column and a full-width editor', (
    tester,
  ) async {
    await _pumpAt(
      tester,
      SnippetsScreen(loadSnippets: () async => const [_nginx, _deploy]),
      const Size(600, 800),
    );
    expect(tester.takeException(), isNull);
    final first = find.byKey(const ValueKey('snippet-0'));
    final second = find.byKey(const ValueKey('snippet-1'));
    expect(tester.getTopLeft(first).dx, tester.getTopLeft(second).dx);
    expect(
      tester.getTopLeft(second).dy,
      greaterThan(tester.getTopLeft(first).dy),
    );

    await tester.tap(first);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('snippet-command')), findsOneWidget);
    // The editor owns the page instead of sitting in a 340px drawer.
    expect(tester.getSize(find.byType(SnippetEditor)).width, greaterThan(500));
    expect(tester.takeException(), isNull);

    await tester.tap(find.byIcon(LucideIcons.x));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('snippet-0')), findsOneWidget);
  });

  testWidgets('right click edits, copies and deletes a snippet', (
    tester,
  ) async {
    final clipboard = _captureClipboard(tester);
    var current = const [_nginx, _deploy];
    var deleted = -1;
    await _pumpAt(
      tester,
      SnippetsScreen(
        loadSnippets: () async => current,
        deleteSnippet: (index) async {
          deleted = index;
          current = const [_deploy];
          return const CoreWriteResult(ok: true);
        },
      ),
      const Size(1400, 900),
    );

    await _rightClick(tester, find.byKey(const ValueKey('snippet-0')));
    expect(find.text('Edit'), findsOneWidget);
    expect(find.text('Copy command'), findsOneWidget);
    expect(find.text('Delete'), findsOneWidget);

    await tester.tap(find.text('Copy command'));
    await tester.pumpAndSettle();
    expect(clipboard, ['sudo nginx -s reload']);

    await _rightClick(tester, find.byKey(const ValueKey('snippet-0')));
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(deleted, 0);
    expect(find.text('Reload nginx'), findsNothing);
    expect(find.text('Deploy'), findsOneWidget);
  });

  testWidgets('right clicking blank space refreshes the snippet list', (
    tester,
  ) async {
    var loads = 0;
    await _pumpAt(
      tester,
      SnippetsScreen(
        loadSnippets: () async {
          loads++;
          return const [_nginx];
        },
      ),
      const Size(1400, 900),
    );
    await tester.tapAt(const Offset(400, 700), buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    expect(find.text('Refresh'), findsOneWidget);
    expect(find.text('Copy command'), findsNothing);
    await tester.tap(find.text('Refresh'));
    await tester.pumpAndSettle();
    expect(loads, 2);
  });

  testWidgets('a 900x700 window keeps the cards and the drawer usable', (
    tester,
  ) async {
    await _pumpAt(
      tester,
      SnippetsScreen(loadSnippets: () async => const [_nginx, _deploy]),
      const Size(900, 700),
    );
    expect(tester.takeException(), isNull);
    await tester.tap(find.byKey(const ValueKey('snippet-0')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('snippet-command')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the editor draft survives crossing the narrow breakpoint', (
    tester,
  ) async {
    final saved = <Map<String, Object?>>[];
    await _pumpAt(
      tester,
      SnippetsScreen(
        loadSnippets: () async => const [_nginx, _deploy],
        saveSnippet:
            ({
              required index,
              required name,
              required command,
              required group,
              required sendEnter,
            }) async {
              saved.add({
                'index': index,
                'name': name,
                'command': command,
                'group': group,
                'sendEnter': sendEnter,
              });
              return const CoreWriteResult(ok: true);
            },
      ),
      const Size(1400, 900),
    );
    await tester.tap(find.byKey(const ValueKey('snippet-0')));
    await tester.pumpAndSettle();

    Finder field(String key) => find.descendant(
      of: find.byKey(ValueKey(key)),
      matching: find.byType(EditableText),
    );
    String fieldText(String key) =>
        tester.widget<EditableText>(field(key)).controller.text;
    bool sendEnter() => tester
        .widget<XtSwitch>(find.byKey(const ValueKey('snippet-send-enter')))
        .value;

    await tester.enterText(field('snippet-name'), 'Reload nginx (draft)');
    await tester.enterText(field('snippet-command'), 'nginx -t');
    await tester.enterText(field('snippet-group'), 'ops-draft');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('snippet-send-enter')));
    await tester.pumpAndSettle();
    expect(sendEnter(), isFalse);

    // Side drawer (>=720) -> full-page editor (<720): the mounted editor must
    // be reparented, keeping the unsaved name / command / group / send-enter.
    tester.view.physicalSize = const Size(600, 800);
    await tester.pumpAndSettle();
    expect(find.byType(SnippetEditor), findsOneWidget);
    expect(fieldText('snippet-name'), 'Reload nginx (draft)');
    expect(fieldText('snippet-command'), 'nginx -t');
    expect(fieldText('snippet-group'), 'ops-draft');
    expect(sendEnter(), isFalse);

    // Full page -> side drawer: the same draft comes back, and saving then
    // persists those values instead of the stored snippet.
    tester.view.physicalSize = const Size(1400, 900);
    await tester.pumpAndSettle();
    expect(fieldText('snippet-name'), 'Reload nginx (draft)');
    expect(sendEnter(), isFalse);
    await tester.tap(find.byKey(const ValueKey('snippet-save')));
    await tester.pumpAndSettle();
    expect(saved.single['index'], 0);
    expect(saved.single['name'], 'Reload nginx (draft)');
    expect(saved.single['command'], 'nginx -t');
    expect(saved.single['group'], 'ops-draft');
    expect(saved.single['sendEnter'], isFalse);
    expect(tester.takeException(), isNull);
  });
}
