import 'package:flutter/gestures.dart' show PointerDeviceKind, kSecondaryButton;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shadcn_flutter/shadcn_flutter.dart';
import 'package:xenterm_app/bridge/native_bridge.dart';
import 'package:xenterm_app/screens/keychain/keychain_screen.dart';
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

Future<TestGesture> _hoverCard(WidgetTester tester, String key) async {
  final hover = await tester.createGesture(kind: PointerDeviceKind.mouse);
  await hover.addPointer(location: Offset.zero);
  await tester.pump();
  await hover.moveTo(tester.getCenter(find.byKey(ValueKey(key))));
  await tester.pumpAndSettle();
  return hover;
}

const _fileKey = KeyInfo(
  sessionId: 'h1',
  sessionName: 'gateway',
  host: '10.0.0.2',
  user: 'root',
  source: 'file',
  path: 'id_ed25519',
  fullPath: '/home/root/.ssh/id_ed25519',
  keyType: 'ssh-ed25519',
  fingerprint: 'SHA256:abc',
  status: 'available',
);

const _inlineKey = KeyInfo(
  sessionId: 'h2',
  sessionName: 'locked-host',
  host: '10.0.0.3',
  user: 'root',
  source: 'inline',
  path: '',
  fullPath: '',
  keyType: '',
  fingerprint: '',
  status: 'locked',
);

void main() {
  testWidgets('keychain lists only metadata and its real state', (
    tester,
  ) async {
    await _pumpAt(
      tester,
      KeychainScreen(loadKeys: () async => const [_fileKey, _inlineKey]),
      const Size(1400, 900),
    );
    expect(find.text('id_ed25519'), findsOneWidget);
    expect(find.text('ED25519'), findsOneWidget);
    expect(find.textContaining('SHA256:abc'), findsOneWidget);
    expect(find.text('Pasted key'), findsOneWidget);
    expect(find.textContaining('Encrypted key'), findsOneWidget);
  });

  testWidgets('a key can be repointed and removed inline', (tester) async {
    String? updatedOld;
    String? updatedNew;
    String? deleted;
    var keys = const [_fileKey];
    await _pumpAt(
      tester,
      KeychainScreen(
        loadKeys: () async => keys,
        updateKey: ({required oldPath, required newPath}) async {
          updatedOld = oldPath;
          updatedNew = newPath;
          keys = const [];
          return const CoreWriteResult(ok: true);
        },
        deleteKey: (path) async {
          deleted = path;
          keys = const [];
          return const CoreWriteResult(ok: true);
        },
      ),
      const Size(1400, 900),
    );

    final hover = await _hoverCard(tester, 'key-h1');
    await tester.tap(find.byKey(const ValueKey('key-edit-h1')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('key-path')),
      '/home/root/.ssh/id_new',
    );
    await tester.tap(find.byKey(const ValueKey('key-save')));
    await tester.pumpAndSettle();
    expect(
      (updatedOld, updatedNew),
      ('/home/root/.ssh/id_ed25519', '/home/root/.ssh/id_new'),
    );

    await hover.removePointer();
    await tester.pump();

    // Reload brings the key back above; remove it through the inline confirm.
    keys = const [_fileKey];
    await tester.pumpWidget(
      _app(
        KeychainScreen(
          key: UniqueKey(),
          loadKeys: () async => keys,
          deleteKey: (path) async {
            deleted = path;
            keys = const [];
            return const CoreWriteResult(ok: true);
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    final hover2 = await _hoverCard(tester, 'key-h1');
    await tester.tap(find.byKey(const ValueKey('key-delete-h1')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('key-delete-confirm')), findsOne);
    await tester.tap(find.byKey(const ValueKey('key-delete-confirm')));
    await tester.pumpAndSettle();
    expect(deleted, '/home/root/.ssh/id_ed25519');
    await hover2.removePointer();
    await tester.pump();
  });

  testWidgets('the empty keychain explains how keys appear', (tester) async {
    await _pumpAt(
      tester,
      KeychainScreen(loadKeys: () async => const []),
      const Size(1400, 900),
    );
    expect(find.text('No SSH keys yet'), findsOneWidget);
  });

  testWidgets('narrow cards drop the hover copy chip instead of overflowing', (
    tester,
  ) async {
    await _pumpAt(
      tester,
      KeychainScreen(loadKeys: () async => const [_fileKey]),
      const Size(600, 800),
    );
    final hover = await _hoverCard(tester, 'key-h1');
    expect(find.byKey(const ValueKey('key-copy-h1')), findsNothing);
    expect(find.byKey(const ValueKey('key-edit-h1')), findsOneWidget);
    expect(find.byKey(const ValueKey('key-delete-h1')), findsOneWidget);
    expect(tester.takeException(), isNull);
    await hover.removePointer();
    await tester.pump();
  });

  testWidgets('right click copies the fingerprint/path and deletes a key', (
    tester,
  ) async {
    final clipboard = _captureClipboard(tester);
    String? deleted;
    await _pumpAt(
      tester,
      KeychainScreen(
        loadKeys: () async => const [_fileKey],
        deleteKey: (path) async {
          deleted = path;
          return const CoreWriteResult(ok: true);
        },
      ),
      const Size(1400, 900),
    );

    await _rightClick(tester, find.byKey(const ValueKey('key-h1')));
    expect(find.text('Copy fingerprint'), findsOneWidget);
    expect(find.text('Copy path'), findsOneWidget);
    expect(find.text('Delete'), findsOneWidget);
    expect(find.text('Refresh'), findsOneWidget);

    await tester.tap(find.text('Copy fingerprint'));
    await tester.pumpAndSettle();
    expect(clipboard, ['SHA256:abc']);

    await _rightClick(tester, find.byKey(const ValueKey('key-h1')));
    await tester.tap(find.text('Copy path'));
    await tester.pumpAndSettle();
    expect(clipboard, ['SHA256:abc', '/home/root/.ssh/id_ed25519']);

    // Delete still goes through the inline confirmation bar.
    await _rightClick(tester, find.byKey(const ValueKey('key-h1')));
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('key-delete-confirm')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('key-delete-confirm')));
    await tester.pumpAndSettle();
    expect(deleted, '/home/root/.ssh/id_ed25519');
  });

  testWidgets('right clicking blank space refreshes the key list', (
    tester,
  ) async {
    var loads = 0;
    await _pumpAt(
      tester,
      KeychainScreen(
        loadKeys: () async {
          loads++;
          return const [_fileKey];
        },
      ),
      const Size(1400, 900),
    );
    await tester.tapAt(const Offset(700, 700), buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    expect(find.text('Refresh'), findsOneWidget);
    expect(find.text('Copy fingerprint'), findsNothing);
    await tester.tap(find.text('Refresh'));
    await tester.pumpAndSettle();
    expect(loads, 2);
  });

  testWidgets('a 900x700 window fits the key cards without overflow', (
    tester,
  ) async {
    await _pumpAt(
      tester,
      KeychainScreen(loadKeys: () async => const [_fileKey, _inlineKey]),
      const Size(900, 700),
    );
    expect(tester.takeException(), isNull);
    expect(find.text('id_ed25519'), findsOneWidget);
    expect(find.text('Pasted key'), findsOneWidget);
  });
}
