/// Which kind of host the app is running on.
///
/// The desktop build owns a native window (custom title bar, drag regions,
/// keyboard shortcuts, local shells, serial ports) while the mobile build is a
/// touch app with a soft keyboard and no window manager at all. Every place
/// that branches on the host goes through this file so the answer stays in one
/// spot instead of spreading `Platform.isAndroid` checks across the tree.
library;

import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';

/// Test-only override: `true` forces the mobile branch, `false` the desktop
/// one, `null` follows the host. Widget tests cannot run on an Android/iOS
/// engine, and the platform branches are exactly what those tests need to see.
bool? debugPlatformOverride;

/// Android or iOS. Web is not a supported target for this client.
bool get isMobilePlatform =>
    debugPlatformOverride ??
    (!kIsWeb && (Platform.isAndroid || Platform.isIOS));

/// Windows, macOS or Linux: the build with a real native window.
bool get isDesktopPlatform =>
    debugPlatformOverride != null
        ? !debugPlatformOverride!
        : !kIsWeb && (Platform.isWindows || Platform.isMacOS || Platform.isLinux);

/// A touch-first mobile host, used for hit targets and menu affordances.
bool get usesTouchInput => isMobilePlatform;
