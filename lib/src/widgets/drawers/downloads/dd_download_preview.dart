import 'package:flutter/material.dart';

import 'package:collection/collection.dart';

import 'package:lolisnatcher/src/data/booru_item.dart';
import 'package:lolisnatcher/src/data/tag.dart';
import 'package:lolisnatcher/src/downloads/contracts.dart';
import 'package:lolisnatcher/src/downloads/transfer_preparation.dart';
import 'package:lolisnatcher/src/handlers/settings_handler.dart';
import 'package:lolisnatcher/src/utils/content_policy.dart';
import 'package:lolisnatcher/src/widgets/drawers/downloads/dd_preview_tags.dart';
import 'package:lolisnatcher/src/widgets/thumbnail/thumbnail.dart';

/// The thumbnail and tag summary share the same source and content checks.
class DDDownloadPreview extends StatefulWidget {
  const DDDownloadPreview({
    required this.transfer,
    required this.builder,
    this.size = const Size(64, 80),
    this.maxTagLines = 3,
    super.key,
  });

  final PreparedTransfer transfer;
  final Widget Function(Widget thumbnail, Widget? tags) builder;
  final Size size;
  final int maxTagLines;

  @override
  State<DDDownloadPreview> createState() => _DDDownloadPreviewState();
}

class _DDDownloadPreviewState extends State<DDDownloadPreview> {
  late BooruItem _preview = BooruItem.fromMap(widget.transfer.item);
  List<Tag>? _tags;

  @override
  void didUpdateWidget(DDDownloadPreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    // A detail fetch can fill in missing tags while a transfer is running.
    final old = oldWidget.transfer;
    final transfer = widget.transfer;
    if (old.id != transfer.id || !const DeepCollectionEquality().equals(old.item, transfer.item)) {
      _preview = BooruItem.fromMap(transfer.item);
      _tags = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final transfer = widget.transfer;
    final source = SettingsHandler.instance.booruList.where((b) => b.name == transfer.sourceName).firstOrNull;
    final allowed =
        source != null && sourceIdentity(source) == transfer.sourceKey && ContentPolicy.isItemAllowed(source, _preview);
    final hasThumbnail = Uri.tryParse(_preview.thumbnailURL)?.hasAuthority == true;
    final thumbnail = ClipRRect(
      borderRadius: BorderRadius.circular(10),
      child: SizedBox.fromSize(
        size: widget.size,
        child: ColoredBox(
          color: scheme.surfaceContainerHighest,
          child: allowed && hasThumbnail
              ? IgnorePointer(
                  child: Thumbnail(
                    item: _preview,
                    booru: source,
                    isStandalone: true,
                    useHero: false,
                    forceThumbnail: true,
                  ),
                )
              : Icon(
                  allowed ? Icons.image_outlined : Icons.hide_image_outlined,
                  color: scheme.onSurfaceVariant,
                ),
        ),
      ),
    );
    if (!allowed || widget.maxTagLines == 0) return widget.builder(thumbnail, null);
    final tags = _tags ??= downloadTagSummary(_preview);
    if (tags.isEmpty) return widget.builder(thumbnail, null);
    final summary = Text.rich(
      TextSpan(
        children: [
          for (final (index, tag) in tags.indexed) ...[
            if (index > 0) const TextSpan(text: ' · '),
            TextSpan(
              text: tag.fullString.replaceAll('_', ' ').trim(),
              style: tag.tagType.isNone ? null : TextStyle(color: Color.lerp(tag.getColour(), scheme.onSurface, .4)),
            ),
          ],
        ],
      ),
      style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
      maxLines: widget.maxTagLines,
      overflow: TextOverflow.ellipsis,
    );
    return widget.builder(thumbnail, summary);
  }
}
