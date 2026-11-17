import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:photo_view/photo_view.dart';

import 'package:lolisnatcher/src/boorus/booru_type.dart';
import 'package:lolisnatcher/src/data/booru.dart';
import 'package:lolisnatcher/src/data/booru_item.dart';
import 'package:lolisnatcher/src/data/settings/all_settings.dart';
import 'package:lolisnatcher/src/data/settings/setting_key.dart';
import 'package:lolisnatcher/src/data/tag_filter.dart';
import 'package:lolisnatcher/src/data/tag_filter_evaluation.dart';
import 'package:lolisnatcher/src/handlers/settings_handler.dart';
import 'package:lolisnatcher/src/services/offline_media_resolver.dart';
import 'package:lolisnatcher/src/widgets/image/image_viewer.dart';

void main() {
  setUpAll(() {
    registerAllSettings();
    SettingsHandler.register().blurImages = false;
    SX.thumbnailCache.state.setValue(false, save: false);
    SX.loadingGif.state.setValue(false, save: false);
  });
  tearDownAll(SettingsHandler.unregister);

  for (final hideAsBlur in [false, true]) {
    testWidgets('Load anyway reveals loaded pixels with hideAsBlur=$hideAsBlur', (tester) async {
      late Uint8List bytes;
      await tester.runAsync(() async {
        final recorder = ui.PictureRecorder();
        ui.Canvas(recorder).drawColor(Colors.blue, ui.BlendMode.src);
        final picture = recorder.endRecording();
        final image = await picture.toImage(32, 32);
        bytes = (await image.toByteData(format: ui.ImageByteFormat.png))!.buffer.asUint8List();
        image.dispose();
        picture.dispose();
      });
      final provider = MemoryImage(bytes);
      final booru = Booru('Source', BooruType.Danbooru, '', 'https://source.example', '');
      BooruItem item(int id) => BooruItem(
        fileURL: 'https://source.example/$id.png',
        sampleURL: '',
        thumbnailURL: '',
        postURL: 'https://source.example/posts/$id',
        tagsList: const [],
      );
      final evaluation = TagFilterEvaluation(effectiveEffect: TagFilterEffect.blur, hideAsBlur: hideAsBlur);
      final key = GlobalKey<ImageViewerState>();
      var reveals = 0;
      Widget host(BooruItem item) => TranslationProvider(
        child: MaterialApp(
          home: _FixtureViewer(
            item,
            key: key,
            booru: booru,
            filterEvaluation: evaluation,
            provider: provider,
            onReveal: () => reveals++,
          ),
        ),
      );

      try {
        await tester.pumpWidget(host(item(1)));
        await tester.pump();
        expect(key.currentState!.isStopped.value, true);
        expect(key.currentState!.isLoaded.value, false);
        final loadAnyway = find.ancestor(
          of: find.text(key.currentContext!.loc.media.loading.loadAnyway).last,
          matching: find.byType(ElevatedButton),
        );
        expect(loadAnyway, findsOneWidget);
        await tester.tap(loadAnyway);
        for (var frame = 0; frame < 30 && !key.currentState!.isLoaded.value; frame++) {
          await tester.pump(const Duration(milliseconds: 16));
          await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
        }
        await tester.pump(const Duration(milliseconds: 350));

        expect(key.currentState!.isLoaded.value, true);
        expect(reveals, 1);
        expect(evaluation.isBlurred, true, reason: 'The reveal must not modify the filter result');
        final blurLayers = tester.widgetList<ImageFiltered>(
          find.ancestor(of: find.byType(PhotoView), matching: find.byType(ImageFiltered)),
        );
        expect(blurLayers, isNotEmpty);
        expect(blurLayers.every((layer) => !layer.enabled), true, reason: 'Loaded pixels must be revealed');

        await tester.pumpWidget(host(item(2)));
        await tester.pump();
        expect(key.currentState!.isStopped.value, true);
        expect(key.currentState!.isLoaded.value, false);
        expect(reveals, 1, reason: 'Revealing one post must not reveal another');
        expect(loadAnyway, findsOneWidget);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        PaintingBinding.instance.imageCache.clear();
        await tester.pump();
      }
    });
  }
}

// Replace only transport/encoding; keep the real viewer, loading controls,
// reveal state, decoded-image listeners and blur rendering.
class _FixtureViewer extends ImageViewer {
  const _FixtureViewer(
    super.booruItem, {
    required super.booru,
    required super.filterEvaluation,
    required super.onReveal,
    required this.provider,
    super.key,
  }) : super(isViewed: true, isStandalone: true);

  final ImageProvider provider;

  @override
  ImageViewerState createState() => _FixtureViewerState();
}

class _FixtureViewerState extends ImageViewerState {
  @override
  Future<ImageProvider?> getImageProvider({
    required int loadGeneration,
    bool withCaptchaCheck = false,
    OfflineMediaResolution? savedFallback,
    bool networkOnly = false,
  }) async => (widget as _FixtureViewer).provider;
}
