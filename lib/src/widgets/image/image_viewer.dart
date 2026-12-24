import 'package:lolisnatcher/src/widgets/tags_filters/tag_filter_details_sheet.dart';
import 'package:flutter_avif/flutter_avif.dart' show AvifFileType, isAvifFile;
import 'package:lolisnatcher/src/data/tag_filter_evaluation.dart';
import 'package:lolisnatcher/src/services/image_writer.dart';
import 'package:lolisnatcher/src/services/offline_media_resolver.dart';
import 'package:lolisnatcher/src/data/settings/setting_key.dart';

import 'dart:async';
import 'dart:developer' as developer;
import 'dart:math';
import 'dart:ui';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'package:dio/dio.dart';
import 'package:lolisnatcher/src/utils/extensions.dart';
import 'package:photo_view/photo_view.dart';

import 'package:lolisnatcher/src/data/booru.dart';
import 'package:lolisnatcher/src/data/booru_item.dart';
import 'package:lolisnatcher/src/handlers/service_handler.dart';
import 'package:lolisnatcher/src/handlers/settings_handler.dart';
import 'package:lolisnatcher/src/handlers/viewer_handler.dart';
import 'package:lolisnatcher/src/services/image_memory_manager.dart';
import 'package:lolisnatcher/src/services/image_download_request.dart';
import 'package:lolisnatcher/src/services/image_metadata.dart';
import 'package:lolisnatcher/src/widgets/image/region_image_view.dart';
import 'package:lolisnatcher/src/utils/content_policy.dart';
import 'package:lolisnatcher/src/utils/dio_network.dart';
import 'package:lolisnatcher/src/utils/tools.dart';
import 'package:lolisnatcher/src/widgets/common/media_loading.dart';
import 'package:lolisnatcher/src/widgets/common/preserve_media_animations.dart';
import 'package:lolisnatcher/src/widgets/image/custom_network_image.dart';
import 'package:lolisnatcher/src/widgets/thumbnail/thumbnail.dart';
import 'package:lolisnatcher/src/widgets/thumbnail/thumbnail_hero.dart';

enum ViewerStopReason {
  user,
  error,
  tooBig,
  memoryLimit,
  hidden,
  blurred,
  videoError,
  reset,
  ;

  bool get isUser => this == user;
  bool get isError => this == error;
  bool get isTooBig => this == tooBig;
  bool get isHidden => this == hidden;
  bool get isBlurred => this == blurred;
  bool get isFiltered => isHidden || isBlurred;
  bool get isVideoError => this == videoError;
  bool get isReset => this == reset;
}

enum PreloadBlockState {
  tooBig,
  ignore,
  initial,
  ;

  bool get isTooBig => this == tooBig;
  bool get isIgnore => this == ignore;
  bool get isInitial => this == initial;
}

class ImageViewer extends StatefulWidget {
  const ImageViewer(
    this.booruItem, {
    required this.booru,
    required this.isViewed,
    this.filterEvaluation = const TagFilterEvaluation.empty(),
    this.allowOfflineLocalMedia = false,
    this.allowOfflineThumbnailGeneration = false,
    this.isRevealed,
    this.onReveal,
    this.isStandalone = false,
    this.allowHidden = false,
    this.fullQuality = false,
    this.onReloadItem,
    super.key,
  });

  final BooruItem booruItem;
  final Booru booru;
  final bool isViewed;
  final TagFilterEvaluation filterEvaluation;
  final bool allowOfflineLocalMedia;
  final bool allowOfflineThumbnailGeneration;

  /// Gallery-owned reveal choice, retained even when this viewer is recreated.
  final bool Function()? isRevealed;
  final VoidCallback? onReveal;

  /// Standalone viewers do not read or update shared gallery state.
  final bool isStandalone;

  /// Bypasses user tag filters only; content policy still applies.
  final bool allowHidden;
  final bool fullQuality;

  /// Lets standalone hosts refresh metadata without updating saved/gallery items.
  final VoidCallback? onReloadItem;

  @override
  State<ImageViewer> createState() => ImageViewerState();
}

class ImageViewerState extends State<ImageViewer> {
  final settingsHandler = SettingsHandler.instance;
  ViewerHandler? get viewerHandler => widget.isStandalone ? null : ViewerHandler.instance;

  PhotoViewScaleStateController scaleController = PhotoViewScaleStateController();
  PhotoViewController viewController = PhotoViewController();

  final ValueNotifier<int> total = ValueNotifier(0), received = ValueNotifier(0), startedAt = ValueNotifier(0);
  final ValueNotifier<bool> isFirstBuild = ValueNotifier(true);
  final ValueNotifier<bool> isLoaded = ValueNotifier(false);
  final ValueNotifier<bool> isDisplayReady = ValueNotifier(false);
  final ValueNotifier<bool> isDetailReady = ValueNotifier(false);
  final ValueNotifier<bool> isViewed = ValueNotifier(false);
  final ValueNotifier<bool> isFromCache = ValueNotifier(false);
  final ValueNotifier<bool> isZoomed = ValueNotifier(false);
  final ValueNotifier<bool> isStopped = ValueNotifier(false);
  final ValueNotifier<bool> showLoading = ValueNotifier(true);

  PreloadBlockState blockPreloadState = .initial;
  final ValueNotifier<ViewerStopReason?> stopReason = ValueNotifier(null);
  final ValueNotifier<String?> stopDetails = ValueNotifier(null);

