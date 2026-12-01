import 'package:flutter/material.dart';

import '../../core/received_records.dart';
import '../received_records_controller.dart';

class ReceivedRecordsPage extends StatefulWidget {
  const ReceivedRecordsPage({
    super.key,
    required this.data,
    required this.isCurrent,
    required this.prepareForget,
    required this.confirmForget,
    required this.read,
  });
  final ReceivedRecords data;
  final bool Function() isCurrent;
  final ForgetReceipt Function(ReceivedRecord) prepareForget;
  final Future<bool> Function(ReceivedRecord) confirmForget;
  final ReadReceipts read;

  @override
  State<ReceivedRecordsPage> createState() => _ReceivedRecordsPageState();
}

class _ReceivedRecordsPageState extends State<ReceivedRecordsPage> {
  late final controller = ReceivedRecordsController(
    data: widget.data,
    isCurrent: widget.isCurrent,
    prepareForget: widget.prepareForget,
    confirmForget: widget.confirmForget,
    read: widget.read,
  );
  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) => Scaffold(
      appBar: AppBar(title: const Text('共享接收记录')),
      body: ListView(
        padding: const EdgeInsets.all(24),
        children: [
          const Text('来源和已读版本保存在当前空间的加密区域。整库及这份接收记录一起回滚时仍无法检测。'),
          if (controller.busy) const LinearProgressIndicator(),
          if (controller.message != null)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 16),
              child: Text(
                controller.message!,
                key: const ValueKey('receipt-report'),
              ),
            ),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: controller.busy ? null : controller.refresh,
              icon: const Icon(Icons.refresh),
              label: const Text('重新读取'),
            ),
          ),
          if (!controller.readFailed) ...[
            for (final warning in controller.data.warnings)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.warning_amber_outlined),
                title: Text(warning),
              ),
            const Divider(),
            if (controller.data.records.isEmpty) const Text('尚未核对共享记录'),
            for (final record in controller.data.records)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      record.title,
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    const Text('忘记后，再次读取需要重新核对来源和建立版本基线'),
                    TextButton(
                      onPressed: controller.busy
                          ? null
                          : () => controller.forget(record),
                      child: const Text('忘记'),
                    ),
                  ],
                ),
              ),
          ],
        ],
      ),
    ),
  );
}
