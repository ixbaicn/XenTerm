import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shadcn_flutter/shadcn_flutter.dart';
import 'package:xenterm_app/bridge/native_bridge.dart';
import 'package:xenterm_app/data/hosts.dart';
import 'package:xenterm_app/screens/terminal/sftp_view.dart';
import 'package:xenterm_app/terminal/core_settings.dart';
import 'package:xenterm_app/theme/app_theme.dart';

Widget _app(Widget child, {double width = 1000, double height = 700}) =>
    ShadcnApp(
      theme: ThemeData(colorScheme: xtDarkScheme()),
      home: Scaffold(
        child: SizedBox(width: width, height: height, child: child),
      ),
    );

/// Gives the test a real window size so the responsive breakpoints can be
/// exercised; the default 800×600 surface would clamp every layout.
void _useSurface(WidgetTester tester, {required Size size}) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
}

const _snapshot = SftpSnapshot(
  path: '/home/me',
  entries: [
    SftpEntry(
      name: 'logs',
      path: '/home/me/logs',
      isDir: true,
      size: 0,
      modified: 0,
      mode: 0,
    ),
    SftpEntry(
      name: 'notes.txt',
      path: '/home/me/notes.txt',
      isDir: false,
      size: 2048,
      modified: 1760000000,
      mode: 420, // 0o644
    ),
  ],
  tree: [
    SftpTreeNode(
      path: '/',
      name: '/',
      depth: 0,
      expanded: true,
      hasChildren: true,
    ),
    SftpTreeNode(
      path: '/home',
      name: 'home',
      depth: 1,
      expanded: true,
      hasChildren: true,
    ),
  ],
);

const _host = Host(id: 'sftp-test', label: 'S', address: 'localhost');

const _transferSnapshot = SftpSnapshot(
  path: '/home/me',
  entries: [
    SftpEntry(
      name: 'notes.txt',
      path: '/home/me/notes.txt',
      isDir: false,
      size: 2048,
      modified: 1760000000,
      mode: 420,
    ),
  ],
  transfers: [
    SftpTransfer(
      id: 't1',
      name: 'big.iso',
      upload: false,
      transferred: 512,
      total: 2048,
      state: 0,
      message: '',
    ),
  ],
);

/// Forty rows so the file list is taller than the test viewport; used to check
/// that keyboard selection scrolls the list instead of walking off-screen.
SftpSnapshot _manySnapshot() => SftpSnapshot(
  path: '/home/me',
  entries: [
    for (var i = 0; i < 40; i++)
      SftpEntry(
        name: 'file${i.toString().padLeft(2, '0')}.txt',
        path: '/home/me/file${i.toString().padLeft(2, '0')}.txt',
        isDir: false,
        size: 1024,
        modified: 1760000000,
        mode: 420,
      ),
  ],
);

