import 'package:flutter_test/flutter_test.dart';
import 'package:shadcn_flutter/shadcn_flutter.dart';
import 'package:xenterm_app/bridge/native_bridge.dart';
import 'package:xenterm_app/screens/terminal/terminal_tools_panel.dart';
import 'package:xenterm_app/theme/app_fonts.dart';
import 'package:xenterm_app/theme/app_theme.dart';

Widget _app(Widget child, {double width = 300, double height = 900}) =>
    ShadcnApp(
      theme: ThemeData(colorScheme: xtDarkScheme()),
      home: Scaffold(
        child: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(width: width, height: height, child: child),
        ),
      ),
    );

Future<void> _pumpAt(
  WidgetTester tester,
  Widget panel, {
  Size window = const Size(1600, 1100),
  double width = 300,
  double height = 900,
}) async {
  tester.view.physicalSize = window;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(_app(panel, width: width, height: height));
  await tester.pumpAndSettle();
}

Map<String, dynamic> _sample() => {
  'cpu_sampled': true,
  'cpu_percent': 0.42,
  'mem_used_kib': 1024 * 1024,
  'mem_total_kib': 2048 * 1024,
  'swap_used_kib': 0,
  'swap_total_kib': 0,
  'user': 'demo',
  'net': [
    {'name': 'eth0', 'rx': 4096, 'tx': 2048},
  ],
  'disks': [
    {'path': '/', 'available': 600000, 'total': 1000000},
  ],
  'gpus': [
    {
      'name': 'Test GPU',
      'util_percent': 35.0,
      'mem_used_mib': 1024,
      'mem_total_mib': 8192,
      'temp_c': 51,
    },
  ],
};

List<QuickCommand> _snippets() => const [
  QuickCommand(index: 0, name: 'Reload nginx', command: 'sudo nginx -s reload'),
  QuickCommand(index: 1, name: 'Deploy', command: 'git pull && deploy'),
  QuickCommand(index: 2, name: 'Disk usage', command: 'df -h'),
  QuickCommand(index: 3, name: 'Network', command: 'ip addr'),
  QuickCommand(index: 4, name: 'Memory', command: 'free -m'),
  QuickCommand(index: 5, name: 'Uptime', command: 'uptime'),
];

Widget _panel({
  TerminalSessionStatus status = TerminalSessionStatus.connected,
  String? resourceState,
  Map<String, dynamic>? resource,
  String search = '',
  int matchCount = 0,
  List<QuickCommand> snippets = const [],
}) => TerminalToolsPanel(
  fonts: AppFonts(),
  status: status,
  resourceState: resourceState,
  resource: resource,
  search: search,
  matchCount: matchCount,
  snippets: snippets,
  onSearch: (_) {},
  onClear: () {},
  onCopy: () {},
  onReconnect: () {},
);

void main() {
  testWidgets('the system panel renders live resource samples', (tester) async {
    await _pumpAt(
      tester,
      _panel(resourceState: 'available', resource: _sample()),
    );

    expect(find.byKey(const ValueKey('terminal-resource-cpu')), findsOne);
    expect(find.text('42%'), findsOne);
    expect(find.text('1.0 GiB / 2.0 GiB'), findsOne);
    expect(find.text('40%'), findsOne);
    expect(find.text('35% · 51°C'), findsOne);
    expect(find.textContaining('matching'), findsNothing);
  });

  testWidgets('unsupported and waiting states are stated, not hidden', (
    tester,
  ) async {
    await _pumpAt(tester, _panel(resourceState: 'unsupported'));
    expect(find.text('Not available on this host'), findsOne);

    await _pumpAt(tester, _panel(resourceState: 'waiting'));
    expect(find.text('Measuring…'), findsOne);
  });

  testWidgets('the panel derives its session status from the enum, not a '
      'full screen snapshot', (tester) async {
    await _pumpAt(tester, _panel());
    expect(find.text('Connected'), findsOne);

    await _pumpAt(tester, _panel(status: TerminalSessionStatus.disconnected));
    expect(find.text('Disconnected'), findsOne);
    expect(find.text('Connected'), findsNothing);
  });

  testWidgets('the match counter pluralises and reflects the cached count', (
    tester,
  ) async {
    await _pumpAt(tester, _panel(search: 'Err', matchCount: 1));
    expect(find.text('1 match in view'), findsOne);

    await _pumpAt(tester, _panel(search: 'Err', matchCount: 7));
    expect(find.text('7 matches in view'), findsOne);

    // Empty query shows the shortcut hint, never a stale count.
    await _pumpAt(tester, _panel(matchCount: 7));
    expect(find.text('Ctrl+Shift+F'), findsOne);
    expect(find.textContaining('in view'), findsNothing);
  });

  testWidgets('the panel fits the narrow drawer (220px) without overflowing', (
    tester,
  ) async {
    await _pumpAt(
      tester,
      _panel(
        resourceState: 'available',
        resource: _sample(),
        snippets: _snippets(),
        search: 'Err',
        matchCount: 7,
      ),
      window: const Size(600, 800),
      width: 220,
      height: 560,
    );
    expect(tester.takeException(), isNull);
    // Every section still exists; the scroll view makes the tail reachable.
    expect(find.byType(SingleChildScrollView), findsOneWidget);
    expect(find.byKey(const ValueKey('terminal-search')), findsOneWidget);
    expect(find.byKey(const ValueKey('terminal-size-down')), findsOneWidget);
    expect(find.text('Reconnect'), findsOneWidget);
  });

  testWidgets('a short drawer scrolls instead of clipping the controls', (
    tester,
  ) async {
    await _pumpAt(
      tester,
      _panel(
        resourceState: 'available',
        resource: _sample(),
        snippets: _snippets(),
      ),
      window: const Size(600, 800),
      width: 260,
      height: 260,
    );
    expect(tester.takeException(), isNull);

    final scrollable = find.byType(SingleChildScrollView);
    expect(scrollable, findsOneWidget);
    await tester.drag(scrollable, const Offset(0, -400));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey('terminal-size-up')), findsOneWidget);
  });
}
