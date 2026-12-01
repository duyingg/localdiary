class VaultException implements Exception {
  static const recoveryFailure = '无法完成找回，请核对凭据与找回设置';
  final String message;
  VaultException(this.message);
  @override
  String toString() => message;
}

class InteractionCancelled extends VaultException {
  InteractionCancelled([super.message = '操作已取消']);
}

class TransferCancelled extends InteractionCancelled {
  TransferCancelled() : super('传输已取消');
}
