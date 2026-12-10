import 'package:flutter/gestures.dart' show PointerDeviceKind, kSecondaryButton;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shadcn_flutter/shadcn_flutter.dart'
    show SelectableText, ShadcnApp, ThemeData;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xenterm_app/bridge/native_bridge.dart' show CoreSettings;
import 'package:xenterm_app/data/hosts.dart';
import 'package:xenterm_app/main.dart';
import 'package:xenterm_app/platform/platform.dart';
import 'package:xenterm_app/screens/settings/settings_screen.dart';
import 'package:xenterm_app/shell/root_shell.dart';
import 'package:xenterm_app/terminal/core_settings.dart';
import 'package:xenterm_app/theme/app_fonts.dart';
import 'package:xenterm_app/theme/app_theme.dart';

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

  testWidgets('mobile: the rail is an overlay drawer that closes on select', (
    tester,
  ) async {
    debugPlatformOverride = true;
    addTearDown(() => debugPlatformOverride = null);
    _useWindow(tester, const Size(390, 844));
    await tester.pumpWidget(XenTermApp(hostsLoader: () async => kSampleHosts));
    await tester.pumpAndSettle();

    // Closed by default: no persistent rail squeezes the terminal width.
    expect(find.byKey(const ValueKey('mobile-rail-drawer')), findsNothing);

    await tester.tap(find.byKey(const ValueKey('toggle-sidebar')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('mobile-rail-drawer')), findsOneWidget);
    expect(find.byKey(const ValueKey('mobile-rail-scrim')), findsOneWidget);
    expect(find.text('Keychain').hitTestable(), findsOneWidget);

    // Choosing a destination dismisses the drawer and its scrim.
    await tester.tap(find.text('Keychain').hitTestable());
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('mobile-rail-drawer')), findsNothing);
    expect(find.byKey(const ValueKey('mobile-rail-scrim')), findsNothing);
  });

  testWidgets('mobile: tapping the terminal keeps the IME focused', (
    tester,
  ) async {
    debugPlatformOverride = true;
    addTearDown(() => debugPlatformOverride = null);
    _useWindow(tester, const Size(390, 844));
    await tester.pumpWidget(XenTermApp(hostsLoader: () async => kSampleHosts));
    await tester.pumpAndSettle();
    await tester.tap(find.text('gateway-test02'));
    await tester.pumpAndSettle();

    final ime = find.byKey(const ValueKey('terminal-ime-field'));
    expect(ime, findsOneWidget);

    // A completed tap (press + release) must leave the IME as the primary
    // focus; grabbing the terminal's hardware-key focus node instead would
    // close the platform input connection right after opening it.
    final view = tester.getTopLeft(find.byKey(const ValueKey('terminal-view')));
    // A corner of the grid, clear of the centred "bridge unavailable" card.
    await tester.tapAt(view + const Offset(24, 140));
    await tester.pumpAndSettle();
    final focus = tester.binding.focusManager.primaryFocus;
    expect(focus?.debugLabel, 'terminal-ime');
  });

  testWidgets('mobile: tapping the scrim closes the drawer', (tester) async {
    debugPlatformOverride = true;
    addTearDown(() => debugPlatformOverride = null);
    _useWindow(tester, const Size(390, 844));
    await tester.pumpWidget(XenTermApp(hostsLoader: () async => kSampleHosts));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('toggle-sidebar')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('mobile-rail-drawer')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('mobile-rail-scrim')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('mobile-rail-drawer')), findsNothing);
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
      await _hoverTap(tester, find.byKey(const ValueKey('edit-gw2')));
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

  testWidgets('the startup update banner shows the release URL as selectable', (
    tester,
  ) async {
    _useWindow(tester, const Size(1400, 900));
    SharedPreferences.setMockInitialValues({});
    final fonts = AppFonts();
    addTearDown(fonts.dispose);
    final settings = CoreSettingsController()
      ..settings = const CoreSettings()
      ..loaded = true;
    addTearDown(settings.dispose);
    const url = 'https://github.com/ixbaicn/XenTerm/releases/tag/v9.9.9';
    await tester.pumpWidget(
      ShadcnApp(
        theme: ThemeData(colorScheme: xtDarkScheme()),
        home: RootShell(
          lightTheme: false,
          onThemeChanged: (_) {},
          fonts: fonts,
          settings: settings,
          hostsLoader: () async => kSampleHosts,
          checkForUpdate: () async => {
            'ok': true,
            'available': true,
            'latest': '9.9.9',
            'url': url,
            'message': 'A newer version is available',
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining(url), findsOneWidget);
    // The URL must be selectable/copyable, not plain body text.
    expect(find.byType(SelectableText), findsOneWidget);
    expect(find.text('Dismiss'), findsOneWidget);
    await tester.tap(find.text('Dismiss'));
    await tester.pumpAndSettle();
    expect(find.textContaining(url), findsNothing);
  });

  testWidgets('Close all restores the automatic rail state', (tester) async {
    _useWindow(tester, const Size(1400, 900));
    await tester.pumpWidget(XenTermApp(hostsLoader: () async => kSampleHosts));
    await tester.pumpAndSettle();

    Future<void> openHost(String label) async {
      await tester.tap(find.text(label).first);
      await tester.pumpAndSettle();
    }

    // Opening a session collapses the rail; get back Home to open the next one.
    Future<void> backHome() async {
      await tester.tap(find.byKey(const ValueKey('toggle-sidebar')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Home'));
      await tester.pumpAndSettle();
    }

    await openHost('gateway-test02');
    await backHome();
    await openHost('NanoPi-R3S（物联网小主机）');
    await backHome();
    await openHost('开发机');
    expect(find.byKey(const ValueKey('tab-gw2')), findsOneWidget);
    expect(find.byKey(const ValueKey('tab-nanopi')), findsOneWidget);
    expect(find.byKey(const ValueKey('tab-dev-box')), findsOneWidget);
    expect(tester.getSize(find.byKey(const ValueKey('nav-rail'))).width, 0);

    // Select the first tab and close every tab from its context menu.
    await tester.tap(find.byKey(const ValueKey('tab-gw2')));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('tab-gw2')),
      buttons: kSecondaryButton,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Close all'));
    await tester.pumpAndSettle();

    expect(find.text('New host'), findsWidgets);
    // With the workspace empty again the wide window re-opens the rail even
    // though the first close had already cleared the active tab.
    expect(
      tester.getSize(find.byKey(const ValueKey('nav-rail'))).width,
      greaterThan(0),
    );
  });
}

/// Hover-only actions (edit pencils, group buttons) are wrapped in
/// `IgnorePointer` while transparent so a click meant for the row underneath
/// cannot hit them. A test that wants to use one must hover first, exactly like
/// a real pointer.
Future<void> _hoverTap(WidgetTester tester, Finder finder) async {
  final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
  await gesture.addPointer(location: Offset.zero);
  try {
    await gesture.moveTo(tester.getCenter(finder));
    await tester.pumpAndSettle();
    await tester.tap(finder);
    await tester.pumpAndSettle();
  } finally {
    // Detach immediately: a second hover in the same test must add a fresh
    // pointer, and the mouse tracker asserts that the last event for the
    // device was a removal.
    await gesture.removePointer();
  }
}
