/// Debounced search text for the list screens.
///
/// A search field must stay responsive (it is its own editable widget), but the
/// list behind it should not re-filter on every keystroke: rebuilding a few
/// hundred cards per character is what turns typing into dropped frames. This
/// notifier publishes the *filtered* query at most once per [debounce], so the
/// screen can wrap only its results area in a `ValueListenableBuilder` and
/// leave the header/toolbar untouched.
///
/// [raw] is the immediate text (quick-connect style actions read it), while
/// [value] — the `ValueNotifier` payload — is the debounced one.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';

class DebouncedQuery extends ValueNotifier<String> {
  DebouncedQuery({this.debounce = const Duration(milliseconds: 80)})
    : super('');

  /// Delay before a keystroke burst is published to the results area.
  final Duration debounce;

  Timer? _timer;
  bool _disposed = false;
  String _raw = '';

  /// The text as typed, without waiting for the debounce.
  String get raw => _raw;

  /// Records new text and schedules the debounced publish.
  void update(String text) {
    if (text == _raw && value == text) return;
    _raw = text;
    _timer?.cancel();
    _timer = Timer(debounce, () {
      if (_disposed) return;
      value = _raw;
    });
  }

  /// Clears both the raw text and the published query immediately.
  void clear() {
    _timer?.cancel();
    _raw = '';
    if (value.isNotEmpty) value = '';
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    super.dispose();
  }
}