  final ValueNotifier<ImageProvider?> mainProvider = ValueNotifier(null);
  ImageStreamListener? imageListener;
  ImageStream? imageStream;
  StreamSubscription<PhotoViewControllerValue>? viewStateSubscription;
  StreamSubscription<PhotoViewScaleState>? scaleStateSubscription;
  int _loadGeneration = 0;

  String imageFolder = 'media';
  CancelToken? cancelToken;
  CancelToken? loadItemCancelToken;

  File? localImageFile;
  bool _localIsDerived = false;
  bool _usingSavedFile = false;
  bool didTryLocalSavedFallback = false;
  int? _handlingErrorGeneration;
  DownloadedImageFile? _download;
  RegionImageSource? _regionSource;
  int _loadRetries = 0;
  bool _ignoreTagsForLoad = false;
  bool _captchaForLoad = false;
  bool _sourceIsAnimated = false;
  bool get _hasAnimation => _sourceIsAnimated || widget.booruItem.mediaType.value.isAnimation;
  bool isTiled = false;
  final ValueNotifier<bool?> isTilingProcessing = ValueNotifier(null);
  Size? tiledSize;

  bool get isProviderLoaded {
    if (widget.filterEvaluation.isBlurred && !_ignoreTagsForLoad) return false;
    if (isTilingProcessing.value != false) {
      return false;
    }

    if (isTiled && _regionSource != null) {
      return true;
    } else {
      return mainProvider.value != null;
    }
  }

  void onSize(int? size) {
    // TODO find a way to stop loading based on size when caching is enabled
    final int? maxSize = SX.preloadSizeLimit.valueForBooru(widget.booru.name) == 0
        ? null
        : (1024 * 1024 * SX.preloadSizeLimit.valueForBooru(widget.booru.name) * 1000).round();
    if (size != null && size > 0) {
      widget.booruItem.fileSize = size;
    }

    if (size == null) {
      //
    } else if (size == 0) {
      stopLoading(
        reason: .error,
        title: context.loc.media.loading.fileIsZeroBytes,
      );
      return;
    } else if (maxSize != null && (size > maxSize) && !blockPreloadState.isIgnore) {
      stopLoading(
        reason: .tooBig,
        details:
            '${context.loc.media.loading.fileSize(size: Tools.formatBytes(size, 2))}\n'
            '${context.loc.media.loading.sizeLimit(limit: Tools.formatBytes(maxSize, 2, withTrailingZeroes: false))}',
      );
      return;
    }

    if (SX.preloadHeight.valueForBooru(widget.booru.name) != 0 &&
        widget.booruItem.fileHeight != null &&
        widget.booruItem.fileHeight! > SX.preloadHeight.valueForBooru(widget.booru.name) &&
        !blockPreloadState.isIgnore) {
      stopLoading(
        reason: .tooBig,
        details:
            '${context.loc.media.loading.fileSize(size: '${widget.booruItem.fileWidth?.toFormattedString()}x${widget.booruItem.fileHeight?.toFormattedString()}')}\n'
            '${context.loc.media.loading.sizeLimit(limit: '...x${SX.preloadHeight.valueForBooru(widget.booru.name).toFormattedString()}')}',
      );
      return;
    }
  }

  void onBytesAdded(int receivedNew, int? totalNew) {
    received.value = receivedNew;
    if (totalNew != null) {
      total.value = totalNew;
    }
    onSize(totalNew ?? receivedNew);
  }

  void onError(Object error) {
    showLoading.value = true;
    final cancelled = error is DioException && CancelToken.isCancel(error);
    if ((cancelled || (error is ImageMemoryException && error.isTransient)) && _loadRetries < 2) {
      if (widget.isViewed && error is ImageMemoryException) {
        ImageMemoryManager.instance.handleMemoryPressure();
      }
      _loadRetries++;
      disposables();
      isLoaded.value = false;
      final generation = _loadGeneration;
      unawaited(_retryLoad(generation));
      return;
    }
    if (error is ImageMemoryException) {
      // Keep the selected source and resolution. A lower-quality substitute
      // must never be reported as a successful viewer load.
      stopLoading(reason: error.isTransient ? .error : .memoryLimit, details: error.reason);
      return;
    }
    if (cancelled) {
      stopLoading(reason: .error, details: error.toString());
    } else {
      if (error is DioException) {
        stopLoading(
          reason: .error,
          title: error.type.name,
          details: (error.response?.statusCode != null)
              ? '${error.response?.statusCode} - ${error.response?.statusMessage ?? DioNetwork.badResponseExceptionMessage(error.response?.statusCode)}'
              : null,
        );
      } else {
        stopLoading(
          reason: .error,
          details: error.toString(),
        );
      }
    }
  }

