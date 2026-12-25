import 'package:flutter/material.dart';

import 'package:get/get.dart';

import 'package:lolisnatcher/gen/strings.g.dart';
import 'package:lolisnatcher/src/handlers/snatch_handler.dart';
import 'package:lolisnatcher/src/widgets/drawers/downloads/dd_action_label.dart';
import 'package:lolisnatcher/src/widgets/drawers/downloads/dd_presentation.dart';

class DDQueueControls extends StatefulWidget {
  const DDQueueControls({this.batch, this.compact = false, this.iconOnly = false, this.history = false, super.key});

  final Map<String, dynamic>? batch;
  final bool compact;
  final bool iconOnly;
  final bool history;

  @override
  State<DDQueueControls> createState() => _DDQueueControlsState();
}

class _DDQueueControlsState extends State<DDQueueControls> {
  final handler = SnatchHandler.instance;
  bool _busy = false;

  Future<void> _command(String command, String label) async {
    if (_busy) return;
    final id = widget.batch?['id'] as String?;
    setState(() => _busy = true);
    try {
      if (command == 'cancel' || command == 'clear') {
        final strings = context.loc.downloadQueue;
        final hint = command == 'cancel'
            ? (id == null ? strings.cancelAllHint : strings.cancelHint)
            : (id == null ? strings.clearHint : strings.clearBatchHint);
        final confirmed = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: Text(label),
            content: Text(hint),
            actions: [
              TextButton(onPressed: () => Navigator.pop(context, false), child: Text(strings.close)),
              FilledButton(onPressed: () => Navigator.pop(context, true), child: Text(label)),
            ],
          ),
        );
        if (!mounted || confirmed != true) return;
      }
      await handler.command(command, batchId: id);
      if (mounted && id != null && command == 'clear' && ModalRoute.isCurrentOf(context) == true) {
        Navigator.of(context).pop();
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(context.loc.downloadQueue.actionError)));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final batch = widget.batch;
    if (batch != null) {
      return Obx(() {
        final blocked = executionBlocked(handler.status.value);
        final pending = batchFinding(batch) || batchCount(batch, 'waiting') + batchCount(batch, 'transferring') > 0;
        return _buttons(
          canPause: pending,
          canResume: batchPaused(batch) || blocked && pending,
          resumeFirst: blocked,
          canRetry: batchAttention(batch) && batch['state'] != 'paused',
          canCancel: batchUnfinished(batch),
          canClear: !batchUnfinished(batch),
          canRedownload: !batchUnfinished(batch) && batchCount(batch, 'total') > 0,
        );
      });
    }
    if (widget.history) return _buttons(canClear: true);
    return Obx(() {
      final summary = handler.summary;
      final status = handler.status.value;
      final resume = executionBlocked(status) || status == 'waitingSystem' || status == 'scheduled';
      return _buttons(
        canPause: batchCount(summary, 'pending') > batchCount(summary, 'finalizing'),
        canResume: resume || batchCount(summary, 'paused') + batchCount(summary, 'discoveryPaused') > 0,
        canRetry: attentionCount(summary) > 0,
        canCancel: batchCount(summary, 'unfinishedBatches') > 0,
        resumeFirst: resume,
      );
    });
  }

  Widget _buttons({
    bool canPause = false,
    bool canResume = false,
    bool canRetry = false,
    bool canCancel = false,
    bool canClear = false,
    bool canRedownload = false,
    bool resumeFirst = false,
  }) {
    final all = widget.batch == null;
    final strings = context.loc.downloadQueue;
    final resume = all ? strings.resumeAll : strings.resume;
    final actions = <String, (String, IconData)>{
      if (resumeFirst && canResume) 'resume': (resume, Icons.play_arrow_rounded),
      if (canPause) 'pause': (all ? strings.pauseAll : strings.pause, Icons.pause_rounded),
      if (canResume && !resumeFirst) 'resume': (resume, Icons.play_arrow_rounded),
      if (!widget.compact) ...{
        if (canRetry) 'retry': (strings.retry, Icons.refresh),
        if (canCancel) 'cancel': (all ? strings.cancelAll : strings.cancelBatch, Icons.close),
        if (canRedownload) 'redownload': (strings.redownload, Icons.download_outlined),
        if (canClear) 'clear': (all ? strings.clearHistory : strings.clearBatch, Icons.playlist_remove_rounded),
      },
    };
    if (actions.isEmpty) return const SizedBox.shrink();
    final first = actions.entries.first;
    if (widget.compact) {
      if (widget.iconOnly) {
        return IconButton(
          onPressed: _busy ? null : () => _command(first.key, first.value.$1),
          tooltip: first.value.$1,
          icon: Icon(first.value.$2),
        );
      }
      return TextButton.icon(
        style: TextButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 8)),
        onPressed: _busy ? null : () => _command(first.key, first.value.$1),
        icon: Icon(first.value.$2),
        label: Text(first.value.$1, maxLines: 2, overflow: TextOverflow.ellipsis),
      );
    }
    // On a filtered list global actions must retain their explicit "all" labels.
    final primary = !all && (first.key == 'pause' || first.key == 'resume' || first.key == 'retry');
    if (primary) actions.remove(first.key);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (primary)
          IconButton(
            tooltip: first.value.$1,
            onPressed: _busy ? null : () => _command(first.key, first.value.$1),
            icon: Icon(first.value.$2),
          ),
        if (actions.isNotEmpty)
          PopupMenuButton<String>(
            enabled: !_busy,
            tooltip: strings.actions,
            onSelected: (command) => _command(command, actions[command]!.$1),
            itemBuilder: (_) => [
              for (final entry in actions.entries)
                PopupMenuItem(
                  value: entry.key,
                  child: DDActionLabel(icon: entry.value.$2, label: entry.value.$1),
                ),
            ],
          ),
      ],
    );
  }
}

class DDExecutionStatus extends StatelessWidget {
  const DDExecutionStatus({super.key});

  @override
  Widget build(BuildContext context) => Obx(() {
    final handler = SnatchHandler.instance;
    final status = handler.status.value;
    final blocked = executionBlocked(status);
    final label = executionStatusText(status);
    if (label == null || !blocked && !handler.active.value) return const SizedBox.shrink();
    return ListTile(
      leading: Icon(blocked ? Icons.error_outline : Icons.schedule),
      title: Text(label),
      subtitle: status == 'executionError'
          ? Text(downloadErrorText(handler.summary['runtimeError'] as String?))
          : status == 'resumeRequired'
          ? Text(context.loc.downloadQueue.systemStopped)
          : null,
    );
  });
}
