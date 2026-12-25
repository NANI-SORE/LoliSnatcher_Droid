import 'dart:async';

import 'package:flutter/material.dart';

import 'package:path/path.dart' as p;

import 'package:lolisnatcher/gen/strings.g.dart';
import 'package:lolisnatcher/src/downloads/contracts.dart';
import 'package:lolisnatcher/src/widgets/drawers/downloads/dd_action_label.dart';
import 'package:lolisnatcher/src/widgets/drawers/downloads/dd_download_preview.dart';
import 'package:lolisnatcher/src/widgets/drawers/downloads/dd_presentation.dart';

typedef DownloadItemAction = Future<void> Function(String command, DownloadTask item);

class DDDownloadTile extends StatefulWidget {
  const DDDownloadTile({
    required this.item,
    required this.onAction,
    required this.onTap,
    this.busy = false,
    super.key,
  });
  final DownloadTask item;
  final DownloadItemAction onAction;
  final VoidCallback onTap;
  final bool busy;
  @override
  State<DDDownloadTile> createState() => _DDDownloadTileState();
}

class _DDDownloadTileState extends State<DDDownloadTile> {
  List<DownloadAction> get _actions {
    final item = widget.item;
    final primary = downloadPrimaryAction(item);
    return [
      if (primary != null && primary.command != 'details') primary,
      (command: 'details', label: context.loc.downloadQueue.details, icon: Icons.info_outline),
      if (item.state.terminal)
        (command: 'redownload', label: context.loc.downloadQueue.redownload, icon: Icons.download_outlined)
      else if (item.state != .finalizing && item.stage != 'publishing')
        (command: 'cancel', label: context.loc.downloadQueue.cancel, icon: Icons.close),
    ];
  }

