/// Strict readers for decoded JSON.
library;

import 'errors.dart';

/// A decoded JSON object.
typedef JsonObject = Map<String, Object?>;

/// Reads [value] as an object, or throws [ResponseFormatException].
JsonObject asObject(Object? value, {int status = 200}) {
  if (value is Map<String, Object?>) return value;
  throw ResponseFormatException('Expected a JSON object.', status: status);
}

/// Runs [decode], turning a shape error into a [ResponseFormatException].
T decodeResponse<T>(T Function() decode, {int status = 200}) {
  try {
    return decode();
  } on TypeError catch (e) {
    throw ResponseFormatException(
      'The answer does not match the expected shape: $e',
      status: status,
    );
  } on FormatException catch (e) {
    throw ResponseFormatException(
      'The answer is not valid: ${e.message}',
      status: status,
    );
  }
}

/// Typed field readers; each throws [ResponseFormatException] when the field is missing or wrong.
extension JsonFields on JsonObject {
  Never _bad(String key, String want) => throw ResponseFormatException(
        'Field "$key" should be $want.',
        status: 200,
      );

  /// A required string.
  String str(String key) {
    final v = this[key];
    return v is String ? v : _bad(key, 'a string');
  }

  /// A string or null.
  String? optStr(String key) {
    final v = this[key];
    return v == null || v is String
        ? v as String?
        : _bad(key, 'a string or null');
  }

  /// A required bool.
  bool boolean(String key) {
    final v = this[key];
    return v is bool ? v : _bad(key, 'a boolean');
  }

  /// A required whole number.
  int integer(String key) {
    final v = this[key];
    return v is int ? v : _bad(key, 'an integer');
  }

  /// A required list of strings.
  List<String> strList(String key) {
    final v = this[key];
    if (v is List<Object?> && v.every((e) => e is String))
      return v.cast<String>();
    return _bad(key, 'a list of strings');
  }

  /// A required ISO 8601 time.
  DateTime time(String key) {
    final v = DateTime.tryParse(str(key));
    return v ?? _bad(key, 'an ISO 8601 time');
  }

  /// An ISO 8601 time or null.
  DateTime? optTime(String key) => this[key] == null ? null : time(key);
}
