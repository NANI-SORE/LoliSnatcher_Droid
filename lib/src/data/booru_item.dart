import 'dart:convert';

import 'package:flutter/material.dart';

import 'package:equatable/equatable.dart';
import 'package:get/get.dart';

import 'package:lolisnatcher/src/data/note_item.dart';
import 'package:lolisnatcher/src/data/booru_identity.dart';
import 'package:lolisnatcher/src/data/tag.dart';
import 'package:lolisnatcher/src/handlers/settings_handler.dart';
import 'package:lolisnatcher/src/utils/tools.dart';

double? _sanitizeAspectRatio(double? value) {
  return value != null && value.isFinite && value > 0 ? value : null;
}

// ignore: must_be_immutable
class BooruItem extends Equatable {
  BooruItem({
    required this.fileURL,
    required this.sampleURL,
    required this.thumbnailURL,
    required this.tagsList,
    required this.postURL,
    this.fileExt,
    this.fileNameExtras = '',
    this.fileSize,
    this.fileWidth,
    this.fileHeight,
    this.sampleWidth,
    this.sampleHeight,
    this.previewWidth,
    this.previewHeight,
    this.hasNotes,
    this.hasComments,
    this.serverId,
    this.savedFileName,
    this.rating, // safe, explicit...
    this.score,
    this.uploaderId,
    this.uploaderName,
    this.sourceIdentity,
    this.description,
    this.sources,
    this.md5String,
    this.postDate,
    this.postDateFormat,
  }) {
    // Create a unique key for every loaded item, to later use them to read the state of their viewer
    key = GlobalKey();

    if (sampleURL.isEmpty || sampleURL == 'null') {
      sampleURL = thumbnailURL;
    }
    fileExt = (fileExt ?? Tools.getFileExt(fileURL)).toLowerCase();

    if (fileWidth != null && fileHeight != null) {
      fileAspectRatio = fileWidth! / fileHeight!;
    }
    if (sampleWidth != null && sampleHeight != null) {
      sampleAspectRatio = sampleWidth! / sampleHeight!;
    }
    if (previewWidth != null && previewHeight != null) {
      previewAspectRatio = previewWidth! / previewHeight!;
    }

    mediaType = Rx<MediaType>(MediaType.fromExtension(fileExt));
    if (mediaType.value.isImage && tagsList.any((t) => t.fullString == 'animated')) {
      mediaType.value = MediaType.animation;
    }
  }

  late Key key;
  String fileURL;
  String sampleURL;
  String thumbnailURL;
  String postURL;

  static bool isHydrusPost(String url) => url.contains('/get_files/file_metadata?file_ids=[');

  /// Older Hydrus rows included a rotating access key in the post URL.
  static String postIdentity(String url) => isHydrusPost(url) ? url.split('&Hydrus-Client-API-Access-Key=').first : url;
  List<Tag> tagsList;
  late Rx<MediaType> mediaType;
  Rxn<MediaType> possibleMediaType = Rxn<MediaType>(null);
  RxnBool isSnatched = RxnBool(null), isFavourite = RxnBool(null);
  RxBool isNoScale = false.obs, toggleQuality = false.obs;
  bool isUpdated = false;

  String? fileExt;
  String? serverId;
  String? savedFileName;
  String? rating;
  String? score;
  String? uploaderId;
  String? uploaderName;
  BooruIdentity? sourceIdentity;
  String? description;
  String? md5String;
  String? postDate;
  String? postDateFormat;
  String fileNameExtras;
  List<String>? sources;
  RxList<NoteItem> notes = RxList([]);
  bool? hasNotes, hasComments;
  double? fileWidth;
  double? fileHeight;
  double? _fileAspectRatio;
  double? get fileAspectRatio => _fileAspectRatio;
  set fileAspectRatio(double? value) => _fileAspectRatio = _sanitizeAspectRatio(value);
  double? sampleWidth;
  double? sampleHeight;
  double? _sampleAspectRatio;
  double? get sampleAspectRatio => _sampleAspectRatio;
  set sampleAspectRatio(double? value) => _sampleAspectRatio = _sanitizeAspectRatio(value);
  double? previewWidth;
  double? previewHeight;
  double? _previewAspectRatio;
  double? get previewAspectRatio => _previewAspectRatio;
  set previewAspectRatio(double? value) => _previewAspectRatio = _sanitizeAspectRatio(value);
  int? fileSize;

