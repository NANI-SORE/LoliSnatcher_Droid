import 'package:flutter/material.dart';

import 'package:get/get.dart';

import 'package:lolisnatcher/gen/strings.g.dart';
import 'package:lolisnatcher/src/downloads/contracts.dart';
import 'package:lolisnatcher/src/downloads/download_store.dart';
import 'package:lolisnatcher/src/pages/downloads_page.dart';
import 'package:lolisnatcher/src/widgets/drawers/downloads/dd_controller.dart';
import 'package:lolisnatcher/src/widgets/drawers/downloads/dd_download_details.dart';
import 'package:lolisnatcher/src/widgets/drawers/downloads/dd_download_preview.dart';
import 'package:lolisnatcher/src/widgets/drawers/downloads/dd_empty_state.dart';
import 'package:lolisnatcher/src/widgets/drawers/downloads/dd_presentation.dart';
import 'package:lolisnatcher/src/widgets/drawers/downloads/dd_queue_controls.dart';
import 'package:lolisnatcher/src/widgets/drawers/downloads/dd_retryable_item.dart';
import 'package:lolisnatcher/src/widgets/drawers/downloads/dd_share_item.dart';

/// The drawer only consumes the bounded foreground snapshot. Batch and file
/// history are queried on demand by the downloads page.
class DDContent extends StatelessWidget {
  const DDContent({required this.controller, super.key});

  final DownloadsDrawerController controller;

  @override
  Widget build(BuildContext context) => Obx(() {
    final handler = controller.snatchHandler;
    final summary = handler.summary;
    final share = handler.currentShare.value;
    final index = handler.shareProgress.value;
    final retries = [...handler.failedItems, ...handler.cancelledItems];
    final paused = batchCount(summary, 'paused');
    final needsHelp = attentionCount(summary);
    final active = handler.active.value;
    final hasPaused = paused + batchCount(summary, 'discoveryPaused') > 0;
    final idle = !active && !hasPaused && needsHelp == 0 && share == null && retries.isEmpty;

    void open(DownloadFilter filter) => DownloadsPage.open(context, filter: filter);

    return CustomScrollView(
      slivers: [
        SliverList.list(
          children: [
            if (active)
              _CurrentDownloads(
                summary: summary,
                status: handler.status.value,
                onItem: (item) async {
                  final viewBatch = await DDDownloadDetails.show(context, item, showBatch: true);
                  if (viewBatch == true && context.mounted) {
                    await DownloadsPage.open(context, batchId: item.transfer.batchId);
                  }
                },
              )
            else
              const DDExecutionStatus(),
            if (needsHelp > 0)
              ListTile(
                leading: Icon(Icons.error_outline, color: Theme.of(context).colorScheme.error),
                title: Text('${context.loc.downloadQueue.needsAction} ($needsHelp)'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => open(.attention),
              ),
            if (hasPaused)
              ListTile(
                leading: const Icon(Icons.pause_circle_outline_rounded),
                title: Text('${context.loc.downloadQueue.paused} (${paused + batchCount(summary, 'discoveryPaused')})'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => open(.paused),
              ),
            if (share != null && index < share.booruItems.length)
              DDShareItem(
                item: share.booruItems[index],
                handler: controller.getHandler(share.booru),
                index: 0,
                isFirst: true,
                shareProgress: index,
                totalItems: share.booruItems.length,
              ),
            if (retries.isNotEmpty)
              ExpansionTile(
                leading: const Icon(Icons.share_outlined),
                title: Text(context.loc.downloadQueue.shareIssues),
                children: [
                  for (final record in retries)
                    DDRetryableItem(
                      record: record,
                      type: handler.failedItems.contains(record)
                          ? RetryableItemType.failed
                          : RetryableItemType.cancelled,
                      handler: controller.getHandler(record.booru),
                      onRetry: (_) => handler.onRetryShare(record),
                      onSkip: () => handler.onRemoveRetryItem(record),
                    ),
                ],
              ),
          ],
        ),
        if (idle && handler.status.value != 'storage')
          SliverFillRemaining(
            hasScrollBody: false,
            child: summary.isEmpty
                ? const Center(child: CircularProgressIndicator())
                : DDEmptyState(
                    message: context.loc.downloadQueue.emptyQueue,
                    hint: context.loc.downloadQueue.emptyHint,
                  ),
          ),
      ],
    );
  });
}

class _CurrentDownloads extends StatelessWidget {
  const _CurrentDownloads({required this.summary, required this.status, required this.onItem});

  final Map<String, dynamic> summary;
  final String status;
  final ValueChanged<DownloadTask> onItem;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final strings = context.loc.downloadQueue;
    final progress = downloadMap(summary['notificationProgress']);
    final tasks = summary['previewTasks'] as List<DownloadTask>? ?? const [];
    final finding = batchCount(summary, 'discovery') > 0;
    final total = batchCount(progress, 'total');
    final state =
        executionStatusText(status) ??
        switch (summary) {
          _ when finding => strings.discovering,
          _ when tasks.any(downloadIsMoving) => strings.transferring,
          _ when tasks.any((task) => task.state == .finalizing) => strings.finalizing,
          {'waitingNetwork': > 0} => strings.waitingNetwork,
          {'waitingRate': > 0} => strings.waitingRate,
          _ => strings.queued,
        };
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
      child: Material(
        color: theme.colorScheme.primary.withValues(alpha: .08),
        borderRadius: BorderRadius.circular(20),
        clipBehavior: Clip.antiAlias,
        child: Column(
          children: [
            InkWell(
              onTap: () => DownloadsPage.open(context, filter: .active),
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(state, style: theme.textTheme.titleMedium),
                    if (status == 'resumeRequired') Text(strings.systemStopped),
                    if (status == 'executionError') Text(downloadErrorText(summary['runtimeError'] as String?)),
                    if (finding || total > 1 || tasks.isEmpty && total > 0)
                      Text(
                        finding
                            ? strings.foundCount(
                                count: batchCount(summary, 'discoverySelected'),
                                total: batchCount(summary, 'discoveryRequested'),
                              )
                            : strings.batchProgress(count: batchCount(progress, 'done'), total: total),
                        style: theme.textTheme.bodyMedium,
                      ),
                    const SizedBox(height: 12),
                    LinearProgressIndicator(value: queueProgress(summary), borderRadius: BorderRadius.circular(8)),
                  ],
                ),
              ),
            ),
            for (final item in tasks)
              DDDownloadPreview(
                key: ValueKey(item.id),
                transfer: item.transfer,
                size: const Size.square(48),
                maxTagLines: 1,
                builder: (thumbnail, tags) => ListTile(
                  contentPadding: const EdgeInsetsDirectional.only(start: 12, end: 8),
                  horizontalTitleGap: 10,
                  leading: thumbnail,
                  title: Text(downloadItemTitle(item), maxLines: 1, overflow: TextOverflow.ellipsis),
                  subtitle: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(downloadIsMoving(item) ? downloadProgressText(item) : itemStateText(item)),
                      ?tags,
                    ],
                  ),
                  trailing: const Icon(Icons.chevron_right, size: 20),
                  onTap: () => onItem(item),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
