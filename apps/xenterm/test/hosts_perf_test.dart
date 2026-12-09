import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shadcn_flutter/shadcn_flutter.dart';
import 'package:xenterm_app/data/hosts.dart';
import 'package:xenterm_app/screens/hosts/host_card.dart';
import 'package:xenterm_app/screens/hosts/host_details_panel.dart';
import 'package:xenterm_app/screens/hosts/hosts_screen.dart';
import 'package:xenterm_app/theme/app_field.dart';
import 'package:xenterm_app/theme/app_theme.dart';

/// Frame-work regressions for the hosts chrome: the drawer animation must not
/// relayout the grid, typing must not rebuild the header, and the animated
/// pieces must sit in their own repaint layers.
Widget _app(Widget child) => ShadcnApp(
  theme: ThemeData(colorScheme: xtDarkScheme()),
  home: Scaffold(child: SizedBox(width: 1400, height: 900, child: child)),
);

const _hosts = <Host>[
  Host(id: 'h1', label: 'alpha', address: '10.0.0.1'),
  Host(id: 'h2', label: 'beta', address: '10.0.0.2'),
];

void main() {
  // The drawer is a side split only on a wide window; the perf assertions
  // below are about that split layout.
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    binding.platformDispatcher.implicitView!.physicalSize = const Size(
      1400,
      900,
    );
    binding.platformDispatcher.implicitView!.devicePixelRatio = 1.0;
  });
  tearDown(() {
    binding.platformDispatcher.implicitView!.resetPhysicalSize();
    binding.platformDispatcher.implicitView!.resetDevicePixelRatio();
  });

  testWidgets('the details panel splits beside the grid and resizes', (
    tester,
  ) async {
    await tester.pumpWidget(_app(HostsScreen(loadHosts: () async => _hosts)));
    await tester.pumpAndSettle();
    final page = tester.getRect(find.byType(HostsScreen));
    final before = tester.getRect(find.byType(GridView));

    // The hover pencil opens the details panel beside the grid.
    await _hoverTap(tester, find.byKey(const ValueKey('edit-h1')));
    await tester.pumpAndSettle();
    final panel = tester.getRect(find.byType(HostDetailsPanel));
    expect(panel.width, 340);
    expect(
      panel.right,
      moreOrLessEquals(page.right),
      reason: 'the panel occupies the right edge of the split',
    );

    final open = tester.getRect(find.byType(GridView));
    expect(
      open.width,
      lessThan(before.width),
      reason: 'the split reflows the grid instead of covering it',
    );
    expect(
      open.right,
      lessThanOrEqualTo(panel.left),
      reason: 'the grid never sits under the panel',
    );

    // The divider trades width between the grid and the panel.
    await tester.drag(
      find.byKey(const ValueKey('hosts-panel-resize')),
      const Offset(-80, 0),
    );
    await tester.pumpAndSettle();
    final widened = tester.getRect(find.byType(HostDetailsPanel));
    expect(
      widened.width,
      greaterThan(panel.width),
      reason: 'dragging the divider left widens the panel',
    );
    expect(widened.left, lessThan(panel.left));
    expect(
      widened.width,
      lessThanOrEqualTo(560),
      reason: 'the panel never grows past its maximum width',
    );

    // Closing hands the width back to the grid.
    await tester.tap(find.byIcon(LucideIcons.arrowRightToLine));
    await tester.pumpAndSettle();
    expect(
      tester.getRect(find.byType(GridView)).width,
      moreOrLessEquals(before.width),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('typing filters after the debounce without rebuilding the header', (
    tester,
  ) async {
    await tester.pumpWidget(_app(HostsScreen(loadHosts: () async => _hosts)));
    await tester.pumpAndSettle();
    expect(find.text('alpha'), findsOneWidget);
    expect(find.text('beta'), findsOneWidget);
    final fieldBefore = tester.widget<XtField>(
      find.byKey(const ValueKey('host-search')),
    );

    await tester.enterText(find.byKey(const ValueKey('host-search')), 'alp');
    await tester.pump(const Duration(milliseconds: 30));
    // Inside the debounce window the results are still unfiltered.
    expect(find.text('beta'), findsOneWidget);
    final fieldDuring = tester.widget<XtField>(
      find.byKey(const ValueKey('host-search')),
    );
    expect(identical(fieldBefore, fieldDuring), isTrue,
        reason: 'a keystroke must not rebuild HostsScreen');
    expect(identical(fieldBefore, fieldDuring), isTrue);

    await tester.pump(const Duration(milliseconds: 120));
    // The debounced query rebuilds only the results area.
    expect(find.text('beta'), findsNothing);
    expect(find.text('alpha'), findsOneWidget);
    final fieldAfter = tester.widget<XtField>(
      find.byKey(const ValueKey('host-search')),
    );
    expect(identical(fieldBefore, fieldAfter), isTrue,
        reason: 'the header stays put while results update');
  });

  testWidgets('animated chrome sits in its own repaint layer', (tester) async {
    await tester.pumpWidget(_app(HostsScreen(loadHosts: () async => _hosts)));
    await tester.pumpAndSettle();
    expect(
      find.ancestor(
        of: find.byType(HostCard).first,
        matching: find.byType(RepaintBoundary),
      ),
      findsWidgets,
      reason: 'one card hover must not repaint the grid',
    );
    expect(
      find.ancestor(
        of: find.byType(GridView),
        matching: find.byType(RepaintBoundary),
      ),
      findsWidgets,
      reason: 'the results grid should be an isolated layer',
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