  /// The API page number this item was fetched from. -1 means unknown/unset.
  int fetchedPage = -1;
  List<Tag>? _cachedLegacyFilterTags;
  int _cachedLegacyFiltersVersion = -1;
  List<Tag>? _cachedContentMetadataTags;
  bool _cachedIsHidden = false;
  bool _cachedIsMarked = false;
  bool _cachedIsSound = false;
  bool _cachedIsAI = false;

  bool get isLong {
    return fileAspectRatio != null && fileAspectRatio! < 0.3;
  }

  bool get isHidden {
    _updateLegacyFilterMetadata();
    return _cachedIsHidden;
  }

  bool get isMarked {
    _updateLegacyFilterMetadata();
    return _cachedIsMarked;
  }

  bool get isSound {
    _updateContentMetadata();
    return _cachedIsSound;
  }

  bool get isAI {
    _updateContentMetadata();
    return _cachedIsAI;
  }

  void _updateLegacyFilterMetadata() {
    final settingsHandler = SettingsHandler.instance;
    if (identical(_cachedLegacyFilterTags, tagsList) &&
        _cachedLegacyFiltersVersion == settingsHandler.tagsFiltersMetadataVersion) {
      return;
    }

    final cleanTags = settingsHandler.cleanTagsList(tagsList);
    _cachedLegacyFilterTags = tagsList;
    _cachedLegacyFiltersVersion = settingsHandler.tagsFiltersMetadataVersion;
    _cachedIsHidden = settingsHandler.containsHidden(cleanTags);
    _cachedIsMarked = settingsHandler.containsMarked(cleanTags);
  }

  void _updateContentMetadata() {
    if (identical(_cachedContentMetadataTags, tagsList)) return;
    final cleanTags = SettingsHandler.instance.cleanTagsList(tagsList);
    _cachedContentMetadataTags = tagsList;
    _cachedIsSound = SettingsHandler.instance.containsSound(cleanTags);
    _cachedIsAI = SettingsHandler.instance.containsAI(cleanTags);
  }

  Map<String, dynamic> toJson() {
    return {
      'postURL': postURL,
      'fileURL': fileURL,
      'sampleURL': sampleURL,
      'thumbnailURL': thumbnailURL,
      'tags': tagsList,
      'fileExt': fileExt,
      'isFavourite': isFavourite.value,
      'isSnatched': isSnatched.value,
      'serverId': serverId,
      'savedFileName': savedFileName,
      'rating': rating,
      'score': score,
      'uploaderId': uploaderId,
      'uploaderName': uploaderName,
      if (sourceIdentity != null) 'sourceIdentity': sourceIdentity!.toJson(),
      'sources': sources,
      'md5String': md5String,
      'postDate': postDate,
      'postDateFormat': postDateFormat,
    };
  }

  @override
  String toString() {
    return jsonEncode(toJson());
  }

  @override
  List<Object?> get props => [
    key,
    fileURL,
    sampleURL,
    thumbnailURL,
    postURL,
    tagsList,
    mediaType,
    possibleMediaType,
    isSnatched,
    isFavourite,
    isNoScale,
    toggleQuality,
    isUpdated,
    fileExt,
    serverId,
    rating,
    score,
    uploaderId,
    uploaderName,
    sourceIdentity,
    description,
    md5String,
    postDate,
    postDateFormat,
    fileNameExtras,
    sources,
    notes,
    hasNotes,
    hasComments,
    fileWidth,
    fileHeight,
    fileAspectRatio,
    sampleWidth,
    sampleHeight,
    sampleAspectRatio,
    previewWidth,
    previewHeight,
    previewAspectRatio,
    fileSize,
  ];

  static BooruItem fromJSON(String jsonString) {
    final Map<String, dynamic> json = jsonDecode(jsonString);
    return BooruItem.fromMap(json);
  }

