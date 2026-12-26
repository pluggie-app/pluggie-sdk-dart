/// Register a device for push notifications.
library;

import 'api.dart';

/// The push channel a device token belongs to.
enum PushPlatform {
  /// Apple Push Notification service.
  ios,

  /// Firebase Cloud Messaging on Android.
  android,

  /// Web Push.
  web,
}

/// The signed-in user's devices.
final class Push {
  /// Used by [PluggieClient]; build a client rather than this.
  const Push(this._core);

  final ApiCore _core;

  /// Registers [token] for the signed-in user; repeating it is harmless.
  Future<void> register({
    required String token,
    required PushPlatform platform,
  }) async {
    _requireToken(token);
    await _core.json(
      'POST',
      '/api/v1/_svc/notify/me/devices',
      body: {'token': token, 'platform': platform.name},
      idempotencyKey: _core.newKey(),
    );
  }

  /// Stops pushes to [token], for example on sign-out.
  Future<void> unregister({required String token}) async {
    _requireToken(token);
    await _core.json(
      'POST',
      '/api/v1/_svc/notify/me/devices/unregister',
      body: {'token': token},
      idempotencyKey: _core.newKey(),
    );
  }

  void _requireToken(String token) {
    if (token.isEmpty)
      throw ArgumentError.value(token, 'token', 'must not be empty');
  }
}
