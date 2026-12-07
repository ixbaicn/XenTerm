import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shadcn_flutter/shadcn_flutter.dart';
import 'package:xenterm_app/data/hosts.dart';
import 'package:xenterm_app/shell/title_bar.dart';
import 'package:xenterm_app/theme/app_theme.dart';

const _hosts = <Host>[
  Host(id: 'h1', label: 'alpha', address: '10.0.0.1'),
  Host(id: 'h2', label: 'beta', address: '10.0.0.2'),
  Host(id: 'h3', label: 'gamma', address: '10.0.0.3'),
];

Future<void> _pumpBar(
  WidgetTester tester, {
  required double width,
  List<Host> hosts = _hosts,
  String? activeHostId = 'h1',
  ValueChanged<String>? onSelectHost,
  ValueChanged<String>? onCloseHost,
  VoidCallback? onToggleSftp,
  VoidCallback? onToggleSidebar,
}) async {
  tester.view.physicalSize = Size(width, 200);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
  await tester.pumpWidget(
    ShadcnApp(
      theme: ThemeData(colorScheme: xtDarkScheme()),
      home: Scaffold(
        child: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: width,
            height: 50,
            child: TitleBar(
              macOS: false,
              openHosts: hosts,
              activeHostId: activeHostId,
              onSelectHost: onSelectHost,
              onCloseHost: onCloseHost,
              onToggleSftp: onToggleSftp,
              onToggleSidebar: onToggleSidebar,
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('600px: the tab strip scrolls and the SFTP pill collapses', (
    tester,
  ) async {
    await _pumpBar(tester, width: 600);
    expect(tester.takeException(), isNull);

    // Every open tab is still built, but the strip is horizontally scrollable.
    expect(find.byKey(const ValueKey('tab-scroll')), findsOneWidget);
    expect(find.byKey(const ValueKey('tab-h1')), findsOneWidget);
    expect(find.byKey(const ValueKey('tab-h3')), findsOneWidget);
    // Secondary chrome is out of the bar; the action stays in the tab menu.
    expect(find.byKey(const ValueKey('sftp-tab')), findsNothing);
    // The window controls never scroll away.
    final close = tester.getRect(find.byKey(const ValueKey('window-close')));
    expect(close.right, lessThanOrEqualTo(600));
    expect(close.top, greaterThanOrEqualTo(0));
  });

  testWidgets('1400px: the labelled SFTP pill and a plain tab row', (
    tester,
  ) async {
    await _pumpBar(tester, width: 1400);
    expect(find.byKey(const ValueKey('sftp-tab')), findsOneWidget);
    expect(find.text('SFTP'), findsOneWidget);
    expect(find.byKey(const ValueKey('tab-scroll')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('tab right-click: Close others / Close all / Toggle SFTP', (
    tester,
  ) async {
    final closed = <String>[];
    var sftpToggles = 0;
    await _pumpBar(
      tester,
      width: 1400,
      onCloseHost: closed.add,
      onToggleSftp: () => sftpToggles++,
    );

    await tester.tap(
      find.byKey(const ValueKey('tab-h1')),
      buttons: kSecondaryButton,
    );
    await tester.pumpAndSettle();
    expect(find.text('Close'), findsOneWidget);
    expect(find.text('Close others'), findsOneWidget);
    expect(find.text('Close all'), findsOneWidget);
    expect(find.text('Toggle SFTP'), findsOneWidget);

    await tester.tap(find.text('Close others'));
    await tester.pumpAndSettle();
    expect(closed, ['h2', 'h3']);

    await tester.tap(
      find.byKey(const ValueKey('tab-h1')),
      buttons: kSecondaryButton,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Close all'));
    await tester.pumpAndSettle();
    expect(closed, ['h2', 'h3', 'h1', 'h2', 'h3']);

    await tester.tap(
      find.byKey(const ValueKey('tab-h1')),
      buttons: kSecondaryButton,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Toggle SFTP'));
    await tester.pumpAndSettle();
    expect(sftpToggles, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a tab right-click never selects the tab', (tester) async {
    final selected = <String>[];
    await _pumpBar(
      tester,
      width: 1400,
      onSelectHost: selected.add,
      onCloseHost: (_) {},
    );
    await tester.tap(
      find.byKey(const ValueKey('tab-h2')),
      buttons: kSecondaryButton,
    );
    await tester.pumpAndSettle();
    expect(selected, isEmpty);
    // The menu only offers Toggle SFTP on the active tab; h2 is inactive.
    expect(find.text('Close'), findsOneWidget);
    expect(find.text('Toggle SFTP'), findsOneWidget);
  });
}
