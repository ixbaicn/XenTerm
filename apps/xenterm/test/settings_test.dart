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
          saveSettings: (_) async => null,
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

    const tabs = ['Terminal', 'SFTP', 'Logs', 'MCP', 'Shortcuts'];
    const keysPerTab = <String, List<String>>{
      'Terminal': [
        'setting-padding',
        'setting-bold',
        'setting-mouse-tracking',
        'terminal-minus',
      ],
      'SFTP': ['setting-sftp-follow', 'setting-download-always-ask'],
      'Logs': ['setting-session-logs'],
      'MCP': [
        'setting-mcp-enabled',
        'setting-mcp-access-mode',
        'setting-mcp-credentials',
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
    final plus = tester.getRect(find.byKey(const ValueKey('terminal-plus')));
    expect(plus.right, lessThanOrEqualTo(940));
    expect(plus.left, greaterThanOrEqualTo(0));
  });
}

