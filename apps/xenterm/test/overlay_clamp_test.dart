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

  testWidgets('a right-click on another pane switches menus in one click', (
    tester,
  ) async {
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

    await tester.tapAt(
      const Offset(150, 300),
      buttons: kSecondaryButton,
      kind: PointerDeviceKind.mouse,
    );
    await tester.pumpAndSettle();
    expect(find.text('Alpha action'), findsOneWidget);
    expect(find.byKey(const ValueKey('xt-context-menu-panel')), findsOneWidget);

    // The dismiss mask is translucent for secondary clicks: one right-click on
    // the other pane must both dismiss Alpha and open Beta, not just dismiss.
    await tester.tapAt(
      const Offset(450, 300),
      buttons: kSecondaryButton,
      kind: PointerDeviceKind.mouse,
    );
    await tester.pumpAndSettle();
    expect(find.text('Beta action'), findsOneWidget);
    expect(find.text('Alpha action'), findsNothing);
    expect(find.byKey(const ValueKey('xt-context-menu-panel')), findsOneWidget);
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

  testWidgets('a nested menu with no enabled item lets the outer menu open', (
    tester,
  ) async {
    await _pumpAt(
      tester,
      XtContextMenu(
        items: [
          XtMenuItem(
            label: 'Background action',
            icon: LucideIcons.copy,
            onSelected: () {},
          ),
        ],
        child: XtContextMenu(
          items: const [XtMenuItem(label: 'Disabled action', enabled: false)],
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
    expect(find.text('Background action'), findsOneWidget);
    expect(find.text('Disabled action'), findsNothing);
    expect(find.byKey(const ValueKey('xt-context-menu-panel')), findsOneWidget);
  });

  testWidgets('holding the right button past the tap deadline opens only the '
      'inner menu', (tester) async {
    await _pumpAt(
      tester,
      XtContextMenu(
        items: [
          XtMenuItem(
            label: 'Background action',
            icon: LucideIcons.folderPlus,
            onSelected: () {},
          ),
        ],
        child: Stack(
          children: [
            Center(
              child: XtContextMenu(
                items: [
                  XtMenuItem(
                    label: 'Row action',
                    icon: LucideIcons.file,
                    onSelected: () {},
                  ),
                ],
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () {},
                  child: const SizedBox(width: 200, height: 120),
                ),
              ),
            ),
          ],
        ),
      ),
    );
    // A held secondary button fires the tap-down callback of every menu in
    // the hit path; the menu must only react on release so the row menu is
    // the one that survives.
    final gesture = await tester.startGesture(
      const Offset(300, 300),
      buttons: kSecondaryButton,
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump(const Duration(milliseconds: 150));
    await gesture.up();
    await tester.pumpAndSettle();
    expect(find.text('Row action'), findsOneWidget);
    expect(find.text('Background action'), findsNothing);
    expect(find.byKey(const ValueKey('xt-context-menu-panel')), findsOneWidget);
  });

  testWidgets('a right-click on blank space switches from the row menu to the '
      'background menu in one click', (tester) async {
    final triggerFocus = FocusNode(debugLabel: 'switch-trigger');
    addTearDown(triggerFocus.dispose);
    await _pumpAt(
      tester,
      Focus(
        focusNode: triggerFocus,
        child: XtContextMenu(
          items: [
            XtMenuItem(
              label: 'New folder',
              icon: LucideIcons.folderPlus,
              onSelected: () {},
            ),
            XtMenuItem(
              label: 'Upload',
              icon: LucideIcons.upload,
              onSelected: () {},
            ),
          ],
          child: Stack(
            children: [
              Center(
                child: XtContextMenu(
                  items: [
                    XtMenuItem(
                      label: 'Row action',
                      icon: LucideIcons.file,
                      onSelected: () {},
                    ),
                  ],
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () {},
                    child: const SizedBox(width: 200, height: 120),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    triggerFocus.requestFocus();
    await tester.pump();
    await tester.tapAt(
      const Offset(300, 300),
      buttons: kSecondaryButton,
      kind: PointerDeviceKind.mouse,
    );
    await tester.pumpAndSettle();
    expect(find.text('Row action'), findsOneWidget);

    // First right-click on the blank area: the row menu closes and the
    // background menu opens without a dismissing click in between.
    await tester.tapAt(
      const Offset(520, 120),
      buttons: kSecondaryButton,
      kind: PointerDeviceKind.mouse,
    );
    await tester.pumpAndSettle();
    expect(find.text('New folder'), findsOneWidget);
    expect(find.text('Upload'), findsOneWidget);
    expect(find.text('Row action'), findsNothing);
    expect(find.byKey(const ValueKey('xt-context-menu-panel')), findsOneWidget);

    // The focus origin survives the menu-to-menu hand-off: closing the
    // background menu returns focus to the widget that started the chain.
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('xt-context-menu-panel')), findsNothing);
    expect(triggerFocus.hasPrimaryFocus, isTrue);
  });

  testWidgets('a left-click outside the panel dismisses without reaching the '
      'widget underneath', (tester) async {
    var childTaps = 0;
    await _pumpAt(
      tester,
      XtContextMenu(
        items: [
          XtMenuItem(
            label: 'Background action',
            icon: LucideIcons.copy,
            onSelected: () {},
          ),
        ],
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => childTaps++,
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
    expect(find.byKey(const ValueKey('xt-context-menu-panel')), findsOneWidget);

    await tester.tapAt(const Offset(560, 660));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('xt-context-menu-panel')), findsNothing);
    expect(childTaps, 0, reason: 'the dismiss mask must win the tap arena');
  });

  testWidgets(
    'the menu keyboard moves, skips disabled rows and returns focus',
    (tester) async {
      final activated = <String>[];
      final triggerFocus = FocusNode(debugLabel: 'menu-trigger');
      addTearDown(triggerFocus.dispose);
      await _pumpAt(
        tester,
        Focus(
          focusNode: triggerFocus,
          child: XtContextMenu(
            items: [
              XtMenuItem(
                label: 'First action',
                onSelected: () => activated.add('first'),
              ),
              const XtMenuSeparator(),
              const XtMenuItem(label: 'Disabled action', enabled: false),
              XtMenuItem(
                label: 'Second action',
                onSelected: () => activated.add('second'),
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
      triggerFocus.requestFocus();
      await tester.pump();
      expect(triggerFocus.hasPrimaryFocus, isTrue);

      await tester.tapAt(
        const Offset(300, 300),
        buttons: kSecondaryButton,
        kind: PointerDeviceKind.mouse,
      );
      await tester.pumpAndSettle();
      // The menu owns the keyboard while open, so terminal global handlers that
      // are gated on the pane's focus stay quiet.
      expect(triggerFocus.hasPrimaryFocus, isFalse);
      expect(FocusManager.instance.primaryFocus?.debugLabel, 'XtContextMenu');

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(activated, ['first']);
      expect(find.byKey(const ValueKey('xt-context-menu-panel')), findsNothing);
      expect(triggerFocus.hasPrimaryFocus, isTrue, reason: 'focus is returned');

      // Escape closes the menu and restores focus without activating anything.
      await tester.tapAt(
        const Offset(300, 300),
        buttons: kSecondaryButton,
        kind: PointerDeviceKind.mouse,
      );
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(activated, ['first']);
      expect(find.byKey(const ValueKey('xt-context-menu-panel')), findsNothing);
      expect(triggerFocus.hasPrimaryFocus, isTrue);

      // ArrowDown twice skips the disabled row and lands on the second action.
      await tester.tapAt(
        const Offset(300, 300),
        buttons: kSecondaryButton,
        kind: PointerDeviceKind.mouse,
      );
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(activated, ['first', 'second']);
    },
  );

  testWidgets('a menu taller than the window scrolls to its last row', (
    tester,
  ) async {
    final selected = <String>[];
    final items = [
      for (var i = 1; i <= 30; i++)
        XtMenuItem(
          label: 'Action $i',
          onSelected: () => selected.add('Action $i'),
        ),
    ];
    await _pumpAt(
      tester,
      XtContextMenu(
        items: items,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () {},
          child: const SizedBox.expand(),
        ),
      ),
    );
    await tester.tapAt(
      const Offset(120, 120),
      buttons: kSecondaryButton,
      kind: PointerDeviceKind.mouse,
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    final panel = find.byKey(const ValueKey('xt-context-menu-panel'));
    expect(panel, findsOneWidget);
    final rect = tester.getRect(panel);
    _expectInsideWindow(rect, const Size(600, 700));
    // The panel fills the anchored budget and scrolls inside it instead of
    // overflowing the rounded surface.
    expect(rect.height, greaterThan(300));
    expect(rect.height, lessThan(700 - 16));

    await tester.ensureVisible(find.text('Action 30'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Action 30'));
    await tester.pumpAndSettle();
    expect(selected, ['Action 30']);
    expect(panel, findsNothing);
  });

  testWidgets('a short menu still lays out at its content height', (
    tester,
  ) async {
    await _pumpAt(
      tester,
      XtContextMenu(
        items: [
          XtMenuItem(
            label: 'Only action',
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
    );
    await tester.tapAt(
      const Offset(300, 300),
      buttons: kSecondaryButton,
      kind: PointerDeviceKind.mouse,
    );
    await tester.pumpAndSettle();
    final rect = tester.getRect(
      find.byKey(const ValueKey('xt-context-menu-panel')),
    );
    expect(rect.height, lessThan(100), reason: 'content height, not the cap');
    expect(rect.width, greaterThanOrEqualTo(180));
    expect(
      rect.width,
      lessThan(300),
      reason: 'intrinsic width, not full window',
    );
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
    final thumbFinder = find.byKey(const ValueKey('xt-switch-thumb'));
    expect(tester.getSize(switchFinder), const Size(52, 32));
    // The track border is painted in its own layer: with the 2px inset the
    // thumb keeps its full 28x28 diameter instead of being squeezed by it.
    expect(tester.getSize(thumbFinder), const Size(28, 28));
    final switchOrigin = tester.getTopLeft(switchFinder);
    expect(tester.getTopLeft(thumbFinder).dx - switchOrigin.dx, 2);
    expect(value, isFalse);
    await tester.tap(switchFinder);
    await tester.pumpAndSettle();
    expect(value, isTrue);
    expect(tester.getSize(thumbFinder), const Size(28, 28));
    final thumbRight = tester.getTopLeft(thumbFinder).dx + 28;
    expect(switchOrigin.dx + 52 - 2, thumbRight);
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
    expect(
      tester.getSize(find.byKey(const ValueKey('xt-switch-thumb'))),
      const Size(28, 28),
    );
  });
}
