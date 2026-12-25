import 'package:flutter/material.dart';

import 'package:lolisnatcher/gen/strings.g.dart';
import 'package:lolisnatcher/src/downloads/contracts.dart';
import 'package:lolisnatcher/src/downloads/download_store.dart';
import 'package:lolisnatcher/src/utils/tools.dart';

String downloadStateText(DownloadState state) => switch (state) {
  .queued || .prepared => loc.downloadQueue.queued,
  .discovering => loc.downloadQueue.discovering,
  .transferring => loc.downloadQueue.transferring,
  .finalizing => loc.downloadQueue.finalizing,
  .completed => loc.downloadQueue.completed,
  .skipped => loc.downloadQueue.skipped,
  .paused => loc.downloadQueue.paused,
  .cancelled => loc.downloadQueue.cancelled,
  .failed => loc.downloadQueue.failed,
  .waitingNetwork => loc.downloadQueue.waitingNetwork,
  .waitingRate => loc.downloadQueue.waitingRate,
  .needsAction => loc.downloadQueue.needsAction,
};

String? executionStatusText(String status) => switch (status) {
  'scheduled' || 'waitingSystem' => loc.downloadQueue.waitingSystem,
  'starting' => loc.downloadQueue.starting,
  'waitingNetwork' => loc.downloadQueue.waitingNetwork,
  'resumeRequired' => loc.downloadQueue.resumeRequired,
  'executionError' => loc.downloadQueue.executionError,
  'storage' => loc.downloadQueue.storage,
  _ => null,
};

String downloadErrorText(String? error) => switch (error) {
  'http401' || 'http403' || 'authentication' => loc.downloadQueue.authentication,
  'photosPermission' => loc.downloadQueue.photosPermission,
  'photosAmbiguous' => loc.downloadQueue.photosAmbiguous,
  'storage' => loc.downloadQueue.storage,
  'network' => loc.downloadQueue.network,
  'foregroundOnly' => loc.downloadQueue.foregroundOnly,
  'paginationStalled' => loc.downloadQueue.paginationStalled,
  'localNetworkPermission' => loc.downloadQueue.localNetworkPermission,
  'publicationAmbiguous' => loc.downloadQueue.publicationAmbiguous,
  'sourceRestricted' => loc.downloadQueue.sourceRestricted,
  'configurationChanged' => loc.downloadQueue.configurationChanged,
  'sourceMissing' || 'sourceAmbiguous' => loc.downloadQueue.sourceMissing,
  'proxyConfiguration' => loc.downloadQueue.proxyError,
  'invalidSize' || 'checksum' || 'invalidContent' || 'incompleteFile' => loc.downloadQueue.invalidContent,
  'http429' || 'http503' => loc.downloadQueue.siteCooldown,
  'timeout' => loc.downloadQueue.timeout,
  _ => loc.downloadQueue.unknownError,
};

bool downloadIsMoving(DownloadTask item) =>
    item.state == .transferring ||
    item.state == .prepared &&
        item.received > 0 &&
        item.error == null &&
        item.nextEligible <= DateTime.now().millisecondsSinceEpoch;

String itemStateText(DownloadTask item) {
  if (item.state == .prepared || item.state == .queued) {
    if (item.error == 'network') return loc.downloadQueue.waitingNetwork;
    if (item.nextEligible > DateTime.now().millisecondsSinceEpoch) return loc.downloadQueue.retrying;
    if (item.stage == 'publishing') return loc.downloadQueue.finalizing;
    if (downloadIsMoving(item)) return loc.downloadQueue.transferring;
  }
  return downloadStateText(item.state);
}

String downloadBytes(int value) => Tools.formatBytes(value, 1, withTrailingZeroes: false).replaceFirst(' ', '\u00a0');
String downloadItemTitle(DownloadTask item) {
  final transfer = item.transfer;
  final postId = transfer.item['serverId']?.toString();
  return postId?.isNotEmpty == true ? '${transfer.sourceName} · #$postId' : transfer.filename;
}

String downloadDuration(int seconds) => seconds < 60
    ? '$seconds${loc.secondsShort}'
    : seconds < 3600
    ? '${seconds ~/ 60}${loc.minutesShort} ${seconds % 60}${loc.secondsShort}'
    : '${seconds ~/ 3600}${loc.hoursShort} ${(seconds % 3600) ~/ 60}${loc.minutesShort}';

String downloadProgressText(DownloadTask item) {
  final size = item.total > 0 ? item.total : item.transfer.expectedSize ?? 0;
  if (item.state == .completed || item.state == .skipped) return size > 0 ? downloadBytes(size) : '';
  if (size > 0 && item.received > 0) {
    return '${downloadBytes(item.received)} / ${downloadBytes(size)} · ${(item.received * 100 / size).clamp(0, 100).round()}%';
  }
  return item.received > 0
      ? downloadBytes(item.received)
      : size > 0
      ? downloadBytes(size)
      : '';
}

typedef DownloadAction = ({String command, String label, IconData icon});

DownloadAction? downloadRemedy(DownloadTask item) {
  if (item.state != .needsAction) return null;
  final strings = loc.downloadQueue;
  return switch (item.error) {
    'storage' => (command: 'storage', label: strings.storageAccess, icon: Icons.folder_open_outlined),
    'photosAmbiguous' => (command: 'photos', label: strings.photosRetry, icon: Icons.photo_library_outlined),
    'photosPermission' ||
    'localNetworkPermission' => (command: 'system', label: strings.systemSettings, icon: Icons.settings_outlined),
    'authentication' ||
    'http401' ||
    'http403' ||
    'sourceMissing' ||
    'sourceAmbiguous' ||
    'configurationChanged' ||
    'proxyConfiguration' => (command: 'source', label: strings.sourceSettings, icon: Icons.settings_outlined),
    _ => null,
  };
}

