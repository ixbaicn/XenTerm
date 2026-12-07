import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shadcn_flutter/shadcn_flutter.dart';
import 'package:xenterm_app/screens/terminal/connection_prompt.dart';
import 'package:xenterm_app/theme/app_theme.dart';

Widget _app(Widget child) => ShadcnApp(
  theme: ThemeData(colorScheme: xtDarkScheme()),
  home: Scaffold(child: SizedBox(width: 800, height: 600, child: child)),
);

/// The channel [openFiles] uses when no platform plugin is registered (as in
/// widget tests). Returning `null` stands for "the user cancelled".
const _fileSelectorChannel = MethodChannel('plugins.flutter.io/file_selector');

void _mockFilePicker(
  WidgetTester tester,
  FutureOr<List<String>?> Function() pick,
) {
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    _fileSelectorChannel,
    (call) async => pick(),
  );
  addTearDown(() {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      _fileSelectorChannel,
      null,
    );
  });
}

void main() {
  testWidgets('host-key prompt shows the fingerprint and trusts on demand', (
    tester,
  ) async {
    bool? accepted;
    await tester.pumpWidget(
      _app(
        ConnectionPromptBanner(
          prompt: const {
            'kind': 'host_key',
            'host': '10.0.0.2',
            'port': 22,
            'key_type': 'ssh-ed25519',
            'fingerprint': 'SHA256:abc',
            'changed': false,
          },
          onAnswer: (value, {username, password, text}) => accepted = value,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.textContaining('Unknown host key for 10.0.0.2:22'),
      findsOneWidget,
    );
    expect(find.textContaining('SHA256:abc'), findsOneWidget);
    await tester.tap(find.text('Trust'));
    await tester.pumpAndSettle();
    expect(accepted, isTrue);
  });

  testWidgets('rz upload prompt cancels through the shared answer callback', (
    tester,
  ) async {
    bool? accepted;
    await tester.pumpWidget(
      _app(
        ConnectionPromptBanner(
          prompt: const {'kind': 'zmodem_files'},
          onAnswer: (value, {username, password, text}) => accepted = value,
          onAnswerFiles: (_, _) {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('upload files through rz'), findsOneWidget);
    expect(find.text('Choose files…'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(accepted, isFalse);
  });

  testWidgets('an empty file selection cancels the prompt with its id', (
    tester,
  ) async {
    _mockFilePicker(tester, () => null);
    int? answeredId;
    List<String>? answeredFiles;
    await tester.pumpWidget(
      _app(
        ConnectionPromptBanner(
          prompt: const {'id': 41, 'kind': 'zmodem_files'},
          onAnswer: (value, {username, password, text}) {},
          onAnswerFiles: (promptId, files) {
            answeredId = promptId;
            answeredFiles = files;
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Choose files…'));
    await tester.pumpAndSettle();

    expect(answeredId, 41, reason: 'the cancel answer targets the open prompt');
    expect(
      answeredFiles,
      isEmpty,
      reason: 'an empty file list is how the core reads "transfer cancelled"',
    );
  });

  testWidgets('an empty selection without a file callback cancels the prompt', (
    tester,
  ) async {
    _mockFilePicker(tester, () => null);
    bool? accepted;
    await tester.pumpWidget(
      _app(
        ConnectionPromptBanner(
          prompt: const {'id': 8, 'kind': 'zmodem_files'},
          onAnswer: (value, {username, password, text}) => accepted = value,
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Choose files…'));
    await tester.pumpAndSettle();

    expect(accepted, isFalse);
  });

  testWidgets('a non-empty file selection sends the picked paths', (
    tester,
  ) async {
    _mockFilePicker(tester, () => ['/tmp/a.log', '/tmp/b.log']);
    int? answeredId;
    List<String>? answeredFiles;
    await tester.pumpWidget(
      _app(
        ConnectionPromptBanner(
          prompt: const {'id': 12, 'kind': 'zmodem_files'},
          onAnswer: (value, {username, password, text}) {},
          onAnswerFiles: (promptId, files) {
            answeredId = promptId;
            answeredFiles = files;
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Choose files…'));
    await tester.pumpAndSettle();

    expect(answeredId, 12);
    expect(answeredFiles, ['/tmp/a.log', '/tmp/b.log']);
  });

  testWidgets('a prompt replaced while the picker is open answers its own id', (
    tester,
  ) async {
    final picker = Completer<List<String>?>();
    _mockFilePicker(tester, () => picker.future);
    int? answeredId;
    List<String>? answeredFiles;

    Widget banner(int id) => _app(
      ConnectionPromptBanner(
        prompt: {'id': id, 'kind': 'zmodem_files'},
        onAnswer: (value, {username, password, text}) {},
        onAnswerFiles: (promptId, files) {
          answeredId = promptId;
          answeredFiles = files;
        },
      ),
    );

    await tester.pumpWidget(banner(7));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Choose files…'));
    await tester.pump();

    // The core replaces the pending prompt while the native dialog is open.
    await tester.pumpWidget(banner(99));
    await tester.pump();

    picker.complete(['/tmp/report.zip']);
    await tester.pumpAndSettle();

    expect(
      answeredId,
      7,
      reason:
          'the id saved before the picker opened is the one that is answered',
    );
    expect(answeredFiles, ['/tmp/report.zip']);
  });

  testWidgets('zmodem_receive shows name and size and accepts on demand', (
    tester,
  ) async {
    bool? accepted;
    await tester.pumpWidget(
      _app(
        ConnectionPromptBanner(
          prompt: const {
            'id': 3,
            'kind': 'zmodem_receive',
            'name': 'report.zip',
            'size': 2048,
          },
          onAnswer: (value, {username, password, text}) => accepted = value,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.textContaining('Remote wants to send report.zip'),
      findsOneWidget,
    );
    expect(find.textContaining('2.0 KB'), findsOneWidget);
    expect(find.textContaining('via sz'), findsOneWidget);
    expect(find.text('Cancel'), findsOneWidget);
    expect(find.text('Accept'), findsOneWidget);

    await tester.tap(find.text('Accept'));
    await tester.pumpAndSettle();
    expect(accepted, isTrue);
  });

  testWidgets('credential prompt forwards the typed password', (tester) async {
    String? captured;
    await tester.pumpWidget(
      _app(
        ConnectionPromptBanner(
          prompt: const {
            'kind': 'credential',
            'host': '10.0.0.2',
            'user': 'demo',
            'need_user': false,
            'need_password': true,
          },
          onAnswer: (value, {username, password, text}) {
            captured = password;
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(EditableText).last, 'secret');
    await tester.tap(find.text('Continue'));
    await tester.pumpAndSettle();
    expect(captured, 'secret');
  });
}
