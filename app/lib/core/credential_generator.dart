import 'dart:math';

class CredentialGenerator {
  static const _alphabet =
      'ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789';

  /// 32 independent symbols, roughly 187 bits before any user modification.
  static String strongPassword() {
    final random = Random.secure();
    return List.generate(
      32,
      (_) => _alphabet[random.nextInt(_alphabet.length)],
    ).join();
  }
}