DownloadAction? downloadPrimaryAction(DownloadTask item) {
  if (downloadRemedy(item) != null) {
    return (command: 'details', label: loc.downloadQueue.fixIssue, icon: Icons.build_circle_outlined);
  }
  if (item.state == .failed || item.state == .needsAction) {
    return (command: 'retry', label: loc.downloadQueue.retryItem, icon: Icons.refresh);
  }
  if (item.state == .paused) {
    return (command: 'resume', label: loc.downloadQueue.resume, icon: Icons.play_arrow_rounded);
  }
  if (!item.state.terminal && item.state != .finalizing && item.stage != 'publishing') {
    return (command: 'pause', label: loc.downloadQueue.pause, icon: Icons.pause_rounded);
  }
  return null;
}

IconData downloadStateIcon(DownloadTask item) => switch (item.state) {
  .completed => Icons.check_circle_outline,
  .skipped => Icons.file_download_done,
  .cancelled => Icons.block,
  .failed || .needsAction => Icons.error_outline,
  .paused => Icons.pause_circle_outline,
  .finalizing => Icons.save_outlined,
  .waitingNetwork || .waitingRate => Icons.schedule,
  _ => Icons.downloading_outlined,
};

int batchCount(Map<String, dynamic> batch, String key) => (batch[key] as num?)?.toInt() ?? 0;
int attentionCount(Map<String, dynamic> summary) =>
    batchCount(summary, 'failed') + batchCount(summary, 'needsAction') + batchCount(summary, 'discoveryAttention');

bool executionBlocked(String status) => const ['resumeRequired', 'executionError', 'storage'].contains(status);

/// Use the same current batches as the progress notification. The top-level
/// completed and skipped totals include the entire download history.
double? queueProgress(Map<String, dynamic> summary) {
  final progress = downloadMap(summary['notificationProgress']);
  final total = batchCount(progress, 'total');
  if (total == 0 || batchCount(summary, 'discovery') > 0) return null;
  final bytes = batchCount(progress, 'bytesTotal');
  if (total == 1) return bytes == 0 ? null : (batchCount(progress, 'received') / bytes).clamp(0, 1);
  return (batchCount(progress, 'done') / total).clamp(0, 1);
}

String filterLabel(DownloadFilter? filter) => switch (filter) {
  null || DownloadFilter.queue || DownloadFilter.history => loc.downloadQueue.allItems,
  DownloadFilter.active => loc.downloadQueue.activeItems,
  DownloadFilter.paused => loc.downloadQueue.paused,
  DownloadFilter.attention => loc.downloadQueue.needsAction,
  DownloadFilter.saved => loc.downloadQueue.completed,
  DownloadFilter.skipped => loc.downloadQueue.skipped,
  DownloadFilter.cancelled => loc.downloadQueue.cancelled,
};

bool batchPaused(Map<String, dynamic> batch) =>
    batchCount(batch, 'paused') > 0 ||
    batch['discoveryDone'] == 0 && (batch['state'] == 'paused' || batch['discoveryState'] == 'paused');
bool batchFinding(Map<String, dynamic> batch) =>
    batch['discoveryDone'] == 0 && batch['state'] == 'active' && batch['discoveryState'] == 'active';
bool batchPending(Map<String, dynamic> batch) =>
    batchFinding(batch) || batchCount(batch, 'running') + batchCount(batch, 'waiting') > 0;
bool batchAttention(Map<String, dynamic> batch) =>
    batchCount(batch, 'failed') > 0 ||
    batch['discoveryDone'] == 0 && batch['discoveryState'] == 'needsAction' && batch['state'] == 'active';
bool batchUnfinished(Map<String, dynamic> batch) => batchPending(batch) || batchAttention(batch) || batchPaused(batch);

String batchStateText(Map<String, dynamic> batch) {
  if (batchCount(batch, 'transferring') > 0) return loc.downloadQueue.transferring;
  if (batchCount(batch, 'running') > 0) return loc.downloadQueue.finalizing;
  if (batch['state'] == 'cancelled') return loc.downloadQueue.cancelled;
  if (batchFinding(batch) && batchCount(batch, 'nextEligible') > DateTime.now().millisecondsSinceEpoch) {
    return batch['error'] == 'network' ? loc.downloadQueue.waitingNetwork : loc.downloadQueue.retrying;
  }
  if (batchFinding(batch)) return loc.downloadQueue.discovering;
  if (batchCount(batch, 'waitingNetwork') > 0) return loc.downloadQueue.waitingNetwork;
  if (batchCount(batch, 'waitingRate') > 0) return loc.downloadQueue.waitingRate;
  if (batchCount(batch, 'waiting') > 0) return loc.downloadQueue.queued;
  if (batchPaused(batch)) return loc.downloadQueue.paused;
  if (batchAttention(batch)) return loc.downloadQueue.needsAction;
  if (batchCount(batch, 'total') > 0 && batchCount(batch, 'cancelled') == batchCount(batch, 'total')) {
    return loc.downloadQueue.cancelled;
  }
  return loc.downloadQueue.finished;
}
