import 'package:lolisnatcher/src/data/booru_item.dart';
import 'package:lolisnatcher/src/data/tag.dart';
import 'package:lolisnatcher/src/data/tag_type.dart';
import 'package:lolisnatcher/src/handlers/tag_handler.dart';

int comparePreviewTags(Tag a, Tag b) {
  final byType = a.tagType.index.compareTo(b.tagType.index);
  return byType != 0 ? byType : a.fullString.compareTo(b.fullString);
}

List<Tag> sortedPreviewTags(BooruItem item) {
  final cache = TagHandler.instance.tagMap;
  return item.tagsList.map((tag) {
    final type = tag.tagType.isNone ? cache[tag.fullString.toLowerCase()]?.tagType : null;
    return tag.copyWith(tagType: type);
  }).toList()..sort(comparePreviewTags);
}

List<Tag> downloadTagSummary(BooruItem item) {
  final tags = sortedPreviewTags(item)..removeWhere((tag) => tag.fullString.trim().isEmpty);
  final perType = tags.every((tag) => tag.tagType.isNone) ? 5 : 3;
  final counts = <TagType, int>{};
  final seen = <String>{};
  final result = <Tag>[];
  for (final tag in tags) {
    final count = counts[tag.tagType] ?? 0;
    if (count >= perType || !seen.add(tag.fullString.trim().toLowerCase())) continue;
    counts[tag.tagType] = count + 1;
    result.add(tag);
    if (result.length == 8) break;
  }
  return result;
}