  Future<void> _showActions() async {
    final actions = _actions;
    if (widget.busy || actions.isEmpty) return;
    final command = await showModalBottomSheet<String>(
      context: context,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final action in actions)
              ListTile(
                leading: Icon(action.icon),
                title: Text(action.label),
                onTap: () => Navigator.pop(context, action.command),
              ),
          ],
        ),
      ),
    );
    if (mounted && command != null) _act(command);
  }

  void _act(String command) {
    if (command == 'details') {
      widget.onTap();
    } else {
      unawaited(widget.onAction(command, widget.item));
    }
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final action = downloadPrimaryAction(item);
    final overflow = _actions.where((entry) => entry.command != action?.command).toList();
    return InkWell(
      onTap: widget.onTap,
      onLongPress: widget.busy ? null : _showActions,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        child: DDDownloadPreview(
          transfer: item.transfer,
          builder: (thumbnail, tags) => Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              thumbnail,
              const SizedBox(width: 12),
              Expanded(
                child: DDDownloadInfo(item: item, tags: tags),
              ),
              SizedBox(
                width: 48,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (action == null)
                      Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Icon(
                          downloadStateIcon(item),
                          size: 20,
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                      )
                    else
                      IconButton(
                        tooltip: action.label,
                        onPressed: widget.busy
                            ? null
                            : action.command == 'details'
                            ? widget.onTap
                            : () => widget.onAction(action.command, item),
                        icon: Icon(action.icon),
                      ),
                    if (overflow.isNotEmpty)
                      PopupMenuButton<String>(
                        tooltip: context.loc.downloadQueue.actions,
                        enabled: !widget.busy,
                        padding: EdgeInsets.zero,
                        onSelected: _act,
                        itemBuilder: (_) => [
                          for (final entry in overflow)
                            PopupMenuItem(
                              value: entry.command,
                              child: DDActionLabel(icon: entry.icon, label: entry.label),
                            ),
                        ],
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class DDDownloadInfo extends StatefulWidget {
  const DDDownloadInfo({required this.item, this.details = false, this.tags, super.key});
  final DownloadTask item;
  final bool details;
  final Widget? tags;

  @override
  State<DDDownloadInfo> createState() => _DDDownloadInfoState();
}

class _DDDownloadInfoState extends State<DDDownloadInfo> {
  DateTime _sampledAt = DateTime.now(), _lastMovement = DateTime.now();
  double _speed = 0;

  @override
  void didUpdateWidget(DDDownloadInfo oldWidget) {
    super.didUpdateWidget(oldWidget);
    final now = DateTime.now();
    final elapsed = now.difference(_sampledAt).inMilliseconds;
    final delta = widget.item.received - oldWidget.item.received;
    if (oldWidget.item.attemptId != widget.item.attemptId || !downloadIsMoving(widget.item)) {
      _speed = 0;
    } else if (elapsed > 0 && delta > 0) {
      final speed = delta * 1000 / elapsed;
      _speed = _speed == 0 ? speed : _speed * .65 + speed * .35;
      _lastMovement = now;
    }
    _sampledAt = now;
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final transfer = item.transfer;
    final scheme = Theme.of(context).colorScheme;
    final size = item.total > 0 ? item.total : transfer.expectedSize ?? 0;
    final moving = downloadIsMoving(item);
    final saving = item.state == .finalizing || item.stage == 'publishing' && moving;
    final speed = moving && DateTime.now().difference(_lastMovement).inSeconds < 3 ? _speed : 0.0;
    final remaining = size > item.received && speed > 0 ? ((size - item.received) / speed).ceil() : 0;
    final progress = downloadProgressText(item);
    final needsHelp = item.state == .failed || item.state == .needsAction;
    final countdown = ((item.nextEligible - DateTime.now().millisecondsSinceEpoch) / 1000).ceil();
    final status = itemStateText(item);
    final label = countdown > 0 && !item.state.terminal && item.state != .paused && !needsHelp
        ? '$status · ${downloadDuration(countdown)}'
        : status;
    final theme = Theme.of(context).textTheme;
    final details = widget.details;
    final color = needsHelp
        ? scheme.error
        : item.state == .cancelled || item.state == .paused
        ? scheme.onSurfaceVariant
        : scheme.primary;
    final postId = transfer.item['serverId']?.toString();
    final sample = transfer.quality.toLowerCase() == 'sample';
    final metadata = [
      if (!details && postId?.isNotEmpty != true) transfer.sourceName,
      p.extension(transfer.filename).replaceFirst('.', '').toUpperCase(),
      if (sample) context.loc.downloadQueue.sample else context.loc.downloadQueue.original,
      if (details && item.state.terminal) progress,
    ].where((s) => s.isNotEmpty).join(' · ');

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          details && transfer.sourceName.isNotEmpty
              ? [transfer.sourceName, if (postId?.isNotEmpty == true) '#$postId'].join(' ')
              : downloadItemTitle(item),
          maxLines: details ? null : 1,
          overflow: details ? null : TextOverflow.ellipsis,
          style: details ? theme.titleMedium : theme.titleSmall,
        ),
        Text(
          metadata,
          maxLines: details ? null : 1,
          overflow: details ? null : TextOverflow.ellipsis,
          style: (details ? theme.bodyMedium : theme.bodySmall)?.copyWith(color: scheme.onSurfaceVariant),
        ),
        SizedBox(height: details ? 8 : 5),
        if (details)
          DecoratedBox(
            decoration: BoxDecoration(color: color.withValues(alpha: .1), borderRadius: BorderRadius.circular(14)),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(downloadStateIcon(item), size: 16, color: color),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(label, style: theme.labelLarge?.copyWith(color: color)),
                  ),
                ],
              ),
            ),
          )
        else ...[
          Text(label, maxLines: 2, overflow: TextOverflow.ellipsis, style: theme.bodySmall),
          if (item.error != null && !item.state.terminal && downloadErrorText(item.error) != status)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(downloadErrorText(item.error), style: theme.bodySmall?.copyWith(color: scheme.error)),
            ),
        ],
        if (moving || saving) ...[
          const SizedBox(height: 6),
          LinearProgressIndicator(
            value: saving || size <= 0 ? null : (item.received / size).clamp(0, 1),
            minHeight: 3,
            borderRadius: BorderRadius.circular(4),
          ),
        ],
        if (progress.isNotEmpty && !(details && item.state.terminal))
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(progress, style: theme.bodySmall),
          ),
        if (speed > 0)
          Text(
            [
              '${downloadBytes(speed.round())}/${context.loc.secondsShort}',
              if (remaining > 0) context.loc.downloadQueue.timeLeft(time: downloadDuration(remaining)),
            ].join(' · '),
            style: theme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
          ),
        if (widget.tags case final tags?) Padding(padding: const EdgeInsets.only(top: 6), child: tags),
      ],
    );
  }
}
