import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shadcn_flutter/shadcn_flutter.dart';
import 'package:xenterm_app/bridge/native_bridge.dart';
import 'package:xenterm_app/l10n/app_language.dart';
import 'package:xenterm_app/screens/settings/settings_screen.dart';
import 'package:xenterm_app/terminal/core_settings.dart';
import 'package:xenterm_app/theme/app_fonts.dart';
import 'package:xenterm_app/theme/app_theme.dart';
import 'package:xenterm_app/widgets/primitives.dart';

Widget _app(Widget child) => ShadcnApp(
  theme: ThemeData(colorScheme: xtDarkScheme()),
  home: Scaffold(child: SizedBox(width: 1200, height: 900, child: child)),
);

/// Pumps the settings screen at a real desktop window size (the app defaults
/// to 1280×720 and the minimum is 940×600) without any fixed inner width.
Future<void> _pumpAtWindow(
  WidgetTester tester,
  Size window, {
  required AppFonts fonts,
  required CoreSettingsController controller,
  Future<String?> Function(Map<String, dynamic>)? saveSettings,
  Future<Map<String, dynamic>> Function({required bool upload})? webdavSync,
  Future<Map<String, dynamic>> Function()? checkForUpdate,
}) async {
  tester.view.physicalSize = window;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    ShadcnApp(
      theme: ThemeData(colorScheme: xtDarkScheme()),
      home: Scaffold(
        child: SettingsScreen(
          lightTheme: false,
          onThemeChanged: (_) {},
          fonts: fonts,
          settings: controller,
          saveSettings: saveSettings ?? (_) async => null,
          webdavSync: webdavSync,
          checkForUpdate: checkForUpdate,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'language menu switches settings labels without changing values',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final fonts = AppFonts();
      addTearDown(fonts.dispose);
      final controller = CoreSettingsController()
        ..settings = const CoreSettings()
        ..loaded = true;
      addTearDown(controller.dispose);
      var language = 'en';
      var savedLanguage = 'en';
      await tester.pumpWidget(
        ShadcnApp(
          theme: ThemeData(colorScheme: xtDarkScheme()),
          home: StatefulBuilder(
            builder: (context, setState) => AppLanguage(
              code: language,
              onChanged: (code) => setState(() {
                language = code;
                savedLanguage = code;
              }),
              child: Scaffold(
                child: SizedBox(
                  width: 1200,
                  height: 900,
                  child: SettingsScreen(
                    lightTheme: false,
                    onThemeChanged: (_) {},
                    fonts: fonts,
                    settings: controller,
                    saveSettings: (_) async => null,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Language'), findsOneWidget);
      await tester.tap(find.text('English'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: find.byType(XtMenuPopup),
          matching: find.text('简体中文'),
        ),
      );
      await tester.pumpAndSettle();

      expect(savedLanguage, 'zh');
      expect(find.text('终端设置'), findsOneWidget);
      expect(find.text('方块'), findsOneWidget);
      // The selection changed the labels, not the stored settings.
      expect(controller.settings.cursorStyle, 'block');
      expect(controller.settings.lineSpacing, 1.0);
    },
  );

  testWidgets('renderer settings save through the core callback', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final fonts = AppFonts();
    addTearDown(fonts.dispose);
    final controller = CoreSettingsController()
      ..settings = const CoreSettings()
      ..loaded = true;
    addTearDown(controller.dispose);
    final saved = <Map<String, dynamic>>[];
    await tester.pumpWidget(
      _app(
        SettingsScreen(
          lightTheme: false,
          onThemeChanged: (_) {},
          fonts: fonts,
          settings: controller,
          saveSettings: (values) async {
            saved.add(values);
            return null;
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Terminal settings'), findsOneWidget);

    final paddingRow = tester.getRect(
      find.byKey(const ValueKey('setting-padding')),
    );
    await tester.tapAt(Offset(paddingRow.right - 20, paddingRow.center.dy));
    await tester.pumpAndSettle();
    expect(saved.last['padding'], false);

    await tester.tap(find.text('Block'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Bar'));
    await tester.pumpAndSettle();
    expect(saved.last['cursor_style'], 'bar');

    final mouseSwitch = find.descendant(
      of: find.byKey(const ValueKey('setting-mouse-tracking')),
      matching: find.byType(XtSwitch),
    );
    await tester.ensureVisible(mouseSwitch);
    await tester.pumpAndSettle();
    await tester.tap(mouseSwitch);
    await tester.pumpAndSettle();
    expect(saved.last['mouse_tracking'], false);

    await tester.tap(find.text('Logs'));
    await tester.pumpAndSettle();
    expect(find.text('Session logs'), findsOneWidget);
    final logsRow = tester.getRect(
      find.byKey(const ValueKey('setting-session-logs')),
    );
    await tester.tapAt(Offset(logsRow.right - 20, logsRow.center.dy));
    await tester.pumpAndSettle();
    expect(saved.last['session_logs'], true);
    expect(find.textContaining('app data folder'), findsOneWidget);
  });

  testWidgets('MCP permissions save through the core callback', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final fonts = AppFonts();
    addTearDown(fonts.dispose);
    final controller = CoreSettingsController()
      ..settings = const CoreSettings()
      ..loaded = true;
    addTearDown(controller.dispose);
    final saved = <Map<String, dynamic>>[];
    await tester.pumpWidget(
      _app(
        SettingsScreen(
          lightTheme: false,
          onThemeChanged: (_) {},
          fonts: fonts,
          settings: controller,
          saveSettings: (values) async {
            saved.add(values);
            return null;
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('MCP').last);
    await tester.pumpAndSettle();
    expect(find.text('MCP server'), findsOneWidget);

    final enableRow = tester.getRect(
      find.byKey(const ValueKey('setting-mcp-enabled')),
    );
    await tester.tapAt(Offset(enableRow.right - 20, enableRow.center.dy));
    await tester.pumpAndSettle();
    expect(saved.last['mcp_enabled'], true);

    await tester.tap(find.text('Restricted'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Full access'));
    await tester.pumpAndSettle();
    expect(saved.last['mcp_access_mode'], 'full');

    // A profile already in Full mode shows every capability as granted and
    // leaves the individual gates read-only: tapping one must not rewrite the
    // stored restricted preferences.
    final fullController = CoreSettingsController()
      ..settings = const CoreSettings(mcpEnabled: true, mcpAccessMode: 'full')
      ..loaded = true;
    addTearDown(fullController.dispose);
    final fullSaved = <Map<String, dynamic>>[];
    await tester.pumpWidget(
      _app(
        SettingsScreen(
          lightTheme: false,
          onThemeChanged: (_) {},
          fonts: fonts,
          settings: fullController,
          saveSettings: (values) async {
            fullSaved.add(values);
            return null;
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('MCP').last);
    await tester.pumpAndSettle();
    final commandRow = tester.getRect(
      find.byKey(const ValueKey('setting-mcp-commands')),
    );
    await tester.tapAt(Offset(commandRow.right - 20, commandRow.center.dy));
    await tester.pumpAndSettle();
    expect(fullSaved, isEmpty,
        reason: 'Full access must not silently rewrite the stored gates');
  });

  testWidgets('every tab fits the default 1280×720 window', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final fonts = AppFonts();
    addTearDown(fonts.dispose);
    final controller = CoreSettingsController()
      ..settings = const CoreSettings()
      ..loaded = true;
    addTearDown(controller.dispose);
    await _pumpAtWindow(
      tester,
      const Size(1280, 720),
      fonts: fonts,
      controller: controller,
    );

    const tabs = ['Terminal', 'SFTP', 'Logs', 'MCP', 'Sync', 'Shortcuts'];
    const keysPerTab = <String, List<String>>{
      'Terminal': [
        'setting-padding',
        'setting-bold',
        'setting-mouse-tracking',
        'setting-command-bar',
        'terminal-minus',
      ],
      'SFTP': ['setting-sftp-follow', 'setting-download-always-ask'],
      'Logs': ['setting-session-logs'],
      'MCP': [
        'setting-mcp-enabled',
        'setting-mcp-access-mode',
        'setting-mcp-credentials',
      ],
      'Sync': [
        'setting-webdav-enabled',
        'setting-webdav-url',
        'setting-webdav-invalid-certs',
        'setting-webdav-upload',
        'setting-webdav-download',
      ],
      'Shortcuts': [],
    };
    for (final tab in tabs) {
      await tester.tap(find.text(tab).last);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: 'tab $tab overflowed');
      for (final key in keysPerTab[tab]!) {
        final rect = tester.getRect(find.byKey(ValueKey(key)));
        expect(
          rect.right,
          lessThanOrEqualTo(1280),
          reason: '$key is clipped at the window edge on $tab',
        );
        expect(rect.left, greaterThanOrEqualTo(0), reason: key);
      }
      // The value column of every row (dropdown/stepper/switch) is visible.
      expect(
        tester.getRect(find.byType(XtCard).first).width,
        lessThanOrEqualTo(700),
        reason: 'the settings card column exceeds its 700px cap on $tab',
      );
    }
  });

  testWidgets('controls stay visible at the 940×600 minimum window', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final fonts = AppFonts();
    addTearDown(fonts.dispose);
    final controller = CoreSettingsController()
      ..settings = const CoreSettings()
      ..loaded = true;
    addTearDown(controller.dispose);
    await _pumpAtWindow(
      tester,
      const Size(940, 600),
      fonts: fonts,
      controller: controller,
    );
    expect(tester.takeException(), isNull);
    final row = tester.getRect(find.byKey(const ValueKey('setting-padding')));
    expect(row.right, lessThanOrEqualTo(940));
    // The Terminal tab now scrolls at the minimum height, so scroll the font
    // card into view before checking the stepper's edges.
    final plusFinder = find.byKey(const ValueKey('terminal-plus'));
    await tester.scrollUntilVisible(
      plusFinder,
      100,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    final plus = tester.getRect(plusFinder);
    expect(plus.right, lessThanOrEqualTo(940));
    expect(plus.left, greaterThanOrEqualTo(0));
  });

  testWidgets('compact windows use a horizontal tab strip', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final fonts = AppFonts();
    addTearDown(fonts.dispose);
    final controller = CoreSettingsController()
      ..settings = const CoreSettings()
      ..loaded = true;
    addTearDown(controller.dispose);
    await _pumpAtWindow(
      tester,
      const Size(600, 800),
      fonts: fonts,
      controller: controller,
    );
    expect(tester.takeException(), isNull);
    expect(find.text('Sync'), findsWidgets);
    await tester.tap(find.text('Sync').first);
    await tester.pumpAndSettle();
    expect(find.text('WebDAV sync'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('WebDAV sync settings save through the core callback', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final fonts = AppFonts();
    addTearDown(fonts.dispose);
    final controller = CoreSettingsController()
      ..settings = const CoreSettings(webdavHasPassword: true)
      ..loaded = true;
    addTearDown(controller.dispose);
    final saved = <Map<String, dynamic>>[];
    final syncs = <bool>[];
    await _pumpAtWindow(
      tester,
      const Size(1280, 900),
      fonts: fonts,
      controller: controller,
      saveSettings: (values) async {
        saved.add(values);
        return null;
      },
      webdavSync: ({required upload}) async {
        syncs.add(upload);
        return upload
            ? {'ok': true, 'message': 'uploaded connections 3'}
            : {'ok': true, 'message': 'imported 2 · skipped 1'};
      },
    );

    await tester.tap(find.text('Sync').last);
    await tester.pumpAndSettle();
    expect(find.text('WebDAV sync'), findsOneWidget);
    expect(
      find.textContaining('A password is already saved'),
      findsOneWidget,
      reason: 'a stored secret is reported as saved without being prefilled',
    );

    final enableRow = tester.getRect(
      find.byKey(const ValueKey('setting-webdav-enabled')),
    );
    await tester.tapAt(Offset(enableRow.right - 20, enableRow.center.dy));
    await tester.pumpAndSettle();
    expect(saved.last, {'webdav_enabled': true});

    final urlField = find.byKey(const ValueKey('setting-webdav-url'));
    await tester.ensureVisible(urlField);
    await tester.pumpAndSettle();
    await tester.enterText(urlField, 'https://dav.example.com/me');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(saved.last, {'webdav_url': 'https://dav.example.com/me'});

    final passwordField = find.byKey(const ValueKey('setting-webdav-password'));
    await tester.ensureVisible(passwordField);
    await tester.pumpAndSettle();
    await tester.enterText(passwordField, 'synthetic-webdav-secret');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(saved.last['webdav_password'], 'synthetic-webdav-secret');
    expect(
      saved.last['webdav_has_password'],
      isTrue,
      reason: 'the local hint flips to "saved" without the core echoing it',
    );

    // Leaving the password blank must not send an empty secret that replaces
    // the stored one.
    final beforeEmptyPassword = saved.length;
    await tester.enterText(passwordField, '');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(saved.length, beforeEmptyPassword);

    final uploadButton = find.byKey(const ValueKey('setting-webdav-upload'));
    await tester.ensureVisible(uploadButton);
    await tester.pumpAndSettle();
    await tester.tap(uploadButton);
    await tester.pumpAndSettle();
    expect(syncs.last, isTrue);
    expect(find.textContaining('uploaded connections 3'), findsOneWidget);

    final downloadButton = find.byKey(
      const ValueKey('setting-webdav-download'),
    );
    await tester.ensureVisible(downloadButton);
    await tester.pumpAndSettle();
    await tester.tap(downloadButton);
    await tester.pumpAndSettle();
    expect(syncs.last, isFalse);
    expect(find.textContaining('Reopen or refresh'), findsOneWidget);
  });

  testWidgets('command bar visibility writes the inverted hide_cmd_bar value', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final fonts = AppFonts();
    addTearDown(fonts.dispose);
    final controller = CoreSettingsController()
      ..settings = const CoreSettings()
      ..loaded = true;
    addTearDown(controller.dispose);
    final saved = <Map<String, dynamic>>[];
    await _pumpAtWindow(
      tester,
      const Size(1280, 900),
      fonts: fonts,
      controller: controller,
      saveSettings: (values) async {
        saved.add(values);
        return null;
      },
    );

    // The switch shows "command bar visible" (hide_cmd_bar is false), so
    // turning it off stores hide_cmd_bar: true.
    final visibleRow = tester.getRect(
      find.byKey(const ValueKey('setting-command-bar')),
    );
    await tester.tapAt(Offset(visibleRow.right - 20, visibleRow.center.dy));
    await tester.pumpAndSettle();
    expect(saved.last, {'hide_cmd_bar': true});

    final hidden = CoreSettingsController()
      ..settings = const CoreSettings(hideCmdBar: true)
      ..loaded = true;
    addTearDown(hidden.dispose);
    final hiddenSaved = <Map<String, dynamic>>[];
    await _pumpAtWindow(
      tester,
      const Size(1280, 900),
      fonts: fonts,
      controller: hidden,
      saveSettings: (values) async {
        hiddenSaved.add(values);
        return null;
      },
    );
    // hide_cmd_bar was true, so the switch is off and turning it on writes false.
    final hiddenRow = tester.getRect(
      find.byKey(const ValueKey('setting-command-bar')),
    );
    await tester.tapAt(Offset(hiddenRow.right - 20, hiddenRow.center.dy));
    await tester.pumpAndSettle();
    expect(hiddenSaved.last, {'hide_cmd_bar': false});
  });

  testWidgets('update check saves the toggle and reports the version', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final fonts = AppFonts();
    addTearDown(fonts.dispose);
    final controller = CoreSettingsController()
      ..settings = const CoreSettings()
      ..loaded = true;
    addTearDown(controller.dispose);
    final saved = <Map<String, dynamic>>[];
    var checks = 0;
    await _pumpAtWindow(
      tester,
      const Size(1280, 900),
      fonts: fonts,
      controller: controller,
      saveSettings: (values) async {
        saved.add(values);
        return null;
      },
      checkForUpdate: () async {
        checks++;
        return {
          'ok': true,
          'current': '0.7.3',
          'latest': '0.8.0',
          'available': true,
          'url': 'https://github.com/ixbaicn/XenTerm/releases/tag/v0.8.0',
          'message': 'A newer version is available',
        };
      },
    );

    await tester.tap(find.text('About').last);
    await tester.pumpAndSettle();
    expect(find.text('Updates'), findsOneWidget);

    final toggleRow = tester.getRect(
      find.byKey(const ValueKey('setting-update-check-enabled')),
    );
    await tester.tapAt(Offset(toggleRow.right - 20, toggleRow.center.dy));
    await tester.pumpAndSettle();
    expect(saved.last, {'update_check_enabled': false});

    final checkNow = find.byKey(const ValueKey('setting-update-check-now'));
    await tester.ensureVisible(checkNow);
    await tester.pumpAndSettle();
    await tester.tap(checkNow);
    await tester.pumpAndSettle();
    expect(checks, 1);
    expect(find.text('A newer version is available'), findsOneWidget);
    expect(find.text('Current version: 0.7.3 · latest: 0.8.0'), findsOneWidget);
    // The release URL is shown as selectable text (copyable, no new package).
    expect(
      find.textContaining(
        'https://github.com/ixbaicn/XenTerm/releases/tag/v0.8.0',
      ),
      findsOneWidget,
    );
    expect(find.byType(SelectableText), findsOneWidget);
  });
}

