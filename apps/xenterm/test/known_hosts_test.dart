import 'package:flutter/gestures.dart' show PointerDeviceKind, kSecondaryButton;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shadcn_flutter/shadcn_flutter.dart';
import 'package:xenterm_app/bridge/native_bridge.dart';
import 'package:xenterm_app/screens/known_hosts/known_hosts_screen.dart';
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

const _host = KnownHost(
  id: 'example.test:2222',
  keyType: 'ssh-ed25519',
  fingerprint: 'SHA256:abc123',
);

void main() {
  testWidgets('known hosts load real entries and can be forgotten', (
    tester,
  ) async {
    var hosts = <KnownHost>[_host];
    String? deleted;
    await _pumpAt(
      tester,
      KnownHostsScreen(
        loadHosts: () async => hosts,
        deleteHost: (id) async {
          deleted = id;
          hosts = [];
          return const CoreWriteResult(ok: true);
        },
      ),
      const Size(1400, 900),
    );
    expect(find.text('example.test:2222'), findsOneWidget);
    expect(find.text('ED25519'), findsOneWidget);
    expect(find.text('SHA256:abc123'), findsOneWidget);

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer();
    await mouse.moveTo(
      tester.getCenter(
        find.byKey(const ValueKey('known-host-example.test:2222')),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('known-host-remove-example.test:2222')),
    );
    await tester.pumpAndSettle();
    expect(deleted, 'example.test:2222');
    expect(find.text('No known hosts yet'), findsOneWidget);
  });

  testWidgets('the empty store shows an honest empty state', (tester) async {
    await _pumpAt(
      tester,
      KnownHostsScreen(loadHosts: () async => const []),
      const Size(1400, 900),
    );
    expect(find.text('No known hosts yet'), findsOneWidget);
  });

  testWidgets('narrow cards keep the two-line summary and hide the badge', (
    tester,
  ) async {
    await _pumpAt(
      tester,
      KnownHostsScreen(loadHosts: () async => const [_host]),
      const Size(600, 800),
    );
    expect(tester.takeException(), isNull);
    // Host id and fingerprint are the two lines; the algorithm badge folds
    // away so the identity never collides with the trailing action.
    expect(find.text('example.test:2222'), findsOneWidget);
    expect(find.text('SHA256:abc123'), findsOneWidget);
    expect(find.text('ED25519'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('right click copies the fingerprint and forgets the host', (
    tester,
  ) async {
    final clipboard = _captureClipboard(tester);
    var hosts = <KnownHost>[_host];
    String? deleted;
    await _pumpAt(
      tester,
      KnownHostsScreen(
        loadHosts: () async => hosts,
        deleteHost: (id) async {
          deleted = id;
          hosts = [];
          return const CoreWriteResult(ok: true);
        },
      ),
      const Size(1400, 900),
    );

    await _rightClick(
      tester,
      find.byKey(const ValueKey('known-host-example.test:2222')),
    );
    expect(find.text('Copy fingerprint'), findsOneWidget);
    expect(find.text('Delete'), findsOneWidget);
    expect(find.text('Refresh'), findsOneWidget);

    await tester.tap(find.text('Copy fingerprint'));
    await tester.pumpAndSettle();
    expect(clipboard, ['SHA256:abc123']);

    await _rightClick(
      tester,
      find.byKey(const ValueKey('known-host-example.test:2222')),
    );
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(deleted, 'example.test:2222');
    expect(find.text('No known hosts yet'), findsOneWidget);
  });

  testWidgets('right clicking blank space refreshes the known hosts list', (
    tester,
  ) async {
    var loads = 0;
    await _pumpAt(
      tester,
      KnownHostsScreen(
        loadHosts: () async {
          loads++;
          return const [_host];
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

  testWidgets('a 900x700 window fits the host cards without overflow', (
    tester,
  ) async {
    await _pumpAt(
      tester,
      KnownHostsScreen(loadHosts: () async => const [_host]),
      const Size(900, 700),
    );
    expect(tester.takeException(), isNull);
    expect(find.text('example.test:2222'), findsOneWidget);
  });
}