void main() {
  testWidgets(
    'the browser lists a snapshot and opens a folder on double click',
    (tester) async {
      _useSurface(tester, size: const Size(1400, 800));
      String? opened;
      await tester.pumpWidget(
        _app(
          SftpBrowser(
            snapshot: _snapshot,
            onOpenDirectory: (path) => opened = path,
          ),
          width: 1400,
          height: 800,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('/home/me'), findsOneWidget);
      expect(find.text('logs'), findsOneWidget);
      expect(find.text('notes.txt'), findsOneWidget);
      expect(find.text('2.0 KB'), findsOneWidget);
      expect(find.text('rw-r--r--'), findsOneWidget);
      final row = find.byKey(const ValueKey('sftp-/home/me/logs'));

      // A single click only selects; the row must not navigate.
      await tester.tap(row);
      await tester.pump(const Duration(milliseconds: 400));
      expect(opened, isNull);

      // A real double click opens the folder.
      await tester.tap(row);
      await tester.pump(const Duration(milliseconds: 60));
      await tester.tap(row);
      await tester.pumpAndSettle();
      expect(opened, '/home/me/logs');
    },
  );

  testWidgets('selection drives download and delete commands', (tester) async {
    SftpEntry? downloaded;
    SftpEntry? deleted;
    await tester.pumpWidget(
      _app(
        SftpBrowser(
          snapshot: _snapshot,
          onDownload: (entry) => downloaded = entry,
          onDelete: (entry) => deleted = entry,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('sftp-/home/me/notes.txt')));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.byIcon(LucideIcons.download));
    await tester.pumpAndSettle();
    expect(downloaded?.path, '/home/me/notes.txt');

    await tester.tap(find.byIcon(LucideIcons.trash2));
    await tester.pumpAndSettle();
    expect(find.textContaining('Delete “notes.txt”'), findsOneWidget);
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(deleted?.path, '/home/me/notes.txt');
  });

  testWidgets('double-clicking a file triggers the download callback', (
    tester,
  ) async {
    SftpEntry? downloaded;
    await tester.pumpWidget(
      _app(
        SftpBrowser(
          snapshot: _snapshot,
          onDownload: (entry) => downloaded = entry,
          onOpenDirectory: (_) {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    final row = find.byKey(const ValueKey('sftp-/home/me/notes.txt'));
    await tester.tap(row);
    await tester.pump(const Duration(milliseconds: 60));
    await tester.tap(row);
    await tester.pumpAndSettle();
    expect(downloaded?.path, '/home/me/notes.txt');
  });

  testWidgets('new folder creates through the callback', (tester) async {
    String? created;
    await tester.pumpWidget(
      _app(
        SftpBrowser(
          snapshot: _snapshot,
          onCreateFolder: (name) => created = name,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(LucideIcons.folderPlus));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.descendant(
        of: find.byKey(const ValueKey('sftp-new-folder-name')),
        matching: find.byType(EditableText),
      ),
      'backups',
    );
    await tester.tap(find.text('Create'));
    await tester.pumpAndSettle();
    expect(created, 'backups');
  });

  testWidgets('the folder tree expands and opens directories', (tester) async {
    String? opened;
    String? toggled;
    await tester.pumpWidget(
      _app(
        SftpTree(
          nodes: const [
            SftpTreeNode(
              path: '/',
              name: '/',
              depth: 0,
              expanded: true,
              hasChildren: true,
            ),
            SftpTreeNode(
              path: '/docs',
              name: 'docs',
              depth: 1,
              expanded: false,
              hasChildren: true,
            ),
          ],
          onOpen: (path) => opened = path,
          onToggle: (path) => toggled = path,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('docs'), findsOneWidget);
    await tester.tap(find.text('docs'));
    await tester.pumpAndSettle();
    expect(opened, '/docs');
    await tester.tap(find.byIcon(LucideIcons.chevronRight));
    await tester.pumpAndSettle();
    expect(toggled, '/docs');
  });

  testWidgets('errors and empty folders are explicit', (tester) async {
    await tester.pumpWidget(
      _app(
        const SftpBrowser(
          snapshot: SftpSnapshot(path: '/root', error: 'Permission denied'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Permission denied'), findsOneWidget);
  });

  testWidgets('a 600 px window is overflow-free with a working folder drawer', (
    tester,
  ) async {
    _useSurface(tester, size: const Size(600, 800));
    final session = _DownloadFakeSession();
    await tester.pumpWidget(
      _app(
        SftpView(host: _host, sessionStarter: () => session),
        width: 600,
        height: 800,
      ),
    );
    await tester.pump(const Duration(milliseconds: 350));
    expect(tester.takeException(), isNull);

    // The toolbar is iconified but present, and the file list is compact: no
    // table header, just name + size subtitle.
    expect(find.byKey(const ValueKey('sftp-tree-toggle')), findsOneWidget);
    expect(find.text('notes.txt'), findsOneWidget);
    expect(find.text('2.0 KB'), findsOneWidget);
    expect(find.text('Modified'), findsNothing);

    // The tree starts hidden and is toggled through the toolbar button.
    expect(find.byKey(const ValueKey('sftp-tree-drawer')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('sftp-tree-toggle')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('sftp-tree-drawer')), findsOneWidget);
    expect(find.text('home'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('sftp-tree-close')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('sftp-tree-drawer')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('720-1024 keeps the tree as a drawer and only the Size column', (
    tester,
  ) async {
    _useSurface(tester, size: const Size(900, 800));
    final session = _DownloadFakeSession();
    await tester.pumpWidget(
      _app(
        SftpView(host: _host, sessionStarter: () => session),
        width: 900,
        height: 800,
      ),
    );
    await tester.pump(const Duration(milliseconds: 350));
    expect(tester.takeException(), isNull);

    // Tree hidden by default, file list full width, medium band shows Size only.
    expect(find.text('home'), findsNothing);
    expect(find.byKey(const ValueKey('sftp-tree-drawer')), findsNothing);
    expect(find.text('Size'), findsOneWidget);
    expect(find.text('Modified'), findsNothing);
    expect(find.text('Mode'), findsNothing);

    await tester.tap(find.byKey(const ValueKey('sftp-tree-toggle')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('sftp-tree-drawer')), findsOneWidget);
    expect(find.text('home'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'from 1024 up the tree sits beside the list, Mode waits for wide',
    (tester) async {
      _useSurface(tester, size: const Size(1200, 800));
      final session = _DownloadFakeSession();
      await tester.pumpWidget(
        _app(
          SftpView(host: _host, sessionStarter: () => session),
          width: 1200,
          height: 800,
        ),
      );
      await tester.pump(const Duration(milliseconds: 350));
      expect(tester.takeException(), isNull);

      expect(find.text('home'), findsOneWidget);
      expect(find.byKey(const ValueKey('sftp-tree-drawer')), findsNothing);
      expect(find.text('Modified'), findsOneWidget);
      expect(find.text('Mode'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('wide windows add the Mode column', (tester) async {
    _useSurface(tester, size: const Size(1440, 800));
    final session = _DownloadFakeSession();
    await tester.pumpWidget(
      _app(
        SftpView(host: _host, sessionStarter: () => session),
        width: 1440,
        height: 800,
      ),
    );
    await tester.pump(const Duration(milliseconds: 350));
    expect(tester.takeException(), isNull);

    expect(find.text('home'), findsOneWidget);
    expect(find.text('Size'), findsOneWidget);
    expect(find.text('Modified'), findsOneWidget);
    expect(find.text('Mode'), findsOneWidget);
    expect(find.text('rw-r--r--'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the transfer strip is collapsible on a narrow window', (
    tester,
  ) async {
    _useSurface(tester, size: const Size(600, 800));
    final session = _DownloadFakeSession(current: _transferSnapshot);
    await tester.pumpWidget(
      _app(
        SftpView(host: _host, sessionStarter: () => session),
        width: 600,
        height: 800,
      ),
    );
    await tester.pump(const Duration(milliseconds: 350));
    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey('sftp-transfer-strip')), findsOneWidget);
    // Compact strips start collapsed: summary only, no progress bar.
    expect(find.textContaining('big.iso'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsNothing);
    await tester.tap(find.byKey(const ValueKey('sftp-transfer-toggle')));
    await tester.pumpAndSettle();
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('right-clicking a file row offers Download and Copy path', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        SftpBrowser(
          snapshot: _snapshot,
          onOpenDirectory: (_) {},
          onDownload: (_) {},
          onDelete: (_) {},
          onRefresh: () {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('sftp-/home/me/notes.txt')),
      buttons: kSecondaryMouseButton,
      kind: PointerDeviceKind.mouse,
    );
    await tester.pumpAndSettle();
    expect(find.text('Download'), findsOneWidget);
    expect(find.text('Copy path'), findsOneWidget);
    expect(find.text('Open'), findsOneWidget);
    expect(find.text('Delete'), findsOneWidget);
    // A row right-click must not also open the blank-space folder menu.
    expect(find.text('New folder'), findsNothing);
    expect(find.text('Upload'), findsNothing);
    expect(find.byKey(const ValueKey('xt-context-menu-panel')), findsOneWidget);
  });

  testWidgets('holding the right button on a file row keeps the row menu', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        SftpBrowser(
          snapshot: _snapshot,
          onOpenDirectory: (_) {},
          onDownload: (_) {},
          onDelete: (_) {},
          onRefresh: () {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    // Holding past the tap deadline used to arm both the row menu and the
    // blank-space menu; only the row menu may survive the release.
    final row = find.byKey(const ValueKey('sftp-/home/me/notes.txt'));
    final gesture = await tester.startGesture(
      tester.getCenter(row),
      buttons: kSecondaryMouseButton,
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump(const Duration(milliseconds: 150));
    await gesture.up();
    await tester.pumpAndSettle();
    expect(find.text('Download'), findsOneWidget);
    expect(find.text('Copy path'), findsOneWidget);
    expect(find.text('New folder'), findsNothing);
    expect(find.text('Upload'), findsNothing);
    expect(find.byKey(const ValueKey('xt-context-menu-panel')), findsOneWidget);
  });

  testWidgets('a blank right-click switches from the row menu to the folder '
      'menu in one click', (tester) async {
    await tester.pumpWidget(
      _app(
        SftpBrowser(
          snapshot: _snapshot,
          onOpenDirectory: (_) {},
          onDownload: (_) {},
          onDelete: (_) {},
          onRefresh: () {},
          onCreateFolder: (_) {},
          onUpload: () {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('sftp-/home/me/notes.txt')),
      buttons: kSecondaryMouseButton,
      kind: PointerDeviceKind.mouse,
    );
    await tester.pumpAndSettle();
    expect(find.text('Download'), findsOneWidget);

    // The first right-click outside the panel must both dismiss the row menu
    // and open the folder menu, not just dismiss.
    await tester.tapAt(
      const Offset(400, 400),
      buttons: kSecondaryMouseButton,
      kind: PointerDeviceKind.mouse,
    );
    await tester.pumpAndSettle();
    expect(find.text('New folder'), findsOneWidget);
    expect(find.text('Upload'), findsOneWidget);
    expect(find.text('Refresh'), findsOneWidget);
    expect(find.text('Download'), findsNothing);
    expect(find.text('Copy path'), findsNothing);
    expect(find.byKey(const ValueKey('xt-context-menu-panel')), findsOneWidget);
  });

  testWidgets('a directory context menu is navigation-only', (tester) async {
    await tester.pumpWidget(
      _app(
        SftpBrowser(
          snapshot: _snapshot,
          onOpenDirectory: (_) {},
          onDownload: (_) {},
          onDelete: (_) {},
          onRefresh: () {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('sftp-/home/me/logs')),
      buttons: kSecondaryMouseButton,
      kind: PointerDeviceKind.mouse,
    );
    await tester.pumpAndSettle();
    expect(find.text('Open'), findsOneWidget);
    expect(find.text('Copy path'), findsOneWidget);
    expect(find.text('Refresh'), findsOneWidget);
    expect(find.text('Download'), findsNothing);
  });

  testWidgets(
    'right-clicking the empty list background offers folder actions',
    (tester) async {
      await tester.pumpWidget(
        _app(
          SftpBrowser(
            snapshot: _snapshot,
            onOpenDirectory: (_) {},
            onCreateFolder: (_) {},
            onUpload: () {},
            onRefresh: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();
      // Two 34 px rows sit at the top of the list; this point is empty space.
      await tester.tapAt(
        const Offset(400, 400),
        buttons: kSecondaryMouseButton,
        kind: PointerDeviceKind.mouse,
      );
      await tester.pumpAndSettle();
      expect(find.text('New folder'), findsOneWidget);
      expect(find.text('Upload'), findsOneWidget);
      expect(find.text('Refresh'), findsOneWidget);
      // Blank-space right-click only offers the folder actions.
      expect(find.text('Open'), findsNothing);
      expect(find.text('Copy path'), findsNothing);
      expect(
        find.byKey(const ValueKey('xt-context-menu-panel')),
        findsOneWidget,
      );
    },
  );

  testWidgets('F5 refreshes and Delete opens the inline confirmation', (
    tester,
  ) async {
    var refreshed = 0;
    SftpEntry? deleted;
    await tester.pumpWidget(
      _app(
        SftpBrowser(
          snapshot: _snapshot,
          onOpenDirectory: (_) {},
          onDownload: (_) {},
          onDelete: (entry) => deleted = entry,
          onRefresh: () => refreshed++,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.f5);
    await tester.pump();
    expect(refreshed, 1);

    await tester.tap(find.byKey(const ValueKey('sftp-/home/me/notes.txt')));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.sendKeyEvent(LogicalKeyboardKey.delete);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('sftp-delete-confirm')), findsOneWidget);
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(deleted?.path, '/home/me/notes.txt');
  });

  testWidgets('Always ask opens the picker even when a folder is configured', (
    tester,
  ) async {
    var pickerCalls = 0;
    final controller = CoreSettingsController()
      ..settings = const CoreSettings(
        downloadDir: '/configured/downloads',
        downloadAlwaysAsk: true,
      )
      ..loaded = true;
    addTearDown(controller.dispose);
    final session = _DownloadFakeSession();
    await tester.pumpWidget(
      _app(
        SftpView(
          host: const Host(
            id: 'sftp-dir-test',
            label: 'S',
            address: 'localhost',
          ),
          settings: controller,
          sessionStarter: () => session,
          pickDownloadDirectory: () async {
            pickerCalls++;
            return '/picked';
          },
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 350));
    await tester.tap(find.byKey(const ValueKey('sftp-/home/me/notes.txt')));
    await tester.pump(const Duration(milliseconds: 350));
    await tester.tap(find.byIcon(LucideIcons.download));
    await tester.pumpAndSettle();
    expect(pickerCalls, 1);
    expect(session.downloads, ['/picked']);
  });

  testWidgets('a configured folder is used directly when Always ask is off', (
    tester,
  ) async {
    var pickerCalls = 0;
    final controller = CoreSettingsController()
      ..settings = const CoreSettings(
        downloadDir: '/configured/downloads',
        downloadAlwaysAsk: false,
      )
      ..loaded = true;
    addTearDown(controller.dispose);
    final session = _DownloadFakeSession();
    await tester.pumpWidget(
      _app(
        SftpView(
          host: const Host(
            id: 'sftp-dir-test',
            label: 'S',
            address: 'localhost',
          ),
          settings: controller,
          sessionStarter: () => session,
          pickDownloadDirectory: () async {
            pickerCalls++;
            return '/picked';
          },
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 350));
    await tester.tap(find.byKey(const ValueKey('sftp-/home/me/notes.txt')));
    await tester.pump(const Duration(milliseconds: 350));
    await tester.tap(find.byIcon(LucideIcons.download));
    await tester.pumpAndSettle();
    expect(pickerCalls, 0);
    expect(session.downloads, ['/configured/downloads']);
  });

  testWidgets('arrow keys scroll the list so the selection stays visible', (
    tester,
  ) async {
    _useSurface(tester, size: const Size(1400, 500));
    await tester.pumpWidget(
      _app(
        SftpBrowser(snapshot: _manySnapshot(), onOpenDirectory: (_) {}),
        width: 1400,
        height: 500,
      ),
    );
    await tester.pumpAndSettle();
    final listKey = find.byKey(const ValueKey('sftp-file-list'));
    final scrollable = find.descendant(
      of: listKey,
      matching: find.byType(Scrollable),
    );
    final position = tester.state<ScrollableState>(scrollable).position;
    final listRect = tester.getRect(listKey);
    expect(position.pixels, 0);

    // Walk past the rows that fit: the offset follows the selection.
    for (var i = 0; i < 20; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    }
    await tester.pump();
    expect(position.pixels, greaterThan(0));
    final downRow = find.byKey(const ValueKey('sftp-/home/me/file19.txt'));
    expect(downRow, findsOneWidget);
    expect(tester.getRect(downRow).top, greaterThanOrEqualTo(listRect.top));
    expect(tester.getRect(downRow).bottom, lessThanOrEqualTo(listRect.bottom));

    // Walking back up pins the first row at offset 0 (head clamp).
    for (var i = 0; i < 25; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    }
    await tester.pump();
    expect(position.pixels, 0);
    final firstRow = find.byKey(const ValueKey('sftp-/home/me/file00.txt'));
    expect(tester.getRect(firstRow).top, greaterThanOrEqualTo(listRect.top));

    // The tail clamp holds: repeated Down stops on the last row, in range.
    for (var i = 0; i < 60; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    }
    await tester.pump();
    expect(
      find.byKey(const ValueKey('sftp-/home/me/file39.txt')),
      findsOneWidget,
    );
    expect(position.pixels, lessThanOrEqualTo(position.maxScrollExtent));

    // Compact rows are 46 px tall; the same reveal math applies.
    await tester.pumpWidget(
      _app(
        SftpBrowser(snapshot: _manySnapshot(), onOpenDirectory: (_) {}),
        width: 600,
        height: 400,
      ),
    );
    await tester.pumpAndSettle();
    final compactPosition = tester
        .state<ScrollableState>(
          find.descendant(
            of: find.byKey(const ValueKey('sftp-file-list')),
            matching: find.byType(Scrollable),
          ),
        )
        .position;
    for (var i = 0; i < 12; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    }
    await tester.pump();
    expect(compactPosition.pixels, greaterThan(0));
  });

  testWidgets('Escape in the new-folder field closes the bar', (tester) async {
    var created = '';
    var refreshed = 0;
    await tester.pumpWidget(
      _app(
        SftpBrowser(
          snapshot: _snapshot,
          onCreateFolder: (name) => created = name,
          onRefresh: () => refreshed++,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(LucideIcons.folderPlus));
    await tester.pumpAndSettle();
    final field = find.byKey(const ValueKey('sftp-new-folder-name'));
    expect(field, findsOneWidget);
    await tester.enterText(
      find.descendant(of: field, matching: find.byType(EditableText)),
      'draft',
    );
    await tester.pump();

    // Escape dismisses the bar without submitting the half-typed name.
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(field, findsNothing);
    expect(created, '');

    // The list takes the keyboard back, so its shortcuts still work.
    await tester.sendKeyEvent(LogicalKeyboardKey.f5);
    await tester.pump();
    expect(refreshed, 1);
  });

  testWidgets('the folder drawer keeps the file list from handling Enter', (
    tester,
  ) async {
    _useSurface(tester, size: const Size(600, 800));
    final session = _DownloadFakeSession();
    await tester.pumpWidget(
      _app(
        SftpView(host: _host, sessionStarter: () => session),
        width: 600,
        height: 800,
      ),
    );
    await tester.pump(const Duration(milliseconds: 350));

    // Select a folder first; the list's Enter would open it.
    await tester.tap(find.byKey(const ValueKey('sftp-/home/me/logs')));
    await tester.pump(const Duration(milliseconds: 400));
    final drawer = find.byKey(const ValueKey('sftp-tree-drawer'));
    expect(drawer, findsNothing);
    await tester.tap(find.byKey(const ValueKey('sftp-tree-toggle')));
    await tester.pumpAndSettle();
    expect(drawer, findsOneWidget);

    // The drawer owns the keyboard: Enter must not navigate behind it.
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(session.listed, isEmpty);

    // Closing the drawer returns the keyboard to the list.
    await tester.tap(find.byKey(const ValueKey('sftp-tree-close')));
    await tester.pumpAndSettle();
    expect(drawer, findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(session.listed, ['/home/me/logs']);
  });

  testWidgets('the root keeps Backspace and the parent action at /', (
    tester,
  ) async {
    final opened = <String>[];
    const rootSnapshot = SftpSnapshot(
      path: '/',
      entries: [
        SftpEntry(
          name: 'home',
          path: '/home',
          isDir: true,
          size: 0,
          modified: 0,
          mode: 0,
        ),
      ],
    );
    await tester.pumpWidget(
      _app(SftpBrowser(snapshot: rootSnapshot, onOpenDirectory: opened.add)),
    );
    await tester.pumpAndSettle();
    expect(find.text('/'), findsOneWidget);

    // Backspace on the list and the toolbar parent button both stay at "/".
    await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
    await tester.pump();
    expect(opened, ['/']);
    await tester.tap(find.byKey(const ValueKey('sftp-parent')));
    await tester.pump();
    expect(opened, ['/', '/']);
  });
}

/// Minimal fake SFTP session so the view's download-directory decision and the
/// responsive shell can be exercised without the native bridge.
class _DownloadFakeSession implements SftpSession {
  _DownloadFakeSession({this.current = _snapshot});

  final SftpSnapshot current;
  final List<String> downloads = [];

  /// Every directory the view asked the worker to list, in order.
  final List<String> listed = [];

  @override
  int get version => 1;

  @override
  SftpSnapshot? snapshot() => current;

  @override
  String? rawSnapshot() => null;

  @override
  bool list(String path) {
    listed.add(path);
    return true;
  }

  @override
  bool refresh() => true;
  @override
  bool toggleTree(String path) => true;

  @override
  bool download(String remote, String localDir) {
    downloads.add(localDir);
    return true;
  }

  @override
  bool upload(String local) => true;
  @override
  bool createFolder(String name) => true;
  @override
  bool delete(String path) => true;

  @override
  bool answerPrompt(
    int promptId, {
    required bool accept,
    String? username,
    String? password,
    String? text,
  }) => true;

  @override
  void close() {}
}
