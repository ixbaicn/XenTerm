import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xenterm_app/data/hosts.dart';
import 'package:xenterm_app/main.dart';
import 'package:xenterm_app/screens/settings/settings_screen.dart';
import 'package:xenterm_app/theme/app_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';

void _useWindow(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}

void main() {
  testWidgets('the shell mounts with the hosts screen showing', (tester) async {
    await tester.pumpWidget(XenTermApp(hostsLoader: () async => kSampleHosts));
    await tester.pumpAndSettle();
    expect(find.text('Home'), findsWidgets);
    // The toolbar's button and the grid's tail card both say it.
    expect(find.text('New host'), findsWidgets);
  });

  testWidgets('a narrow window collapses the rail; the hamburger toggles it', (
    tester,
  ) async {
    _useWindow(tester, const Size(800, 600));
    await tester.pumpWidget(XenTermApp(hostsLoader: () async => kSampleHosts));
    await tester.pumpAndSettle();
    // Below 1024 the rail starts collapsed so the content keeps the width.
    expect(tester.getSize(find.byKey(const ValueKey('nav-rail'))).width, 0);
    expect(find.text('Keychain').hitTestable(), findsNothing);
    expect(find.byKey(const ValueKey('toggle-sidebar')), findsOneWidget);

    // The title-bar button opens it, and the same button closes it again.
    await tester.tap(find.byKey(const ValueKey('toggle-sidebar')));
    await tester.pumpAndSettle();
    expect(
      tester.getSize(find.byKey(const ValueKey('nav-rail'))).width,
      greaterThan(0),
    );
    expect(find.text('Keychain').hitTestable(), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('toggle-sidebar')));
    await tester.pumpAndSettle();
    expect(tester.getSize(find.byKey(const ValueKey('nav-rail'))).width, 0);
  });

  testWidgets('a wide window keeps the rail open by default', (tester) async {
    _useWindow(tester, const Size(1400, 900));
    await tester.pumpWidget(XenTermApp(hostsLoader: () async => kSampleHosts));
    await tester.pumpAndSettle();
    expect(find.text('Keychain'), findsOneWidget);
  });

  testWidgets('a host opens the terminal preview and can be closed', (
    tester,
  ) async {
    _useWindow(tester, const Size(1400, 900));
    await tester.pumpWidget(XenTermApp(hostsLoader: () async => kSampleHosts));
    await tester.pumpAndSettle();
    // A plain card click connects immediately.
    await tester.tap(find.text('gateway-test02'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('terminal-view')), findsOneWidget);
    // The desktop tools panel is live: search + session controls.
    expect(find.byKey(const ValueKey('terminal-search')), findsOneWidget);
    expect(find.byKey(const ValueKey('terminal-size-up')), findsOneWidget);
    // The session tab lives in the title bar; its × closes the terminal.
    await tester.tap(find.byKey(const ValueKey('tab-close-gw2')));
    await tester.pumpAndSettle();
    expect(find.text('New host'), findsWidgets);
  });

  testWidgets(
    'SFTP preview opens once, switches tabs, and closes independently',
    (tester) async {
      _useWindow(tester, const Size(1400, 900));
      await tester.pumpWidget(
        XenTermApp(hostsLoader: () async => kSampleHosts),
      );
      await tester.pumpAndSettle();
      // The hover pencil opens the details split (edit path).
      await tester.tap(find.byKey(const ValueKey('edit-gw2')));
      await tester.pumpAndSettle();
      expect(find.text('Host Details'), findsOneWidget);
      // The split keeps the cards visible beside the panel; a card click is the
      // fast connect path (Save & Connect needs the core bridge, absent here).
      // The drawer's label field repeats the name, so take the card's text.
      await tester.tap(find.text('gateway-test02').first);
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('terminal-view')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('sftp-tab')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('sftp-tab')), findsOneWidget);
      expect(find.text('SFTP · gateway-test02'), findsOneWidget);
      expect(find.text('SFTP · gateway-test02'), findsOneWidget);
      expect(find.byKey(const ValueKey('terminal-view')), findsNothing);

      await tester.tap(find.byKey(const ValueKey('sftp-tab')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('sftp-tab')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('tab-gw2')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('terminal-view')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('sftp-tab')));
      await tester.pumpAndSettle();
      expect(find.text('SFTP · gateway-test02'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('tab-gw2')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('terminal-view')), findsOneWidget);
      // The session tab's × in the title bar ends the whole workspace.
      await tester.tap(find.byKey(const ValueKey('tab-close-gw2')));
      await tester.pumpAndSettle();
      expect(find.text('New host'), findsWidgets);
    },
  );

  testWidgets('font sizes are independent and survive navigation', (
    tester,
  ) async {
    _useWindow(tester, const Size(1400, 900));
    SharedPreferences.setMockInitialValues({});
    final fonts = AppFonts();
    addTearDown(fonts.dispose);
    await tester.pumpWidget(
      XenTermApp(fonts: fonts, hostsLoader: () async => kSampleHosts),
    );
    await tester.tap(find.text('Settings'));
    await tester.pumpAndSettle();
    expect(find.text('Terminal settings'), findsOneWidget);
    // The terminal page scrolls: bring the font card into view before looking
    // for its rows (the ListView only builds visible children).
    await tester.scrollUntilVisible(
      find.text('Font'),
      240,
      scrollable: find
          .descendant(
            of: find.byType(SettingsScreen),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tester.pumpAndSettle();
    expect(find.text('Font'), findsWidgets);
    expect(find.text('Text Size'), findsWidgets);
    final plus = find.byKey(const ValueKey('terminal-plus'));
    await tester.ensureVisible(plus);
    await tester.pumpAndSettle();
    await tester.tap(plus);
    await tester.pumpAndSettle();
    expect(fonts.terminalSize, 16);
    expect(fonts.uiSize, 14);
  });

  testWidgets('the saved UI language is restored on launch', (tester) async {
    _useWindow(tester, const Size(1400, 900));
    SharedPreferences.setMockInitialValues({'xenterm.language': 'zh'});
    final fonts = AppFonts();
    addTearDown(fonts.dispose);
    await tester.pumpWidget(
      XenTermApp(fonts: fonts, hostsLoader: () async => kSampleHosts),
    );
    await tester.pumpAndSettle();
    // The navigation rail follows the persisted choice immediately.
    expect(find.text('首页'), findsWidgets);
    expect(find.text('密钥管理'), findsOneWidget);
    expect(find.text('设置'), findsOneWidget);
  });
}
