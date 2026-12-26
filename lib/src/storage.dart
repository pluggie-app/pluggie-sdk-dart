/// Where the signed-in session survives a restart.
library;

/// A place to keep one string. Flutter apps plug in secure storage (Keychain, Keystore);
/// the default keeps it in memory.
abstract interface class SessionStorage {
  /// The stored value, or null when there is none.
  Future<String?> read();

  /// Replaces the stored value.
  Future<void> write(String value);

  /// Removes the stored value.
  Future<void> delete();
}

/// Keeps the session until the process ends.
final class MemorySessionStorage implements SessionStorage {
  String? _value;

  @override
  Future<String?> read() async => _value;

  @override
  Future<void> write(String value) async => _value = value;

  @override
  Future<void> delete() async => _value = null;
}
