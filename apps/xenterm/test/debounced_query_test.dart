import 'package:flutter_test/flutter_test.dart';
import 'package:xenterm_app/widgets/debounced_query.dart';

/// The shared search debounce: immediate text for actions, throttled publish
/// for the results area.
void main() {
  testWidgets('publishes the query only after the debounce', (tester) async {
    final query = DebouncedQuery();
    addTearDown(query.dispose);
    final published = <String>[];
    query.addListener(() => published.add(query.value));

    query.update('a');
    query.update('ab');
    // The raw text is available immediately; listeners are not.
    expect(query.raw, 'ab');
    expect(query.value, isEmpty);
    expect(published, isEmpty);

    await tester.pump(const Duration(milliseconds: 90));
    expect(query.value, 'ab');
    expect(published, ['ab']);
  });

  testWidgets('clear drops the pending debounce and empties the query', (
    tester,
  ) async {
    final query = DebouncedQuery();
    addTearDown(query.dispose);

    query.update('host');
    query.clear();
    await tester.pump(const Duration(milliseconds: 120));
    expect(query.raw, isEmpty);
    expect(query.value, isEmpty);
  });

  testWidgets('dispose cancels the pending timer', (tester) async {
    final query = DebouncedQuery();
    query.update('x');
    query.dispose();
    // A publish after dispose would throw; pumping past the debounce must be a
    // no-op instead.
    await tester.pump(const Duration(milliseconds: 120));
  });
}
