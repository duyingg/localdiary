part of '../home_page.dart';

extension _ReceivedRecordsActions on _HomePageState {
  Future<void> _showReceivedRecords(HomeSessionToken origin) async {
    if (!mounted || !origin.isCurrent || _receiptsOpen) return;
    _receiptsOpen = true;
    try {
      final displayed = vault.receivedRecords;
      late final MaterialPageRoute<void> route;
      route = MaterialPageRoute(
        builder: (_) => ReceivedRecordsPage(
          data: displayed,
          isCurrent: () => mounted && origin.isCurrent && route.isActive,
          prepareForget: (record) {
            origin.ensureCurrent();
            return vault.forgetReceiptFor(record).forget;
          },
          confirmForget: (record) => _prompts.confirm(
            '忘记这篇记录的校验历史？',
            '“${record.title}”\n仅在确认原空间已撤销共享、删除记录或你决定重新核对时继续。忘记后无法依据旧接收记录识别版本倒退；不会删除原空间的记录。',
            '忘记校验历史',
          ),
          read: ({required afterCommit}) async {
            origin.ensureCurrent();
            final loaded = await controller.refresh(afterCommit: afterCommit);
            origin.ensureCurrent();
            if (!loaded) {
              throw VaultException(controller.view.error ?? '读取校验历史失败');
            }
            return vault.receivedRecords;
          },
        ),
      );
      await Navigator.push(context, route);
    } finally {
      _receiptsOpen = false;
    }
  }
}
