/// The signed-in user and the tokens that keep them signed in.
library;

import 'json.dart';

/// A user of the app, as the Auth service reports them.
final class User {
  /// Creates a user.
  const User({
    required this.id,
    required this.email,
    required this.emailVerified,
    required this.status,
    required this.providers,
    required this.mfa,
    required this.createdAt,
    this.name,
    this.lastSignInAt,
  });

  /// Reads a user from the service's JSON.
  factory User.fromJson(JsonObject json) => User(
        id: json.str('id'),
        email: json.str('email'),
        emailVerified: json.boolean('emailVerified'),
        name: json.optStr('name'),
        status: json.str('status'),
        providers: json.strList('providers'),
        mfa: json.boolean('mfa'),
        lastSignInAt: json.optTime('lastSignInAt'),
        createdAt: json.time('createdAt'),
      );

  /// The user's id.
  final String id;

  /// The sign-in email.
  final String email;

  /// Whether the email was confirmed.
  final bool emailVerified;

  /// The display name, when set.
  final String? name;

  /// The account status, such as `active`.
  final String status;

  /// The sign-in methods linked to the account.
  final List<String> providers;

  /// Whether a second factor is enrolled.
  final bool mfa;

  /// The last sign-in, when there was one.
  final DateTime? lastSignInAt;

  /// When the account was made.
  final DateTime createdAt;

  /// The JSON form, readable by [User.fromJson].
  JsonObject toJson() => {
        'id': id,
        'email': email,
        'emailVerified': emailVerified,
        'name': name,
        'status': status,
        'providers': providers,
        'mfa': mfa,
        'lastSignInAt': lastSignInAt?.toUtc().toIso8601String(),
        'createdAt': createdAt.toUtc().toIso8601String(),
      };
}

/// A signed-in session: the short-lived access token and the refresh token behind it.
final class Session {
  /// Creates a session.
  const Session({
    required this.accessToken,
    required this.accessExpiresAt,
    required this.refreshToken,
    required this.refreshExpiresAt,
    required this.user,
  });

  /// Reads the service's `signed_in` answer; [now] dates the access token's `expiresIn`.
  factory Session.fromAnswer(JsonObject json, DateTime now) => Session(
        accessToken: json.str('accessToken'),
        accessExpiresAt: now.add(Duration(seconds: json.integer('expiresIn'))),
        refreshToken: json.str('refreshToken'),
        refreshExpiresAt: json.time('refreshExpiresAt'),
        user: User.fromJson(asObject(json['user'])),
      );

  /// Reads a session saved by [toJson].
  factory Session.fromJson(JsonObject json) => Session(
        accessToken: json.str('accessToken'),
        accessExpiresAt: json.time('accessExpiresAt'),
        refreshToken: json.str('refreshToken'),
        refreshExpiresAt: json.time('refreshExpiresAt'),
        user: User.fromJson(asObject(json['user'])),
      );

  /// Sent as `X-User-Token`; valid for about ten minutes.
  final String accessToken;

  /// When [accessToken] stops working.
  final DateTime accessExpiresAt;

  /// Trades for a new access token.
  final String refreshToken;

  /// When [refreshToken] stops working.
  final DateTime refreshExpiresAt;

  /// The user the session belongs to.
  final User user;

  /// The JSON form for [SessionStorage]; it holds secrets, so keep it in secure storage.
  JsonObject toJson() => {
        'accessToken': accessToken,
        'accessExpiresAt': accessExpiresAt.toUtc().toIso8601String(),
        'refreshToken': refreshToken,
        'refreshExpiresAt': refreshExpiresAt.toUtc().toIso8601String(),
        'user': user.toJson(),
      };
}
