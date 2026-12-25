import 'package:flutter/material.dart';

import 'package:lolisnatcher/gen/strings.g.dart';
import 'package:lolisnatcher/src/downloads/contracts.dart';
import 'package:lolisnatcher/src/widgets/drawers/downloads/dd_action_label.dart';
import 'package:lolisnatcher/src/widgets/drawers/downloads/dd_download_preview.dart';
import 'package:lolisnatcher/src/widgets/drawers/downloads/dd_presentation.dart';

class DDBatchTile extends StatelessWidget {
  const DDBatchTile({required this.batch, this.onTap, super.key});

  final Map<String, dynamic> batch;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final strings = context.loc.downloadQueue;
    final colors = theme.colorScheme;
    final details = onTap == null;
    final spec = DownloadBatchSpec.fromJson(downloadMap(batch['spec']));
    final query = spec.query?.trim() ?? '';
    final title = query.isNotEmpty
        ? query
        : spec.title.isNotEmpty
        ? spec.title
        : strings.downloads;
    final created = DateTime.fromMillisecondsSinceEpoch(batchCount(batch, 'created'));
    final local = MaterialLocalizations.of(context);
    final subtitle = [
      if (query.isNotEmpty && spec.title.isNotEmpty) spec.title,
      local.formatCompactDate(created),
      TimeOfDay.fromDateTime(created).format(context),
    ].join(' · ');
    final pending = batchPending(batch);
    final paused = batchPaused(batch);
    final attention = batchAttention(batch);
    final finding = batchFinding(batch);
    final total = batchCount(batch, 'total');
    final selected = batchCount(batch, 'selectedCount');
    final done = batchCount(batch, 'saved') + batchCount(batch, 'skipped') + batchCount(batch, 'cancelled');
    final cancelled = batch['state'] == 'cancelled' || total > 0 && batchCount(batch, 'cancelled') == total;
    final color = attention
        ? colors.error
        : paused || cancelled
        ? colors.onSurfaceVariant
        : colors.primary;
    final icon = attention
        ? Icons.error_outline
        : pending
        ? Icons.downloading_outlined
        : paused
        ? Icons.pause_rounded
        : cancelled
        ? Icons.block
        : Icons.done_rounded;
    final outcomes = [
      ('saved', strings.completed, Icons.check_circle_outline),
      ('skipped', strings.skipped, Icons.file_download_done),
      ('cancelled', strings.cancelled, Icons.block),
      ('paused', strings.paused, Icons.pause_circle_outline),
      ('failed', strings.needsAction, Icons.error_outline),
    ].where((entry) => batchCount(batch, entry.$1) > 0);
    final status = [
      batchStateText(batch),
      if (finding)
        strings.foundCount(count: selected, total: spec.requestedCount)
      else if ((pending || paused) && total > 0)
        strings.doneCount(count: done, total: total),
    ].join(' · ');

    final firstPayload = batch['firstPayload'];
    Widget header(Widget leading, Widget? tags) => Row(
      children: [
        leading,
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                maxLines: details ? null : 1,
                overflow: details ? null : TextOverflow.ellipsis,
                style: theme.textTheme.titleMedium,
              ),
              Text(
                subtitle,
                maxLines: details ? null : 2,
                overflow: details ? null : TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant),
              ),
              if (tags != null) Padding(padding: const EdgeInsets.only(top: 4), child: tags),
            ],
          ),
        ),
        if (!details) const Icon(Icons.chevron_right),
      ],
    );

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
      child: Material(
        color: colors.onSurface.withValues(alpha: .045),
        borderRadius: BorderRadius.circular(20),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (firstPayload != null)
                  DDDownloadPreview(
                    transfer: PreparedTransfer.fromJson(downloadMap(firstPayload)),
                    size: const Size(56, 64),
                    maxTagLines: !details && total == 1 && batch['discoveryDone'] == 1 ? 2 : 0,
                    builder: header,
                  )
                else
                  header(
                    CircleAvatar(
                      radius: 21,
                      backgroundColor: color.withValues(alpha: .11),
                      foregroundColor: color,
                      child: Icon(icon),
                    ),
                    null,
                  ),
                if (pending || outcomes.isEmpty || batch['discoveryDone'] == 0) ...[
                  const SizedBox(height: 12),
                  Text(status, style: theme.textTheme.labelLarge),
                  if (pending) ...[
                    const SizedBox(height: 8),
                    LinearProgressIndicator(
                      value: finding || total == 0 ? null : done / total,
                      borderRadius: BorderRadius.circular(8),
                    ),
                  ],
                ],
                if (outcomes.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 16,
                    runSpacing: 6,
                    children: [
                      for (final entry in outcomes)
                        DDStatusCount(
                          icon: entry.$3,
                          label: entry.$2,
                          count: batchCount(batch, entry.$1),
                        ),
                    ],
                  ),
                ],
                if (details && batch['discoveryDone'] == 1 && !cancelled && selected < spec.requestedCount)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(strings.exhausted(count: selected)),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
