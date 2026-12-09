import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shadcn_flutter/shadcn_flutter.dart';
import 'package:xenterm_app/bridge/native_bridge.dart';
import 'package:xenterm_app/data/hosts.dart';
import 'package:xenterm_app/screens/hosts/host_details_panel.dart';
import 'package:xenterm_app/screens/hosts/hosts_screen.dart';
import 'package:xenterm_app/theme/app_field.dart';
import 'package:xenterm_app/theme/app_theme.dart';
import 'package:xenterm_app/widgets/primitives.dart';

const _hosts = <Host>[
  Host(id: 'h1', label: 'alpha', address: '10.0.0.1'),
  Host(id: 'h2', label: 'beta', address: '10.0.0.2'),
];

/// Pumps [child] at an exact window size. The hosts screen is driven by its
/// real layout constraints, so this is what exercises the breakpoints.
Future<void> _pumpAt(
  WidgetTester tester,
  Widget child, {
  Size size = const Size(1400, 900),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
  await tester.pumpWidget(
    ShadcnApp(
      theme: ThemeData(colorScheme: xtDarkScheme()),
      home: Scaffold(child: child),
    ),
  );
  await tester.pumpAndSettle();
}

/// Secondary-click at the center of [finder] (desktop right-click).
Future<void> _rightClick(WidgetTester tester, Finder finder) async {
  await tester.tap(finder, buttons: kSecondaryButton);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('600x800: one-column cards, compact toolbar, no overflow', (
    tester,
  ) async {
    Host? connected;
    await _pumpAt(
      tester,
      HostsScreen(
        loadHosts: () async => _hosts,
        onConnect: (host) => connected = host,
      ),
      size: const Size(600, 800),
    );
    expect(tester.takeException(), isNull);

    // Below 600px of grid width the cards stack in a single readable column.
    final first = tester.getRect(find.byKey(const ValueKey('host-card-h1')));
    final second = tester.getRect(find.byKey(const ValueKey('host-card-h2')));
    expect(second.top, greaterThan(first.bottom));
    expect(first.width, greaterThanOrEqualTo(500));

    // Search + New host stay; the secondary actions collapse into ⋯.
    expect(find.byKey(const ValueKey('host-search')), findsOneWidget);
    expect(find.byKey(const ValueKey('new-host')), findsOneWidget);
    expect(find.byKey(const ValueKey('toolbar-terminal')), findsNothing);
    expect(find.byKey(const ValueKey('toolbar-serial')), findsNothing);
    expect(find.text('Terminal'), findsNothing);

    await tester.tap(find.byKey(const ValueKey('hosts-overflow-button')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('overflow-terminal')), findsOneWidget);
    expect(find.byKey(const ValueKey('overflow-serial')), findsOneWidget);
    expect(find.byKey(const ValueKey('overflow-layout')), findsOneWidget);
    // The right-aligned overflow popup must be clamped inside the window
    // instead of following the trigger off the right edge.
    final popup = tester.getRect(find.byType(XtMenuPopup));
    expect(popup.left, greaterThanOrEqualTo(7.99));
    expect(popup.right, lessThanOrEqualTo(600 - 8 + 0.01));
    expect(popup.top, greaterThanOrEqualTo(7.99));
    expect(popup.bottom, lessThanOrEqualTo(800 - 8 + 0.01));

    // The overflow entries still call the screen's existing actions.
    await tester.tap(find.byKey(const ValueKey('overflow-terminal')));
    await tester.pumpAndSettle();
    expect(connected?.protocol, 'local');
    expect(tester.takeException(), isNull);
  });

  testWidgets('600x800: the details panel is an overlay, not a squeeze', (
    tester,
  ) async {
    await _pumpAt(
      tester,
      HostsScreen(loadHosts: () async => _hosts),
      size: const Size(600, 800),
    );
    final gridBefore = tester.getRect(find.byType(GridView));

    await _hoverTap(tester, find.byKey(const ValueKey('edit-h1')));
    await tester.pumpAndSettle();

    final overlay = find.byKey(const ValueKey('hosts-details-overlay'));
    expect(overlay, findsOneWidget);
    expect(find.byType(HostDetailsPanel), findsOneWidget);
    // Compact widths show a full-width drawer over the untouched grid.
    expect(tester.getSize(find.byType(HostDetailsPanel)).width, 600);
    expect(
      tester.getRect(find.byType(GridView)),
      gridBefore,
      reason: 'the overlay must not reflow the grid',
    );
    expect(tester.takeException(), isNull);

    // The panel's own close button dismisses the overlay.
    await tester.tap(find.byIcon(LucideIcons.arrowRightToLine));
    await tester.pumpAndSettle();
    expect(overlay, findsNothing);
  });

  testWidgets('900x700: medium widths get a scrim drawer, dismissed by tap', (
    tester,
  ) async {
    await _pumpAt(
      tester,
      HostsScreen(loadHosts: () async => _hosts),
      size: const Size(900, 700),
    );
    final gridBefore = tester.getRect(find.byType(GridView));

    await _hoverTap(tester, find.byKey(const ValueKey('edit-h1')));
    await tester.pumpAndSettle();
    final panel = tester.getRect(find.byType(HostDetailsPanel));
    expect(panel.width, 460);
    expect(panel.right, 900);
    expect(tester.getRect(find.byType(GridView)), gridBefore);

    // The scrim on the left closes the drawer.
    await tester.tapAt(const Offset(40, 300));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('hosts-details-overlay')), findsNothing);
  });

  testWidgets('600x800: long group headers and the group editor fit', (
    tester,
  ) async {
    const longName =
        'A very long production group name that must not push the row wider';
    await _pumpAt(
      tester,
      HostsScreen(
        loadHosts: () async => const [
          Host(id: 'h1', label: 'alpha', address: '10.0.0.1', group: longName),
        ],
        loadGroups: () async => const [
          HostGroup(name: longName, collapsed: false),
        ],
        createGroup: (name) async => const CoreWriteResult(ok: true),
      ),
      size: const Size(600, 800),
    );
    expect(tester.takeException(), isNull);
    final header = tester.getRect(
      find.byKey(const ValueKey('group-header-$longName')),
    );
    expect(header.right, lessThanOrEqualTo(600));

    // New host ▾ > New group stacks the field above its actions at this width.
    await tester.tap(find.byIcon(LucideIcons.chevronDown).first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('New group'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('group-name')), findsOneWidget);
    final save = tester.getRect(find.byKey(const ValueKey('group-save')));
    final cancel = tester.getRect(find.byKey(const ValueKey('group-cancel')));
    expect(save.right, lessThanOrEqualTo(600));
    expect(cancel.right, lessThanOrEqualTo(600));
    expect(tester.takeException(), isNull);
  });

  testWidgets('neutral 600x800 host list keeps fixed-height cards', (
    tester,
  ) async {
    // Every card is a fixed 60px row: no card grows or clips at narrow widths.
    await _pumpAt(
      tester,
      HostsScreen(loadHosts: () async => _hosts),
      size: const Size(600, 800),
    );
    expect(
      tester.getSize(find.byKey(const ValueKey('host-card-h1'))).height,
      60,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('600x800: the serial panel opens as an overlay drawer too', (
    tester,
  ) async {
    await _pumpAt(
      tester,
      HostsScreen(
        loadHosts: () async => const <Host>[],
        loadSerialPorts: () async => const [
          SerialPortInfo(name: 'COM3', kind: 'USB · FTDI'),
        ],
      ),
      size: const Size(600, 800),
    );
    await tester.tap(find.byKey(const ValueKey('hosts-overflow-button')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('overflow-serial')));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('hosts-details-overlay')), findsOneWidget);
    expect(find.byKey(const ValueKey('serial-port')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('host card right-click menu: copy address and delete', (
    tester,
  ) async {
    String? clipboardText;
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        clipboardText = (call.arguments as Map)['text'] as String?;
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );

    String? deleted;
    await _pumpAt(
      tester,
      HostsScreen(
        loadHosts: () async => _hosts,
        deleteSession: (id) async {
          deleted = id;
          return const CoreWriteResult(ok: true);
        },
      ),
    );

    await _rightClick(tester, find.byKey(const ValueKey('host-card-h1')));
    expect(find.text('Edit'), findsOneWidget);
    expect(find.text('Copy address'), findsOneWidget);
    expect(find.text('Delete'), findsOneWidget);
    // There is no duplicate-host flow in the screen, so no fake item.
    expect(find.text('Duplicate'), findsNothing);

    await tester.tap(find.text('Copy address'));
    await tester.pumpAndSettle();
    expect(clipboardText, '10.0.0.1');

    await _rightClick(tester, find.byKey(const ValueKey('host-card-h1')));
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(deleted, 'h1');
    expect(tester.takeException(), isNull);
  });

  testWidgets('host card right-click Edit opens the details drawer', (
    tester,
  ) async {
    await _pumpAt(tester, HostsScreen(loadHosts: () async => _hosts));
    await _rightClick(tester, find.byKey(const ValueKey('host-card-h1')));
    await tester.tap(find.text('Edit'));
    await tester.pumpAndSettle();
    expect(find.byType(HostDetailsPanel), findsOneWidget);
    expect(find.text('Host Details'), findsOneWidget);
  });

  testWidgets('group header right-click menu reuses group callbacks', (
    tester,
  ) async {
    var groups = [const HostGroup(name: 'Production', collapsed: false)];
    await _pumpAt(
      tester,
      HostsScreen(
        loadHosts: () async => [
          _hosts[0],
          const Host(
            id: 'h3',
            label: 'db',
            address: '10.0.0.3',
            group: 'Production',
          ),
        ],
        loadGroups: () async => groups,
        renameGroup: (old, next) async {
          groups = [HostGroup(name: next, collapsed: false)];
          return const CoreWriteResult(ok: true);
        },
        deleteGroup: (name) async {
          groups = const <HostGroup>[];
          return const CoreWriteResult(ok: true);
        },
      ),
    );

    await _rightClick(
      tester,
      find.byKey(const ValueKey('group-header-Production')),
    );
    expect(find.text('New host in group'), findsOneWidget);
    expect(find.text('Rename group'), findsOneWidget);
    expect(find.text('Delete group'), findsOneWidget);

    // Rename opens the existing inline editor on the group.
    await tester.tap(find.text('Rename group'));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<XtField>(find.byKey(const ValueKey('group-name')))
          .controller
          ?.text,
      'Production',
    );
    await tester.tap(find.byKey(const ValueKey('group-cancel')));
    await tester.pumpAndSettle();

    // Delete still goes through the confirmation bar.
    await _rightClick(
      tester,
      find.byKey(const ValueKey('group-header-Production')),
    );
    await tester.tap(find.text('Delete group'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Delete “Production”?'), findsOneWidget);
  });

  testWidgets('blank area right-click offers refresh / new / import', (
    tester,
  ) async {
    var loads = 0;
    var imported = 0;
    await _pumpAt(
      tester,
      HostsScreen(
        loadHosts: () async {
          loads++;
          return _hosts;
        },
        importHosts: () async {
          imported++;
          return const ImportResult(
            ok: true,
            added: 1,
            skipped: 0,
            message: 'Imported 1 host',
          );
        },
      ),
    );
    final page = tester.getRect(find.byType(HostsScreen));
    final blank = Offset(page.right - 40, page.bottom - 40);

    await tester.tapAt(blank, buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    expect(find.text('Refresh'), findsOneWidget);
    expect(find.text('Import hosts'), findsOneWidget);
    // 'New host' also labels the toolbar action; the menu adds a second one.
    expect(find.text('New host'), findsNWidgets(2));

    await tester.tap(find.text('Refresh'));
    await tester.pumpAndSettle();
    expect(loads, 2);

    await tester.tapAt(blank, buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Import hosts'));
    await tester.pumpAndSettle();
    expect(imported, 1);
    expect(find.byKey(const ValueKey('import-banner')), findsOneWidget);
  });

  testWidgets('empty hosts right-click New host opens the draft drawer', (
    tester,
  ) async {
    await _pumpAt(
      tester,
      HostsScreen(loadHosts: () async => const <Host>[]),
      size: const Size(600, 800),
    );
    final page = tester.getRect(find.byType(HostsScreen));
    await tester.tapAt(
      Offset(page.center.dx, page.bottom - 40),
      buttons: kSecondaryButton,
    );
    await tester.pumpAndSettle();
    expect(find.text('Refresh'), findsOneWidget);

    await tester.tap(
      find.descendant(
        of: find.byKey(const ValueKey('xt-context-menu-panel')),
        matching: find.text('New host'),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('hosts-details-overlay')), findsOneWidget);
    expect(find.text('Host Details'), findsOneWidget);
  });

  testWidgets('host card right-click Delete reports a core failure', (
    tester,
  ) async {
    await _pumpAt(
      tester,
      HostsScreen(
        loadHosts: () async => _hosts,
        deleteSession: (id) async =>
            const CoreWriteResult(ok: false, error: 'host is in use'),
      ),
    );
    await _rightClick(tester, find.byKey(const ValueKey('host-card-h1')));
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    // The menu must not swallow the Future: the screen's existing error state
    // reports the failed core write.
    expect(find.text('host is in use'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the host editor draft survives crossing the split breakpoint', (
    tester,
  ) async {
    await _pumpAt(tester, HostsScreen(loadHosts: () async => _hosts));
    await _hoverTap(tester, find.byKey(const ValueKey('edit-h1')));
    await tester.pumpAndSettle();
    expect(find.byType(HostDetailsPanel), findsOneWidget);

    String textOf(String key) => tester
        .widget<EditableText>(
          find.descendant(
            of: find.byKey(ValueKey(key)),
            matching: find.byType(EditableText),
          ),
        )
        .controller
        .text;
    Future<void> type(String key, String value) => tester.enterText(
      find.descendant(
        of: find.byKey(ValueKey(key)),
        matching: find.byType(EditableText),
      ),
      value,
    );

    await type('label-field', 'alpha (edited)');
    await type('host-address', '10.9.9.9');
    await type('host-password', 'secret-draft');
    await tester.pumpAndSettle();

    void expectDraft() {
      expect(textOf('label-field'), 'alpha (edited)');
      expect(textOf('host-address'), '10.9.9.9');
      expect(textOf('host-password'), 'secret-draft');
    }

    // Split (>=1024) -> overlay (<1024): the panel is reparented, its draft
    // state must not be disposed.
    tester.view.physicalSize = const Size(800, 900);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('hosts-details-overlay')), findsOneWidget);
    expectDraft();

    // Overlay -> split: the same draft comes back with the panel.
    tester.view.physicalSize = const Size(1400, 900);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('hosts-details-overlay')), findsNothing);
    expectDraft();
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'the serial editor draft survives crossing the split breakpoint',
    (tester) async {
      const serial = Host(
        id: 'serial-1',
        label: 'console',
        address: 'COM3',
        protocol: 'serial',
        baudRate: 115200,
      );
      await _pumpAt(
        tester,
        HostsScreen(
          loadHosts: () async => [_hosts[0], serial],
          loadSerialPorts: () async => const <SerialPortInfo>[],
        ),
      );
      await _hoverTap(tester, find.byKey(const ValueKey('edit-serial-1')));
      await tester.pumpAndSettle();
      expect(find.text('Serial Details'), findsOneWidget);

      String textOf(String key) => tester
          .widget<EditableText>(
            find.descendant(
              of: find.byKey(ValueKey(key)),
              matching: find.byType(EditableText),
            ),
          )
          .controller
          .text;
      Future<void> type(String key, String value) => tester.enterText(
        find.descendant(
          of: find.byKey(ValueKey(key)),
          matching: find.byType(EditableText),
        ),
        value,
      );

      await type('serial-label', 'console (edited)');
      // Line parameters live under the advanced disclosure; expanding it also
      // verifies that local editor UI state survives the breakpoint crossing.
      await tester.tap(find.byKey(const ValueKey('serial-advanced')));
      await tester.pumpAndSettle();
      await type('serial-user', 'serial-draft');
      await tester.pumpAndSettle();

      void expectDraft() {
        expect(textOf('serial-label'), 'console (edited)');
        expect(textOf('serial-user'), 'serial-draft');
      }

      tester.view.physicalSize = const Size(800, 900);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('hosts-details-overlay')),
        findsOneWidget,
      );
      expectDraft();

      tester.view.physicalSize = const Size(1400, 900);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('hosts-details-overlay')), findsNothing);
      expectDraft();
      expect(tester.takeException(), isNull);
    },
  );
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
