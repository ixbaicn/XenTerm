import 'package:flutter/gestures.dart' show PointerDeviceKind, kSecondaryButton;
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:shadcn_flutter/shadcn_flutter.dart';
import 'package:xenterm_app/theme/app_theme.dart';
import 'package:xenterm_app/widgets/primitives.dart';
import 'package:xenterm_app/widgets/toolbar.dart';

Widget _app(Widget child, {Size surface = const Size(600, 700)}) => ShadcnApp(
  theme: ThemeData(colorScheme: xtDarkScheme()),
  home: Scaffold(
    child: SizedBox(width: surface.width, height: surface.height, child: child),
  ),
);

Future<void> _pumpAt(
  WidgetTester tester,
  Widget child, {
  Size size = const Size(600, 700),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(_app(child, surface: size));
  await tester.pumpAndSettle();
}

/// Fails unless [rect] sits inside the 8px window inset.
void _expectInsideWindow(Rect rect, Size window, {double margin = 8}) {
  expect(rect.left, greaterThanOrEqualTo(margin - 0.01));
  expect(rect.top, greaterThanOrEqualTo(margin - 0.01));
  expect(rect.right, lessThanOrEqualTo(window.width - margin + 0.01));
  expect(rect.bottom, lessThanOrEqualTo(window.height - margin + 0.01));
}

void main() {
  group('xtAnchoredPopupRect', () {
    test('clamps a bottom-right anchor inside the window', () {
      final rect = xtAnchoredPopupRect(
        anchor: const Rect.fromLTWH(580, 680, 40, 30),
        child: const Size(240, 160),
        window: const Size(600, 700),
      );
      _expectInsideWindow(rect, const Size(600, 700));
      // The anchor leaves no room below, so the panel flips above it.
      expect(rect.bottom, lessThanOrEqualTo(680));
      expect(rect.right, lessThanOrEqualTo(592));
    });

    test('flips above when the space below is too small', () {
      final rect = xtAnchoredPopupRect(
        anchor: const Rect.fromLTWH(100, 600, 40, 30),
        child: const Size(200, 200),
        window: const Size(600, 700),
      );
      _expectInsideWindow(rect, const Size(600, 700));
      expect(rect.top, lessThan(600));
    });

    test('honours alignEnd for right-aligned triggers', () {
      final rect = xtAnchoredPopupRect(
        alignEnd: true,
        anchor: const Rect.fromLTWH(500, 100, 80, 30),
        child: const Size(160, 100),
        window: const Size(600, 700),
      );
      expect(rect.right, 580);
      expect(rect.left, 420);
    });
  });

  testWidgets('XtMenuAnchor stays inside a 600x700 window near the corner', (
    tester,
  ) async {
    await _pumpAt(
      tester,
      Stack(
        children: [
          Positioned(
            right: 4,
            bottom: 4,
            child: XtMenuAnchor(
              width: 240,
              builder: (context, open, toggle) =>
                  XtActionButton(label: 'Open', onPressed: toggle),
              children: const [XtMenuEntry(label: 'One')],
            ),
          ),
        ],
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    final popup = tester.getRect(find.byType(XtMenuPopup));
    _expectInsideWindow(popup, const Size(600, 700));
  });

  testWidgets('SplitButton overflow menu stays inside a narrow window', (
    tester,
  ) async {
    await _pumpAt(
      tester,
      Align(
        alignment: Alignment.bottomRight,
        child: SplitButton(
          label: 'New',
          icon: LucideIcons.plus,
          onPressed: () {},
          menuItems: [
            SplitMenuEntry(
              icon: LucideIcons.folder,
              label: 'New folder',
              onTap: () {},
            ),
            SplitMenuEntry(
              icon: LucideIcons.upload,
              label: 'Upload',
              onTap: () {},
            ),
          ],
        ),
      ),
    );
    await tester.tap(find.byIcon(LucideIcons.chevronDown));
    await tester.pumpAndSettle();
    final popup = tester.getRect(find.byType(XtMenuPopup));
    _expectInsideWindow(popup, const Size(600, 700));
  });

  testWidgets(
    'right-click menu clamps when opened in the bottom-right corner',
    (tester) async {
      await _pumpAt(
        tester,
        XtContextMenu(
          items: [
            XtMenuItem(
              label: 'Open',
              icon: LucideIcons.file,
              onSelected: () {},
            ),
            const XtMenuSeparator(),
            XtMenuItem(
              label: 'Delete',
              icon: LucideIcons.trash2,
              destructive: true,
              onSelected: () {},
            ),
          ],
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () {},
            child: const SizedBox.expand(),
          ),
        ),
      );
      await tester.tapAt(
        const Offset(596, 696),
        buttons: kSecondaryButton,
        kind: PointerDeviceKind.mouse,
      );
      await tester.pumpAndSettle();
      final panel = find.byKey(const ValueKey('xt-context-menu-panel'));
      expect(panel, findsOneWidget);
      _expectInsideWindow(tester.getRect(panel), const Size(600, 700));
    },
  );

  testWidgets('only one right-click menu exists at a time', (tester) async {
    await _pumpAt(
      tester,
      Row(
        children: [
          Expanded(
            child: XtContextMenu(
              items: [
                XtMenuItem(
                  label: 'Alpha action',
                  icon: LucideIcons.copy,
                  onSelected: () {},
                ),
              ],
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () {},
                child: const SizedBox.expand(),
              ),
            ),
          ),
          Expanded(
            child: XtContextMenu(
              items: [
                XtMenuItem(
                  label: 'Beta action',
                  icon: LucideIcons.trash2,
                  onSelected: () {},
                ),
              ],
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () {},
                child: const SizedBox.expand(),
              ),
            ),
          ),
        ],
      ),
    );

    // Open the left menu, then dismiss it by right-clicking the right pane.
    await tester.tapAt(
      const Offset(150, 300),
      buttons: kSecondaryButton,
      kind: PointerDeviceKind.mouse,
    );
    await tester.pumpAndSettle();
    expect(find.text('Alpha action'), findsOneWidget);
    expect(find.byKey(const ValueKey('xt-context-menu-panel')), findsOneWidget);

    await tester.tapAt(
      const Offset(450, 300),
      buttons: kSecondaryButton,
      kind: PointerDeviceKind.mouse,
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('xt-context-menu-panel')), findsNothing);

    // The next right-click opens exactly the menu for the pane under it.
    await tester.tapAt(
      const Offset(450, 300),
      buttons: kSecondaryButton,
      kind: PointerDeviceKind.mouse,
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('xt-context-menu-panel')), findsOneWidget);
    expect(find.text('Beta action'), findsOneWidget);
    expect(find.text('Alpha action'), findsNothing);
  });

  testWidgets('nested right-click menus open only the innermost one', (
    tester,
  ) async {
    await _pumpAt(
      tester,
      XtContextMenu(
        items: [
          XtMenuItem(
            label: 'Outer action',
            icon: LucideIcons.copy,
            onSelected: () {},
          ),
        ],
        child: XtContextMenu(
          items: [
            XtMenuItem(
              label: 'Inner action',
              icon: LucideIcons.trash2,
              onSelected: () {},
            ),
          ],
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () {},
            child: const SizedBox.expand(),
          ),
        ),
      ),
    );
    await tester.tapAt(
      const Offset(300, 300),
      buttons: kSecondaryButton,
      kind: PointerDeviceKind.mouse,
    );
    await tester.pumpAndSettle();
    expect(find.text('Inner action'), findsOneWidget);
    expect(find.text('Outer action'), findsNothing);
    expect(find.byKey(const ValueKey('xt-context-menu-panel')), findsOneWidget);
    // The row/card and blank-space menus must not stack.
    final rect = tester.getRect(
      find.byKey(const ValueKey('xt-context-menu-panel')),
    );
    _expectInsideWindow(rect, const Size(600, 700));
  });

  testWidgets('a shortcut hint renders as compact text inside the menu', (
    tester,
  ) async {
    await _pumpAt(
      tester,
      XtContextMenu(
        items: [
          XtMenuItem(
            label: 'Copy visible screen',
            icon: LucideIcons.copy,
            shortcut: const SingleActivator(
              LogicalKeyboardKey.keyC,
              control: true,
              shift: true,
            ),
            onSelected: () {},
          ),
        ],
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () {},
          child: const SizedBox.expand(),
        ),
      ),
    );
    await tester.tapAt(
      const Offset(300, 300),
      buttons: kSecondaryButton,
      kind: PointerDeviceKind.mouse,
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('Ctrl+Shift+C'), findsOneWidget);
    final rect = tester.getRect(
      find.byKey(const ValueKey('xt-context-menu-panel')),
    );
    expect(rect.left, greaterThanOrEqualTo(7.99));
    expect(rect.right, lessThanOrEqualTo(592.01));
  });

  testWidgets('the switch keeps the MIUIX proportions and still toggles', (
    tester,
  ) async {
    var value = false;
    await tester.pumpWidget(
      _app(
        StatefulBuilder(
          builder: (context, setState) => Center(
            child: XtSwitch(
              value: value,
              onChanged: (next) => setState(() => value = next),
            ),
          ),
        ),
      ),
    );
    final switchFinder = find.byType(XtSwitch);
    expect(tester.getSize(switchFinder), const Size(52, 32));
    expect(value, isFalse);
    await tester.tap(switchFinder);
    await tester.pumpAndSettle();
    expect(value, isTrue);
  });

  testWidgets('a disabled switch is dimmed but keeps the same size', (
    tester,
  ) async {
    await tester.pumpWidget(_app(const Center(child: XtSwitch(value: true))));
    final switchFinder = find.byType(XtSwitch);
    expect(tester.getSize(switchFinder), const Size(52, 32));
    final opacity = tester.widget<Opacity>(
      find.descendant(of: switchFinder, matching: find.byType(Opacity)).first,
    );
    expect(opacity.opacity, lessThan(1));
  });
}