  Future<void> _retryLoad(int generation) async {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_isCurrentLoad(generation)) return;
      viewerHandler?.setLoaded(widget.key, false);
    });
    // Let background viewers and thumbnail codecs release their ownership.
    await WidgetsBinding.instance.endOfFrame;
    await WidgetsBinding.instance.endOfFrame;
    if (!_isCurrentLoad(generation)) return;
    PaintingBinding.instance.imageCache.clear();
    await initViewer(_ignoreTagsForLoad, withCaptchaCheck: _captchaForLoad);
  }

  void _updateViewerFocus() {
    ImageMemoryManager.instance.setImageViewerActive(
      this,
      widget.isViewed && !isStopped.value,
    );
  }

  @override
  void initState() {
    super.initState();

    isViewed.value = widget.isViewed;
    widget.booruItem.isNoScale.addListener(noScaleListener);
    widget.booruItem.toggleQuality.addListener(toggleQualityListener);
    _updateViewerFocus();

    viewerHandler?.addViewed(widget.key);

    // debug output
    viewStateSubscription = viewController.outputStateStream.listen(onViewStateChanged);
    scaleStateSubscription = scaleController.outputScaleStateStream.listen(onScaleStateChanged);

    if (isFirstBuild.value) {
      isFirstBuild.value = false;
      initViewer(false);
    }
  }

  @override
  void didUpdateWidget(ImageViewer oldWidget) {
    super.didUpdateWidget(oldWidget);
    // force redraw on item data change
    if (oldWidget.booruItem != widget.booruItem) {
      oldWidget.booruItem.isNoScale.removeListener(noScaleListener);
      oldWidget.booruItem.toggleQuality.removeListener(toggleQualityListener);
      disposables();
      widget.booruItem.isNoScale.addListener(noScaleListener);
      widget.booruItem.toggleQuality.addListener(toggleQualityListener);
      _loadRetries = 0;
      _ignoreTagsForLoad = false;
      _sourceIsAnimated = false;
      blockPreloadState = .initial;
      final generation = _loadGeneration;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!_isCurrentLoad(generation)) return;

        stopLoading(reason: .reset);
        initViewer(false);
      });
    } else {
      final oldEvaluation = oldWidget.filterEvaluation;
      final evaluation = widget.filterEvaluation;
      final filterChanged =
          oldEvaluation.isBlurred != evaluation.isBlurred ||
          oldEvaluation.hideAsBlur != evaluation.hideAsBlur ||
          oldEvaluation.primaryMatch?.rule.id != evaluation.primaryMatch?.rule.id ||
          oldEvaluation.primaryMatch?.rule.updatedAt != evaluation.primaryMatch?.rule.updatedAt ||
          oldEvaluation.loadingFilterDetails != evaluation.loadingFilterDetails;
      if (filterChanged && (evaluation.isBlurred || oldEvaluation.isBlurred)) {
        _loadGeneration++;
        _ignoreTagsForLoad = false;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          if (widget.filterEvaluation.isBlurred) {
            _stopForFilter(widget.filterEvaluation);
          } else if (oldEvaluation.isBlurred) {
            initViewer(false);
          }
        });
      }
    }

    if (oldWidget.isViewed != widget.isViewed) {
      isViewed.value = widget.isViewed;
      if (_hasAnimation) {
        if (widget.isViewed && oldWidget.booruItem == widget.booruItem) {
          _loadRetries = 0;
          unawaited(initViewer(false));
        } else if (!widget.isViewed) {
          disposables();
          isLoaded.value = false;
        }
      }
      _updateViewerFocus();
      if (!isViewed.value && !widget.isStandalone) {
        // reset zoom if not viewed
        resetZoom();
      }
    }
  }

  bool get useFullImage =>
      widget.fullQuality ||
      (SX.galleryMode.valueForBooru(widget.booru.name).isFullRes
          ? !widget.booruItem.toggleQuality.value
          : widget.booruItem.toggleQuality.value);

  Future<void> initViewer(
    bool ignoreTagsCheck, {
    bool withCaptchaCheck = false,
    OfflineMediaResolution? savedFallback,
    bool networkOnly = false,
  }) async {
    // An offscreen GIF needs only its thumbnail. Its native animation codec
    // must not reserve the memory needed by the currently viewed GIF.
    if (_hasAnimation && !widget.isViewed) return;
    _ignoreTagsForLoad =
        ignoreTagsCheck || widget.allowHidden || _ignoreTagsForLoad || (widget.isRevealed?.call() ?? false);
    _captchaForLoad = withCaptchaCheck;
    final int loadGeneration = ++_loadGeneration;
    if (!ContentPolicy.isItemAllowed(widget.booru, widget.booruItem)) {
      stopLoading(reason: .reset);
      return;
    }
    if (widget.filterEvaluation.isBlurred && !_ignoreTagsForLoad) {
      _stopForFilter(widget.filterEvaluation);
      return;
    }

    isStopped.value = false;
    isLoaded.value = false;
    _updateViewerFocus();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_isCurrentLoad(loadGeneration)) return;

      viewerHandler?.setStopped(widget.key, false);
      if (!isLoaded.value) viewerHandler?.setLoaded(widget.key, false);
    });

    startedAt.value = DateTime.now().millisecondsSinceEpoch;

    ImageProvider? newProvider;
    try {
      if (widget.isViewed) {
        await WidgetsBinding.instance.endOfFrame;
        await WidgetsBinding.instance.endOfFrame;
        if (!_isCurrentLoad(loadGeneration)) return;
      }
      newProvider = await getImageProvider(
        loadGeneration: loadGeneration,
        withCaptchaCheck: withCaptchaCheck || widget.isStandalone,
        savedFallback: savedFallback,
        networkOnly: networkOnly,
      );
    } catch (error) {
      if (_isCurrentLoad(loadGeneration)) _handleProviderError(error, loadGeneration);
      return;
    }

    if (!_isCurrentLoad(loadGeneration)) {
      return;
    }

    isTilingProcessing.value = false;
    if (isTiled) return;
    if (newProvider == null) return;
    mainProvider.value = newProvider;
    _removeImageStreamListener();
    imageStream = mainProvider.value!.resolve(ImageConfiguration.empty);
    imageListener = ImageStreamListener(
      (imageInfo, syncCall) {
        // Release this bookkeeping listener's clone, preserving cache/render handles.
        imageInfo.dispose();
        if (!_isCurrentLoad(loadGeneration)) return;

        final prevIsLoaded = isLoaded.value;
        isDisplayReady.value = true;
        isDetailReady.value = true;
        isLoaded.value = true;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!_isCurrentLoad(loadGeneration)) return;

          // without this check gifs will keep resetting zoom on every frame change
          // because every frame is considered as new image
          if (prevIsLoaded == false) {
            resetZoom();
          }
          viewerHandler?.setLoaded(widget.key, true);
        });
      },
      onChunk: (event) {
        if (!_isCurrentLoad(loadGeneration)) return;

        onBytesAdded(event.cumulativeBytesLoaded, event.expectedTotalBytes);
      },
      onError: (e, stack) {
        if (_isCurrentLoad(loadGeneration)) {
          _handleProviderError(e, loadGeneration);
        }
      },
    );
    imageStream!.addListener(imageListener!);
  }

  void forceLoad() {
    if (isStopped.value) {
      onManualRestart();
    }
  }

  void _stopForFilter(TagFilterEvaluation evaluation) {
    stopLoading(
      reason: evaluation.hideAsBlur ? ViewerStopReason.hidden : ViewerStopReason.blurred,
      details: evaluation.loadingFilterDetails,
    );
  }

  void noScaleListener() {
    _loadRetries = 0;
    stopLoading(reason: .reset);
    initViewer(false);
  }

  void toggleQualityListener() {
    _loadRetries = 0;
    stopLoading(reason: .reset);
    initViewer(false);
  }

  Future<ImageProvider?> getImageProvider({
    required int loadGeneration,
    bool withCaptchaCheck = false,
    OfflineMediaResolution? savedFallback,
    bool networkOnly = false,
  }) async {
    final url = useFullImage ? widget.booruItem.fileURL : widget.booruItem.sampleURL;
    imageFolder = url == widget.booruItem.thumbnailURL
        ? 'thumbnails'
        : (url == widget.booruItem.sampleURL && !useFullImage)
        ? 'samples'
        : 'media';
    cancelToken?.cancel();
    final token = CancelToken();
    cancelToken = token;
    final headers = await Tools.getFileCustomHeaders(widget.booru, item: widget.booruItem, checkForReferer: true);
    if (!_isCurrentLoad(loadGeneration)) return null;
    localImageFile = savedFallback?.file;
    _localIsDerived = savedFallback?.copiedFromSaf == true;
    _usingSavedFile = savedFallback != null;
    didTryLocalSavedFallback = savedFallback != null || networkOnly;
    if (savedFallback == null && !networkOnly) {
      final cachedPath = await ImageWriter().getCachePath(
        Uri.base.resolve(url).toString(),
        imageFolder,
        clearName: true,
        fileNameExtras: widget.booruItem.fileNameExtras,
      );
      if (!_isCurrentLoad(loadGeneration)) return null;
      if (cachedPath != null) {
        localImageFile = File(cachedPath);
        _localIsDerived = true;
      } else if (widget.allowOfflineLocalMedia) {
        final resolution = await OfflineMediaResolver.instance.resolve(
          widget.booruItem,
          widget.booru,
          allowUntrackedItem: true,
        );
        if (!_isCurrentLoad(loadGeneration)) return null;
        localImageFile = resolution.file;
        _usingSavedFile = resolution.isAvailable;
        _localIsDerived = resolution.copiedFromSaf;
      }
    }
    final DownloadedImageFile download;
    if (localImageFile case final file?) {
      download = DownloadedImageFile(file);
      isFromCache.value = true;
    } else {
      final downloadTrace = kReleaseMode ? null : (developer.TimelineTask()..start('Image viewer download'));
      download = await NetworkImageLoader.downloadFile(
        ImageDownloadRequest(
          url: url,
          cacheFolder: imageFolder,
          fileNameExtras: widget.booruItem.fileNameExtras,
          withCache: SX.mediaCache.valueForBooru(widget.booru.name) && !networkOnly,
          headers: headers,
          withCaptchaCheck: withCaptchaCheck,
        ),
        cancelToken: token,
        isForeground: () => mounted && isViewed.value,
        onCacheDetected: (detected) {
          if (_isCurrentLoad(loadGeneration)) isFromCache.value = detected;
        },
        onReceiveProgress: (count, total) {
          if (_isCurrentLoad(loadGeneration)) onBytesAdded(count, total);
        },
      ).whenComplete(() => downloadTrace?.finish());
      localImageFile = download.file;
      _localIsDerived = !download.ownsFile;
    }
    if (!_isCurrentLoad(loadGeneration)) {
      await download.dispose();
      return null;
    }
    _download = download;
    // Disposal can race with asynchronous metadata reads or the region copy.
    final preparationSource = download.retain();
    final preparationTrace = kReleaseMode ? null : (developer.TimelineTask()..start('Image viewer preparation'));
    try {
      final reader = await download.file.open();
      final bool isAvif;
      try {
        isAvif = isAvifFile(await reader.read(16)) != AvifFileType.unknown;
      } finally {
        await reader.close();
      }
      final sourceIsAnimated = isAvif
          ? (await ImageMetadata.inspectAvif(download.file, token)).isAnimated
          : (await ImageMetadata.inspectAnimation(download.file, token)).animated;
      if (!_isCurrentLoad(loadGeneration)) return null;
      _sourceIsAnimated = sourceIsAnimated;
      if (_hasAnimation && !widget.isViewed) {
        // Payload metadata, rather than booru tags, decides whether a neighbor
        // would retain an animation codec or accidentally become static tiles.
        disposables();
        isLoaded.value = false;
        return null;
      }
      Size? sourceSize;
      final canTryRegions = Platform.isAndroid && !_hasAnimation && !isAvif;
      if (canTryRegions) {
        sourceSize = await ImageMemoryManager.instance.runDecode(
          await download.file.length() + 16 * 1024 * 1024,
          () => ServiceHandler.getImageRegionInfo(download.file.path),
          cancelToken: token,
          isForeground: () => mounted && isViewed.value,
        );
      }
      if (!_isCurrentLoad(loadGeneration)) return null;
      final regionSize = sourceSize;
      sourceSize ??= await NetworkImageLoader.inspectImageSize(
        download.file,
        cancelToken: token,
        isAvif: isAvif,
        isForeground: () => mounted && isViewed.value,
      );
      preparationTrace?.instant('metadataReady');
      if (!_isCurrentLoad(loadGeneration)) return null;
      final heightLimit = SX.preloadHeight.valueForBooru(widget.booru.name);
      if (heightLimit != 0 && sourceSize.height > heightLimit && !blockPreloadState.isIgnore) {
        stopLoading(
          reason: .tooBig,
          details:
              '${context.loc.media.loading.fileSize(size: '${sourceSize.width.toInt()}x${sourceSize.height.toInt()}')}\n'
              '${context.loc.media.loading.sizeLimit(limit: '...x${heightLimit.toFormattedString()}')}',
        );
        return null;
      }
      if (regionSize != null &&
          (regionSize.longestSide >= 4096 || regionSize.width * regionSize.height > 4 * 1000 * 1000)) {
        // Owned temporary downloads already have the required lifetime. Cache
        // files still need a private copy to survive cache maintenance.
        Directory? directory;
        DownloadedImageFile? retained;
        try {
          if (download.ownsFile) {
            retained = preparationSource.retain();
          } else {
            directory = await Directory.systemTemp.createTemp('image-regions-');
            final copyTrace = kReleaseMode ? null : (developer.TimelineTask()..start('Image region source copy'));
            final file = await download.file
                .copy('${directory.path}${Platform.pathSeparator}image')
                .whenComplete(() => copyTrace?.finish());
            retained = DownloadedImageFile(file, ownsFile: true, temporaryDirectory: directory);
          }
          if (!_isCurrentLoad(loadGeneration)) {
            await retained.dispose();
            return null;
          }
          _regionSource = RegionImageSource(retained, regionSize);
        } catch (_) {
          if (retained != null) {
            await retained.dispose();
          } else if (directory != null) {
            try {
              await File('${directory.path}${Platform.pathSeparator}image').delete();
            } on FileSystemException catch (_) {}
            try {
              await directory.delete();
            } on FileSystemException catch (_) {}
          }
          rethrow;
        }
        _download = null;
        await download.dispose();
        if (!_isCurrentLoad(loadGeneration)) return null;
        tiledSize = regionSize;
        isTiled = true;
        return null;
      }

      // A viewer opens a fresh playback session, even when a thumbnail has
      // already played a finite animation to its final frame.
      final playbackKey = Object();
      final ImageProvider provider = isAvif
          ? CustomNetworkAvifImage(
              url,
              playbackKey: playbackKey,
              preserveSourceResolution: true,
              isForeground: () => mounted && isViewed.value,
              localFilePath: download.file.path,
              preparedSource: download,
              cancelToken: token,
              headers: headers,
              withCache: SX.mediaCache.valueForBooru(widget.booru.name),
              cacheFolder: imageFolder,
              fileNameExtras: widget.booruItem.fileNameExtras,
            )
          : CustomNetworkImage(
              url,
              playbackKey: playbackKey,
              preserveSourceResolution: true,
              isForeground: () => mounted && isViewed.value,
              localFilePath: download.file.path,
              preparedSource: download,
              cancelToken: token,
              headers: headers,
              withCache: SX.mediaCache.valueForBooru(widget.booru.name),
              cacheFolder: imageFolder,
              fileNameExtras: widget.booruItem.fileNameExtras,
            );
      return provider;
    } finally {
      preparationTrace?.finish();
      await preparationSource.dispose();
    }
  }

  void _handleProviderError(Object error, int loadGeneration) {
    if (!_isCurrentLoad(loadGeneration) || _handlingErrorGeneration == loadGeneration) return;
    if (error is DioException && CancelToken.isCancel(error)) return;
    if (error is ImageMemoryException) {
      onError(error);
      return;
    }
    _handlingErrorGeneration = loadGeneration;
    unawaited(() async {
      try {
        if (localImageFile != null) {
          final failedFile = localImageFile!;
          final wasDerived = _localIsDerived;
          await mainProvider.value?.evict();
          if (!_isCurrentLoad(loadGeneration)) return;
          final removed = wasDerived && await ImageWriter().deleteDerivedCacheFile(failedFile);
          if (!_isCurrentLoad(loadGeneration)) return;
          // A damaged network cache must not bypass a valid downloaded original.
          if ((!_usingSavedFile || removed) && await tryLocalSavedFallback(loadGeneration)) return;
          if (!_isCurrentLoad(loadGeneration)) return;
          // A missing, unreadable, or corrupt local file must not prevent a network retry.
          disposables();
          isLoaded.value = false;
          await initViewer(_ignoreTagsForLoad, networkOnly: true);
          return;
        }
        if (await tryLocalSavedFallback(loadGeneration)) return;
        if (_isCurrentLoad(loadGeneration)) onError(error);
      } catch (_) {
        if (_isCurrentLoad(loadGeneration)) onError(error);
      } finally {
        if (_handlingErrorGeneration == loadGeneration) _handlingErrorGeneration = null;
      }
    }());
  }

  Future<bool> tryLocalSavedFallback(int loadGeneration) async {
    if (!_isCurrentLoad(loadGeneration) || didTryLocalSavedFallback || !widget.allowOfflineLocalMedia) return false;
    didTryLocalSavedFallback = true;
    final resolution = await OfflineMediaResolver.instance.resolve(
      widget.booruItem,
      widget.booru,
      allowUntrackedItem: true,
    );
    if (!_isCurrentLoad(loadGeneration) || !resolution.isAvailable) return false;
    disposables();
    isLoaded.value = false;
    await initViewer(_ignoreTagsForLoad, savedFallback: resolution);
    return true;
  }

  void stopLoading({
    required ViewerStopReason reason,
    String? title,
    String? details,
  }) {
    disposables();

    isTilingProcessing.value = null;
    mainProvider.value = null;

    total.value = 0;
    received.value = 0;

    startedAt.value = 0;

    isLoaded.value = false;
    isFromCache.value = false;
    isStopped.value = true;
    _updateViewerFocus();
    stopReason.value = reason;
    stopDetails.value = '${title != null ? '$title\n' : ''}${details ?? ''}';

    if (reason.isTooBig) {
      blockPreloadState = .tooBig;
    }

    final generation = _loadGeneration;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_isCurrentLoad(generation)) return;

      viewerHandler?.setStopped(widget.key, true);
      viewerHandler?.setLoaded(widget.key, false);
    });
  }

  @override
  void dispose() {
    ImageMemoryManager.instance.setImageViewerActive(this, false);
    widget.booruItem.isNoScale.removeListener(noScaleListener);
    widget.booruItem.toggleQuality.removeListener(toggleQualityListener);
    disposables();

    viewStateSubscription?.cancel();
    scaleStateSubscription?.cancel();
    scaleController.dispose();
    viewController.dispose();
    disposeNotifiers();

    viewerHandler?.removeViewed(widget.key);
    super.dispose();
  }

  void disposables() {
    _loadGeneration++;
    isDisplayReady.value = false;
    isDetailReady.value = false;
    _removeImageStreamListener();

    if (!(cancelToken?.isCancelled ?? true)) {
      cancelToken?.cancel();
    }
    cancelToken = null;

    if (!(loadItemCancelToken?.isCancelled ?? true)) {
      loadItemCancelToken?.cancel();
    }
    loadItemCancelToken = null;

    _regionSource?.dispose();
    _regionSource = null;
    final download = _download;
    _download = null;
    if (download != null) unawaited(download.dispose());
    isTiled = false;
    tiledSize = null;

    // Viewer providers have their own playback identity; no thumbnail relies
    // on keeping a completed viewer animation in the cache.
    unawaited(mainProvider.value?.evict());

    mainProvider.value = null;
    localImageFile = null;
  }

  bool _isCurrentLoad(int loadGeneration) {
    return mounted && loadGeneration == _loadGeneration;
  }

  void _removeImageStreamListener() {
    final ImageStreamListener? listener = imageListener;
    if (listener != null) {
      imageStream?.removeListener(listener);
    }
    imageStream = null;
    imageListener = null;
  }

  void disposeNotifiers() {
    total.dispose();
    received.dispose();
    startedAt.dispose();
    isFirstBuild.dispose();
    isLoaded.dispose();
    isDisplayReady.dispose();
    isDetailReady.dispose();
    isViewed.dispose();
    isFromCache.dispose();
    isZoomed.dispose();
    isStopped.dispose();
    showLoading.dispose();
    stopReason.dispose();
    stopDetails.dispose();
    mainProvider.dispose();
    isTilingProcessing.dispose();
  }

  // debug functions
  void onScaleStateChanged(PhotoViewScaleState scaleState) {
    // print(scaleState);

    // manual zoom || double tap || double tap AFTER double tap
    isZoomed.value =
        scaleState == PhotoViewScaleState.zoomedIn ||
        scaleState == PhotoViewScaleState.covering ||
        scaleState == PhotoViewScaleState.originalSize;

    viewerHandler?.setZoomed(widget.key, isZoomed.value);
  }

  void onViewStateChanged(PhotoViewControllerValue viewState) {
    // print(viewState);
    viewerHandler?.setViewValue(widget.key, viewState);
  }

  void resetZoom() {
    scaleController.scaleState = PhotoViewScaleState.initial;
    viewerHandler?.setZoomed(widget.key, false);
  }

  void scrollZoomImage(double value) {
    final double upperLimit = min(8, (viewController.scale ?? 1) + (value / 200));
    // zoom on which image fits to container can be less than limit
    // therefore don't clump the value to lower limit if we are zooming in to avoid unnecessary zoom jumps
    final double lowerLimit = value > 0 ? upperLimit : max(0.75, upperLimit);

    // if zooming out and zoom is smaller than limit - reset to container size
    // TODO minimal scale to fit can be different from limit
    if (lowerLimit == 0.75 && value < 0) {
      scaleController.scaleState = PhotoViewScaleState.initial;
    } else {
      viewController.scale = lowerLimit;
    }
  }

  void doubleTapZoom() {
    if (!isLoaded.value) return;
    scaleController.scaleState = PhotoViewScaleState.covering;
  }

  Future<void> onManualRestart() async {
    if (stopReason.value?.isError == true && widget.onReloadItem != null) {
      widget.onReloadItem!();
      return;
    }
    if (stopReason.value == ViewerStopReason.memoryLimit) return;
    // Rebuild painting as well as loading controls when this item is revealed.
    setState(() => _ignoreTagsForLoad = true);
    widget.onReveal?.call();
    _loadRetries = 0;
    final int loadGeneration = ++_loadGeneration;
    if (blockPreloadState.isTooBig) {
      blockPreloadState = .ignore;
    }

    isStopped.value = false;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_isCurrentLoad(loadGeneration)) return;

      viewerHandler?.setStopped(widget.key, false);
    });

    startedAt.value = DateTime.now().millisecondsSinceEpoch;

    final bool shouldUpdate = switch (stopReason.value) {
      .error => true,
      _ => false,
    };
    bool shouldDoCaptchaCheck = false;
    try {
      if (shouldUpdate) {
        loadItemCancelToken = CancelToken();
        final CancelToken itemLoadCancelToken = loadItemCancelToken!;
        final updateRes = await tryToLoadAndUpdateItem(
          widget.booruItem,
          itemLoadCancelToken,
        );

        if (!_isCurrentLoad(loadGeneration) ||
            itemLoadCancelToken.isCancelled ||
            !identical(loadItemCancelToken, itemLoadCancelToken)) {
          return;
        }

        shouldDoCaptchaCheck = updateRes != true;

        if (updateRes != true && widget.booru.baseURL?.isNotEmpty == true) {
          await DioNetwork.get(
            widget.booru.baseURL ?? '',
            headers: await Tools.getFileCustomHeaders(
              widget.booru,
              item: widget.booruItem,
              checkForReferer: true,
            ),
            customInterceptor: (dio) => DioNetwork.captchaInterceptor(
              dio,
              customUserAgent: Tools.appUserAgent,
            ),
          );
          if (!_isCurrentLoad(loadGeneration)) return;
        }
      }

      await initViewer(
        true,
        withCaptchaCheck: shouldDoCaptchaCheck,
      );
    } catch (error) {
      if (_isCurrentLoad(loadGeneration)) _handleProviderError(error, loadGeneration);
    }
  }

  Future<void> onManualStop() async {
    stopLoading(reason: .user);
  }

  @override
  Widget build(BuildContext context) {
    if (!ContentPolicy.isItemAllowed(widget.booru, widget.booruItem)) return const SizedBox.shrink();
    return PreserveMediaAnimations(
      child: Material(
        // without this every text element will have broken styles on first frames
        color: Colors.transparent,
        child: Stack(
          alignment: Alignment.center,
          fit: StackFit.expand,
          children: [
            ListenableBuilder(
              listenable: Listenable.merge([isTilingProcessing, isDisplayReady, isViewed]),
              builder: (context, child) {
                return AnimatedOpacity(
                  duration: const Duration(milliseconds: 300),
                  opacity: (isDisplayReady.value && isProviderLoaded) ? 0 : 1,
                  child: ThumbnailHero.preview(
                    tag: 'imageHero${isViewed.value ? '' : '-ignore-'}${widget.booruItem.hashCode}',
                    // Keep the seed through the full-image fade and retries.
                    // Only the currently viewed item can retain this handle.
                    keepFlightImage: isViewed.value,
                    obscureFlightImage:
                        SettingsHandler.instance.blurImages ||
                        (widget.filterEvaluation.isBlurred && !_ignoreTagsForLoad),
                    child: child!,
                  ),
                );
              },
              child: Thumbnail(
                item: widget.booruItem,
                booru: widget.booru,
                filterEvaluation: widget.filterEvaluation,
                allowOfflineLocalMedia: widget.allowOfflineLocalMedia,
                allowOfflineThumbnailGeneration: widget.allowOfflineThumbnailGeneration,
                isStandalone: false,
                useHero: false,
              ),
            ),
            //
            ValueListenableBuilder(
              valueListenable: showLoading,
              builder: (context, showLoadingVal, child) {
                return AnimatedSwitcher(
                  duration: const Duration(milliseconds: 200),
                  child: showLoadingVal ? child : const SizedBox.shrink(),
                );
              },
              child: ListenableBuilder(
                listenable: Listenable.merge([
                  isTilingProcessing,
                  isLoaded,
                  isViewed,
                  isStopped,
                  isFromCache,
                  stopReason,
                  stopDetails,
                ]),
                builder: (context, _) {
                  return MediaLoading(
                    item: widget.booruItem,
                    hasProgress: true,
                    isFromCache: isFromCache.value,
                    isDone: isLoaded.value && isProviderLoaded,
                    isTooBig: blockPreloadState.isTooBig,
                    isStopped: isStopped.value,
                    stopReason: stopReason.value,
                    stopDetails: stopDetails.value,
                    isViewed: isViewed.value,
                    total: total,
                    received: received,
                    startedAt: startedAt,
                    onRestart: stopReason.value == ViewerStopReason.memoryLimit ? null : onManualRestart,
                    filterEvaluation: widget.filterEvaluation,
                    onFilterDetailsTap: widget.filterEvaluation.matches.isEmpty
                        ? null
                        : () => showTagFilterDetailsSheet(context, widget.filterEvaluation),
                    onStop: onManualStop,
                  );
                },
              ),
            ),
            //
            Listener(
              onPointerSignal: (pointerSignal) {
                if (!isProviderLoaded || !PlatformExt.isDesktop) {
                  return;
                }
                if (pointerSignal is PointerScrollEvent) {
                  scrollZoomImage(pointerSignal.scrollDelta.dy);
                }
              },
              child: ImageFiltered(
                enabled: widget.filterEvaluation.isBlurred && !_ignoreTagsForLoad,
                imageFilter: ImageFilter.blur(
                  sigmaX: 40,
                  sigmaY: 40,
                  tileMode: TileMode.decal,
                ),
                child: ListenableBuilder(
                  listenable: Listenable.merge([
                    isDisplayReady,
                    isTilingProcessing,
                    mainProvider,
                    isViewed,
                  ]),
                  builder: (context, _) {
                    final loadGeneration = _loadGeneration;
                    return AnimatedOpacity(
                      opacity: (SX.shitDevice.valueForBooru(widget.booru.name) || isDisplayReady.value) ? 1 : 0,
                      duration: Duration(
                        milliseconds: (SX.appMode.valueForBooru(widget.booru.name).isDesktop || isViewed.value)
                            ? 50
                            : 300,
                      ),
                      child: AnimatedSwitcher(
                        // Release replaced image/tile owners before a retry
                        // needs their memory, rather than retaining a fade.
                        key: ValueKey((
                          _hasAnimation ? isViewed.value : null,
                          mainProvider.value,
                          _regionSource,
                        )),
                        duration: Duration(
                          milliseconds: (SX.appMode.valueForBooru(widget.booru.name).isDesktop || isViewed.value)
                              ? 50
                              : 300,
                        ),
                        child: !isProviderLoaded
                            ? const SizedBox.shrink()
                            : ((isTiled && _regionSource != null)
                                  ? LayoutBuilder(
                                      builder: (context, constraints) => ClipRect(
                                        child: PhotoView.customChild(
                                          childSize: tiledSize,
                                          backgroundDecoration: const BoxDecoration(color: Colors.transparent),
                                          customSize: constraints.biggest,
                                          minScale: PhotoViewComputedScale.contained,
                                          maxScale: PhotoViewComputedScale.covered * 8,
                                          initialScale: PhotoViewComputedScale.contained,
                                          enableRotation: SX.allowRotation.valueForBooru(widget.booru.name),
                                          basePosition: Alignment.center,
                                          controller: viewController,
                                          scaleStateController: scaleController,
                                          child: RegionImageView(
                                            key: ObjectKey(_regionSource),
                                            source: _regionSource!,
                                            controller: viewController,
                                            viewport: constraints.biggest,
                                            isViewed: isViewed.value,
                                            onPreviewReady: () {
                                              if (_isCurrentLoad(loadGeneration)) isDisplayReady.value = true;
                                            },
                                            onCoverageChanged: (complete) {
                                              if (_isCurrentLoad(loadGeneration)) isDetailReady.value = complete;
                                            },
                                            onReady: () {
                                              if (!_isCurrentLoad(loadGeneration) || _regionSource == null) return;
                                              isLoaded.value = true;
                                              viewerHandler?.setLoaded(widget.key, true);
                                            },
                                            onError: (error) {
                                              if (!_isCurrentLoad(loadGeneration)) return;
                                              if (error is ImageMemoryException && error.isTransient) {
                                                // Region retries already exhausted their backoff.
                                                stopLoading(reason: .error, details: error.reason);
                                              } else {
                                                _handleProviderError(error, loadGeneration);
                                              }
                                            },
                                          ),
                                        ),
                                      ),
                                    )
                                  : PhotoView(
                                      imageProvider: mainProvider.value,
                                      gaplessPlayback: true,
                                      loadingBuilder: (context, event) {
                                        return const SizedBox.shrink();
                                      },
                                      errorBuilder: (_, error, _) {
                                        WidgetsBinding.instance.addPostFrameCallback((_) {
                                          if (_isCurrentLoad(loadGeneration)) {
                                            _handleProviderError(error, loadGeneration);
                                          }
                                        });
                                        return const SizedBox.shrink();
                                      },
                                      backgroundDecoration: const BoxDecoration(color: Colors.transparent),
                                      // to avoid flickering during hero transition
                                      // TODO will cause scaling issues on desktop, fix when we'll get back to it
                                      customSize: MediaQuery.sizeOf(context),
                                      // TODO FilterQuality.high somehow leads to a worse looking image on desktop
                                      filterQuality: FilterQuality.medium,
                                      minScale: PhotoViewComputedScale.contained,
                                      maxScale: PhotoViewComputedScale.covered * 8,
                                      initialScale: PhotoViewComputedScale.contained,
                                      enableRotation: SX.allowRotation.valueForBooru(widget.booru.name),
                                      basePosition: Alignment.center,
                                      controller: viewController,
                                      scaleStateController: scaleController,
                                    )),
                      ),
                    );
                  },
                ),
              ),
            ),
            ListenableBuilder(
              listenable: Listenable.merge([isDisplayReady, isDetailReady, isStopped, isViewed]),
              builder: (context, _) {
                if (!isTiled || !isViewed.value || !isDisplayReady.value || isDetailReady.value || isStopped.value) {
                  return const SizedBox.shrink();
                }
                // Keep existing pixels and gestures available while detail is
                // refined. A preview must never look like completed HD loading.
                return IgnorePointer(
                  child: Align(
                    alignment: Alignment.bottomCenter,
                    child: SafeArea(
                      minimum: const EdgeInsets.all(16),
                      child: Material(
                        color: Theme.of(context).colorScheme.surface.withValues(alpha: 0.9),
                        borderRadius: BorderRadius.circular(12),
                        child: Padding(
                          padding: const EdgeInsets.all(12),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
                              const SizedBox(width: 8),
                              Flexible(child: Text(context.loc.media.loading.rendering)),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}
