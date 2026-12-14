import 'package:flutter/services.dart';

class AccessibilityBridgeException implements Exception {
  final String message;
  const AccessibilityBridgeException(this.message);

  @override
  String toString() => message;
}

/// Typed wrapper around the `com.kyra/accessibility` MethodChannel
/// (implemented by MainActivity.kt + KyraAccessibilityService.kt).
class AccessibilityBridge {
  static const _channel = MethodChannel('com.kyra/accessibility');

  Future<bool> isServiceEnabled() async {
    try {
      return await _channel.invokeMethod<bool>('isServiceEnabled') ?? false;
    } on PlatformException {
      return false;
    }
  }

  Future<void> openAccessibilitySettings() =>
      _channel.invokeMethod<void>('openAccessibilitySettings');

  Future<String> captureUiTree() async {
    try {
      final tree = await _channel.invokeMethod<String>('captureUiTree');
      if (tree == null || tree.isEmpty) {
        throw const AccessibilityBridgeException(
          'Empty UI tree — is another app in the foreground?',
        );
      }
      return tree;
    } on PlatformException catch (e) {
      throw AccessibilityBridgeException(
        e.message ?? 'captureUiTree failed (${e.code})',
      );
    }
  }

  Future<({bool success, String message})> executeAction(
    Map<String, dynamic> action,
  ) async {
    try {
      final result = await _channel.invokeMethod<Map<dynamic, dynamic>>(
        'executeAction',
        {'action': action},
      );
      return (
        success: result?['success'] as bool? ?? false,
        message: result?['message'] as String? ?? 'no message from native side',
      );
    } on PlatformException catch (e) {
      return (
        success: false,
        message: e.message ?? 'executeAction failed (${e.code})',
      );
    }
  }

  Future<void> moveTaskToBack() =>
      _channel.invokeMethod<void>('moveTaskToBack');

  Future<void> showToast(String message) =>
      _channel.invokeMethod<void>('showToast', {'message': message});

  Future<void> bringAppToFront() =>
      _channel.invokeMethod<void>('bringAppToFront');

  /// Types into the focused (or first editable) input; false if none found.
  Future<bool> typeIntoFocusedInput(String text, {bool submit = true}) async {
    try {
      return await _channel.invokeMethod<bool>('typeIntoFocusedInput', {
            'text': text,
            'submit': submit,
          }) ??
          false;
    } on PlatformException {
      return false;
    }
  }

  Future<bool> isAppInForeground(String appName) async {
    try {
      return await _channel.invokeMethod<bool>('isAppInForeground', {
            'appName': appName,
          }) ??
          false;
    } on PlatformException {
      return false;
    }
  }

  /// Hands [query] to the default search app (ACTION_WEB_SEARCH).
  Future<bool> webSearch(String query) async {
    try {
      return await _channel.invokeMethod<bool>('webSearch', {'query': query}) ??
          false;
    } on PlatformException {
      return false;
    }
  }

  /// Opens in-app search where supported. Returns "opened_search",
  /// "launched_only" (app opened, search not), or "not_found".
  Future<String> mediaSearchInApp(
    String appName,
    String query, {
    bool autoPlay = false,
  }) async {
    try {
      return await _channel.invokeMethod<String>('mediaSearchInApp', {
            'appName': appName,
            'query': query,
            'autoPlay': autoPlay,
          }) ??
          'not_found';
    } on PlatformException {
      return 'not_found';
    }
  }

  /// Launches an installed app by name; false when no app matches.
  Future<bool> launchApp(String appName) async {
    try {
      return await _channel.invokeMethod<bool>('launchApp', {
            'appName': appName,
          }) ??
          false;
    } on PlatformException {
      return false;
    }
  }
}