  static BooruItem fromMap(Map<String, dynamic> json) {
    final tags = (json['tags'] as List? ?? const [])
        .map((tag) => tag is Map ? Tag.fromJson(Map<String, dynamic>.from(tag)) : Tag(tag.toString()))
        .toList();
    //BooruItem(this.fileURL,this.sampleURL,this.thumbnailURL,this.tagsList,this.postURL,this.fileExt
    final BooruItem item = BooruItem(
      fileURL: json['fileURL'].toString(),
      sampleURL: json['sampleURL'].toString(),
      thumbnailURL: json['thumbnailURL'].toString(),
      tagsList: tags,
      postURL: json['postURL'].toString(),
      fileExt: json['fileExt']?.toString(),
      fileNameExtras: json['fileNameExtras']?.toString() ?? '',
      serverId: json['serverId']?.toString(),
      rating: json['rating']?.toString(),
      score: json['score']?.toString(),
      uploaderId: json['uploaderId']?.toString(),
      uploaderName: json['uploaderName']?.toString(),
      sourceIdentity: _readSourceIdentity(json['sourceIdentity']),
      sources: (json['sources'] as List?)?.map((source) => source.toString()).toList(),
      md5String: json['md5String']?.toString(),
      postDate: json['postDate']?.toString(),
      postDateFormat: json['postDateFormat']?.toString(),
    );
    item.isFavourite.value = json['isFavourite'].toString() == 'true';
    item.isSnatched.value = json['isSnatched'].toString() == 'true';
    item.savedFileName = _nullableString(json['savedFileName']);
    return item;
  }

  static BooruItem fromDBRow(dynamic row, List<String> tags) {
    final BooruItem item = BooruItem(
      fileURL: row['fileURL'].toString(),
      sampleURL: row['sampleURL'].toString(),
      thumbnailURL: row['thumbnailURL'].toString(),
      // use custom separator to avoid conflicts with tags containing commas
      fileExt: row['fileURL'].toString().contains('Hydrus-Client-API') ? 'extra' : null,
      tagsList: tags.map(Tag.new).toList(),
      postURL: row['postURL'].toString(),
      serverId: row['serverId']?.toString(),
      savedFileName: _nullableString(row['savedFileName']),
    );
    if (item.mediaType.value.isUnknown || item.mediaType.value.isNeedToGuess) {
      item.possibleMediaType.value = MediaType.values
          .where((type) => (type.isVideo || type.isImageOrAnimation) && type.toJson() == row['mediaType'])
          .firstOrNull;
    }
    item.isFavourite.value = Tools.intToBool(row['isFavourite']);
    item.isSnatched.value = Tools.intToBool(row['isSnatched']);
    return item;
  }

  static BooruIdentity? _readSourceIdentity(dynamic value) {
    try {
      final decoded = value is String ? jsonDecode(value) : value;
      return decoded is Map ? BooruIdentity.fromJson(Map<String, dynamic>.from(decoded)) : null;
    } on FormatException {
      return null;
    }
  }

  static String? _nullableString(dynamic value) {
    if (value == null) return null;
    final str = value.toString();
    if (str.isEmpty || str == 'null') return null;
    return str;
  }
}

enum MediaType {
  image,
  video,
  animation,
  notSupportedAnimation,
  unknown,
  needToGuess,
  needToLoadItem,
  ;

  bool get isImage {
    return this == MediaType.image;
  }

  bool get isImageOrAnimation {
    return this == MediaType.image || this == MediaType.animation || this == MediaType.notSupportedAnimation;
  }

  bool get isVideo {
    return this == MediaType.video;
  }

  bool get isAnimation {
    return this == MediaType.animation;
  }

  bool get isNotSupportedAnimation {
    return this == MediaType.notSupportedAnimation;
  }

  bool get isUnknown {
    return this == MediaType.unknown;
  }

  bool get isNeedToGuess {
    return this == MediaType.needToGuess;
  }

  bool get isNeedToLoadItem {
    return this == MediaType.needToLoadItem;
  }

  String toJson() {
    return name.replaceAll(RegExp('(?<=[a-z])(?=[A-Z])'), '_').toLowerCase();
  }

  static MediaType fromExtension(String? ext) {
    switch (ext) {
      case 'jpg':
      case 'jpeg':
      case 'png':
      case 'webp':
      case 'avif':
        return MediaType.image;

      case 'mp4':
      case 'webm':
        return MediaType.video;

      case 'gif':
        return MediaType.animation;

      case 'apng':
        return MediaType.notSupportedAnimation;

      case 'extra':
        return MediaType.needToGuess;

      case 'loadItem':
        return MediaType.needToLoadItem;

      default:
        return MediaType.unknown;
    }
  }
}
