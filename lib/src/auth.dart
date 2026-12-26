/// Sign-up, sign-in and the session behind every signed-in call.
library;

import 'dart:async';
import 'dart:convert';

import 'api.dart';
import 'errors.dart';
import 'json.dart';
import 'session.dart';
import 'storage.dart';

const _refreshSkew = Duration(seconds: 30);

/// What a sign-in leads to: a session, or a second factor to give first.
sealed class SignInResult {}

sealed class _Step {}

/// What a sign-up leads to: a session, a second factor, or a code sent by email.
sealed class SignUpResult {}

/// Signed in; [session] holds the tokens and [user].
final class SignedIn implements SignInResult, SignUpResult, _Step {
  /// Creates the result.
  const SignedIn(this.session);

  /// The new session.
  final Session session;

  /// The signed-in user.
  User get user => session.user;
}

/// The account has a second factor: pass [mfaToken] and the code to [Auth.completeMfa].
final class MfaRequired implements SignInResult, SignUpResult, _Step {
  /// Creates the result.
  const MfaRequired({required this.mfaToken, required this.expiresAt});

  /// Proves the password step passed.
  final String mfaToken;

  /// When [mfaToken] stops working.
  final DateTime expiresAt;
}

/// A code was emailed: pass [verificationId] and the code to [Auth.confirmSignUp].
final class VerificationSent implements SignUpResult {
  /// Creates the result.
  const VerificationSent({required this.verificationId, required this.email});

  /// Names the pending sign-up.
  final String verificationId;

  /// Where the code went.
  final String email;
}

/// The app's end users: sign up and in, and the session that signs their calls.
final class Auth {
  /// Used by [PluggieClient]; build a client rather than this.
  Auth({
    required ApiCore core,
    required String environment,
    required SessionStorage storage,
    DateTime Function()? now,
  })  : _core = core,
        _base = '/api/v1/_svc/auth/id/${Uri.encodeComponent(environment)}',
        _storage = storage,
        _now = now ?? DateTime.now {
    core
      ..userToken = _accessToken
      ..refreshSession = _refreshOrFalse
      ..dropSession = _clear;
  }

  final ApiCore _core;
  final String _base;
  final SessionStorage _storage;
  final DateTime Function() _now;
  final _changes = StreamController<User?>.broadcast();

  Session? _session;
  Future<void>? _restoring;
  Future<Session>? _refreshing;

  /// The signed-in user, or null. Call [restore] once at start so a saved session is read.
  User? get user => _session?.user;

  /// The current session, or null.
  Session? get session => _session;

  /// Emits the user on sign-in and refresh, and null on sign-out.
  Stream<User?> get onChange => _changes.stream;

  /// Reads a session saved by [SessionStorage]; safe to call again.
  Future<User?> restore() async {
    await (_restoring ??= _load());
    return user;
  }

  Future<void> _load() async {
    final saved = await _storage.read();
    if (saved == null) return;
    try {
      final session = Session.fromJson(asObject(jsonDecode(saved)));
      if (session.refreshExpiresAt.isAfter(_now())) {
        _session = session;
        return;
      }
    } on FormatException {
      // A corrupt save is dropped below.
    } on ResponseFormatException {
      // A save from a different SDK version is dropped below.
    }
    await _storage.delete();
  }

  /// Registers a user. A [VerificationSent] answer means confirm with [confirmSignUp].
  Future<SignUpResult> signUp({
    required String email,
    required String password,
    String? name,
    DateTime? birthDate,
  }) async {
    final json = await _post('/sign-up', {
      'email': email,
      'password': password,
      if (name != null) 'name': name,
      if (birthDate != null)
        'birthDate': birthDate.toIso8601String().substring(0, 10),
    });
    final status = json.str('status');
    if (status == 'verification_sent') {
      return VerificationSent(
        verificationId: json.str('verificationId'),
        email: json.str('email'),
      );
    }
    return _signUpResult(json);
  }

  /// Finishes a sign-up with the emailed code.
  Future<SignInResult> confirmSignUp({
    required String verificationId,
    required String code,
  }) async =>
      _signInResult(
        await _post('/sign-up/confirm', {
          'verificationId': verificationId,
          'code': code,
        }),
      );

  /// Signs in with email and password.
  Future<SignInResult> signIn({
    required String email,
    required String password,
  }) async =>
      _signInResult(
        await _post('/sign-in', {'email': email, 'password': password}),
      );

  /// Gives the second factor's [code] for an [MfaRequired] answer.
  Future<SignedIn> completeMfa({
    required String mfaToken,
    required String code,
  }) async {
    final result = await _signInResult(
      await _post('/sign-in/mfa', {'mfaToken': mfaToken, 'code': code}),
    );
    if (result is SignedIn) return result;
    throw const ResponseFormatException(
      'The service asked for MFA again.',
      status: 200,
    );
  }

  /// Trades the refresh token for a new session. Calls made together share one refresh.
  Future<Session> refresh() =>
      _refreshing ??= _doRefresh().whenComplete(() => _refreshing = null);

  Future<Session> _doRefresh() async {
    await restore();
    final current = _session;
    if (current == null) {
      throw const AuthException.signedOut();
    }
    try {
      final json = await _post('/refresh', {
        'refreshToken': current.refreshToken,
      });
      return (await _signedIn(json)).session;
    } on AuthException {
      await _clear();
      rethrow;
    }
  }

  /// Ends the session: tells the service, and always forgets it locally.
  Future<void> signOut() async {
    await restore();
    final current = _session;
    try {
      if (current != null) {
        await _core.json(
          'POST',
          '$_base/sign-out',
          body: {'refreshToken': current.refreshToken},
          authed: false,
        );
      }
    } finally {
      await _clear();
    }
  }

  Future<JsonObject> _post(String path, JsonObject body) async => asObject(
        await _core.json('POST', '$_base$path', body: body, authed: false),
      );

  Future<SignInResult> _signInResult(JsonObject json) async {
    return switch (await _step(json)) {
      final SignedIn signedIn => signedIn,
      final MfaRequired mfa => mfa,
    };
  }

  Future<SignUpResult> _signUpResult(JsonObject json) async =>
      switch (await _step(json)) {
        final SignedIn signedIn => signedIn,
        final MfaRequired mfa => mfa,
      };

  Future<_Step> _step(JsonObject json) async {
    switch (json.str('status')) {
      case 'signed_in':
        return _signedIn(json);
      case 'mfa_required':
        return MfaRequired(
          mfaToken: json.str('mfaToken'),
          expiresAt: json.time('expiresAt'),
        );
      default:
        throw ResponseFormatException(
          'Unknown sign-in status "${json['status']}".',
          status: 200,
        );
    }
  }

  Future<SignedIn> _signedIn(JsonObject json) async {
    final session = Session.fromAnswer(json, _now());
    _session = session;
    await _storage.write(jsonEncode(session.toJson()));
    _changes.add(session.user);
    return SignedIn(session);
  }

  Future<void> _clear() async {
    final had = _session != null;
    _session = null;
    await _storage.delete();
    if (had) _changes.add(null);
  }

  Future<bool> _refreshOrFalse() async {
    try {
      await refresh();
      return true;
    } on AuthException {
      return false;
    }
  }

  Future<String?> _accessToken() async {
    await restore();
    final current = _session;
    if (current == null) return null;
    if (current.accessExpiresAt.difference(_now()) > _refreshSkew)
      return current.accessToken;
    try {
      return (await refresh()).accessToken;
    } on AuthException {
      return null;
    }
  }

  /// Closes [onChange]; call when the client is discarded.
  Future<void> close() => _changes.close();
}
