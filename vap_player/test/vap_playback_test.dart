import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_vap_player/flutter_vap_player.dart';
import 'package:vap_player_platform_interface/vap_player_platform_interface.dart';

import 'vap_metadata_test.dart' show legacyVideoFixture;
import 'vap_player_test.dart' show FakeVapPlayerPlatform, vapcFixture;

void main() {
  late Directory directory;
  late _PlaybackPlatform platform;
  late File animated;

  File fixture(
    String name, {
    int frames = 6,
    bool valid = true,
    bool mix = false,
  }) {
    final width = mix ? 4 : 2;
    final bytes = vapcFixture(
      jsonEncode({
        'info': {
          'v': 2,
          'f': frames,
          'w': width,
          'h': 2,
          'videoW': mix ? 12 : 4,
          'videoH': 2,
          'fps': frames == 1 ? 24.5 : 25,
          'isVapx': mix ? 1 : 0,
          'rgbFrame': [0, 0, width, 2],
          if (valid) 'aFrame': [width, 0, width, 2],
        },
        if (mix) ...{
          'src': [
            {'srcId': '1', 'srcTag': 'photo', 'srcType': 'img', 'w': 2, 'h': 2},
            {'srcId': '2', 'srcTag': 'name', 'srcType': 'txt', 'w': 2, 'h': 2},
          ],
          'frame': [
            {
              'i': 0,
              'obj': [
                {
                  'srcId': '1',
                  'z': 0,
                  'frame': [0, 0, 2, 2],
                  'mFrame': [8, 0, 2, 2],
                  'mt': 0,
                },
                {
                  'srcId': '2',
                  'z': 1,
                  'frame': [2, 0, 2, 2],
                  'mFrame': [10, 0, 2, 2],
                  'mt': 0,
                },
              ],
            },
          ],
        },
      }),
    );
    return File('${directory.path}/$name.mp4')
      ..writeAsBytesSync([..._ftyp, ...bytes.skip(12)]);
  }

  setUp(() {
    directory = Directory.systemTemp.createTempSync('vap_playback');
    final previousPlatform = VapPlayerPlatform.instance;
    platform = _PlaybackPlatform();
    VapPlayerPlatform.instance = platform;
    animated = fixture('animated');
    addTearDown(() async {
      await Future.wait(
        platform.eventControllers.values.map(
          (controller) => controller.close(),
        ),
      );
      VapPlayerPlatform.instance = previousPlatform;
      directory.deleteSync(recursive: true);
    });
  });

  test('file returns the original non-nullable File', () {
    final File source = VapPlayback.file(animated).file;
    expect(source, same(animated));
  });

  test('file rejects asset and network sources', () {
    const asset = VapPlayback.asset('clip.mp4');
    final network = VapPlayback.network(
      Uri.parse('https://example.com/clip.mp4'),
    );
    expect(() => asset.file, throwsStateError);
    expect(() => network.file, throwsStateError);
  });

  Future<void> mount(
    WidgetTester tester,
    File file,
    List<Object> callbacks, {
    Key? key,
    BoxFit fit = BoxFit.contain,
    double width = 100,
    bool legacy = false,
    bool loop = false,
    bool muted = false,
    VapResourceDelegate? resources,
    VoidCallback? onCompleted,
  }) => tester.pumpWidget(
    Center(
      child: SizedBox(
        width: width,
        height: 80,
        child: VapPlayback.file(
          file,
          key: key,
          fit: fit,
          allowLegacyVap: legacy,
          loop: loop,
          muted: muted,
          resources: resources,
          onReady: callbacks.add,
          onCompleted: () {
            onCompleted?.call();
            callbacks.add('completed');
          },
          onError: callbacks.add,
        ),
      ),
    ),
  );

  testWidgets('equal file path, callbacks, fit and size keep the active run', (
    tester,
  ) async {
    final original = <Object>[];
    final current = <Object>[];
    await mount(tester, animated, original);
    await _until(tester, () => platform.played.length == 1);
    final id = platform.played.single;
    final renderer = find.byType(_Renderer);
    await _until(tester, () => renderer.evaluate().isNotEmpty);
    final initialState = tester.state(renderer);

    await mount(
      tester,
      File(animated.path),
      current,
      fit: BoxFit.fill,
      width: 200,
    );
    expect(platform.lastViewOptions?.scaleType, VapScaleType.fitXY);
    expect(tester.getSize(renderer), const Size(200, 80));
    expect(tester.state(renderer), same(initialState));

    platform.sendEvent(id, const VapStartedEvent());
    platform.sendEvent(id, const VapFrameEvent(1));
    await _until(tester, () => current.isNotEmpty);
    expect(original, isEmpty);
    expect(current.single, isA<VapPlaybackInfo>());
    expect(platform.played, [id]);

    await mount(tester, animated, original, key: const ValueKey(2));
    await _until(tester, () => platform.played.length == 2);
    expect(platform.disposedPlayers, contains(id));
  });

  for (final frameFirst in [false, true]) {
    testWidgets(
      'waits for start and visible-frame evidence, frame first $frameFirst',
      (tester) async {
        final callbacks = <Object>[];
        await mount(tester, animated, callbacks);
        await _until(tester, () => platform.played.isNotEmpty);
        final id = platform.played.single;
        const start = VapStartedEvent();
        const frame = VapFrameEvent(1);
        platform.sendEvent(id, frameFirst ? frame : start);
        await tester.pump();
        await tester.pump();
        expect(callbacks, isEmpty);
        platform.sendEvent(id, frameFirst ? start : frame);
        await _until(tester, () => callbacks.isNotEmpty);
        final ready = callbacks.single as VapPlaybackInfo;
        expect(ready.size, const Size(2, 2));
        expect(ready.duration, const Duration(milliseconds: 240));

        platform.sendEvent(id, const VapFrameEvent(5));
        platform.sendEvent(id, const VapCompletedEvent());
        platform.sendEvent(id, const VapCompletedEvent());
        await _until(tester, () => callbacks.length >= 2);
        await tester.pump();
        expect(callbacks, [ready, 'completed']);
      },
      variant: const TargetPlatformVariant({TargetPlatform.iOS}),
    );
  }

  testWidgets('reveals after the missing-frame deadline once started', (
    tester,
  ) async {
    final callbacks = <Object>[];
    await mount(tester, animated, callbacks);
    await _until(tester, () => platform.played.isNotEmpty);
    platform.sendEvent(platform.played.single, const VapStartedEvent());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 499));
    expect(callbacks, isEmpty);
    await tester.pump(const Duration(milliseconds: 1));
    await _until(tester, () => callbacks.isNotEmpty);
    platform.sendEvent(platform.played.single, const VapFrameEvent(2));
    await tester.pump();
    await tester.pump();
    expect(callbacks.single, isA<VapPlaybackInfo>());
  });

  testWidgets('gives a ready short native clip a paint before completion', (
    tester,
  ) async {
    final callbacks = <Object>[];
    var paints = 0;
    int? paintsAtCompletion;
    platform.renderer = CustomPaint(
      painter: _PaintMarker(() => paints++),
      child: const SizedBox.expand(),
    );
    await mount(
      tester,
      animated,
      callbacks,
      onCompleted: () => paintsAtCompletion = paints,
    );
    await _until(tester, () => platform.played.isNotEmpty);
    await tester.pump();
    expect(paints, 0);

    final id = platform.played.single;
    platform.sendEvent(id, const VapStartedEvent());
    platform.sendEvent(id, const VapFrameEvent(5));
    platform.sendEvent(id, const VapCompletedEvent());
    await _until(tester, () => callbacks.length >= 2);
    expect(callbacks, [isA<VapPlaybackInfo>(), 'completed']);
    expect(paintsAtCompletion, greaterThan(0));
  });

  testWidgets('can complete without readiness evidence', (tester) async {
    final callbacks = <Object>[];
    await mount(tester, animated, callbacks);
    await _until(tester, () => platform.played.isNotEmpty);
    final id = platform.played.single;
    platform.sendEvent(id, const VapCompletedEvent());
    await _until(tester, () => callbacks.isNotEmpty);
    platform.sendEvent(id, const VapStartedEvent());
    platform.sendEvent(id, const VapFrameEvent(2));
    await tester.pump(const Duration(milliseconds: 500));
    expect(callbacks, ['completed']);
  });

  testWidgets(
    'preflight rejects plain MP4, unless legacy playback is requested',
    (tester) async {
      final plain = File('${directory.path}/plain.mp4')
        ..writeAsBytesSync(legacyVideoFixture(4, 2, samples: 2));
      final callbacks = <Object>[];
      await mount(tester, plain, callbacks);
      await _until(tester, () => callbacks.isNotEmpty);
      expect(_failure(callbacks).kind, VapErrorKind.unsupported);
      expect(platform.calls, isNot(contains('create')));
      callbacks.clear();

      await mount(tester, plain, callbacks, legacy: true);
      await _until(tester, () => platform.played.isNotEmpty);
      expect(callbacks, isEmpty);
    },
  );

  test(
    'imperative controller leaves legacy stills on native without opt-in',
    () async {
      final file = File('${directory.path}/one-sample.mp4')
        ..writeAsBytesSync(legacyVideoFixture(4, 2, samples: 1));
      final controller = VapPlayerController.file(file);
      addTearDown(controller.dispose);

      await controller.initialize();
      expect(controller.playerId, isNot(kUninitializedPlayerId));
      expect(platform.calls, contains('create'));
      expect(platform.calls, isNot(contains('decodePackedFrame')));
    },
  );

  testWidgets('shows a legacy still before delivering completion', (
    tester,
  ) async {
    final file = File('${directory.path}/one-sample.mp4')
      ..writeAsBytesSync(legacyVideoFixture(4, 2, samples: 1));
    platform.decode = (_) async => base64Decode(_packedMix);
    final events = <Object>[];
    await mount(tester, file, events, legacy: true);
    await _until(tester, () => events.isNotEmpty);

    expect(
      events.single,
      isA<VapPlaybackInfo>().having(
        (info) => info.duration,
        'duration',
        const Duration(milliseconds: 40),
      ),
    );
    expect(_stillImage(tester), isNotNull);
    expect(tester.widget<Opacity>(find.byType(Opacity)).opacity, 1);
    expect(platform.calls, ['decodePackedFrame']);
    await tester.pump(const Duration(milliseconds: 40));
    expect(events.last, 'completed');
  });

  testWidgets('loading and failure placeholders stay finite on either axis', (
    tester,
  ) async {
    final file = File('${directory.path}/plain.mp4')
      ..writeAsBytesSync(legacyVideoFixture(4, 2, samples: 2));
    for (final horizontal in [true, false]) {
      final events = <Object>[];
      final playback = VapPlayback.file(
        file,
        key: ValueKey(horizontal),
        onError: events.add,
      );
      await tester.pumpWidget(
        Center(
          child: horizontal
              ? SizedBox(
                  height: 80,
                  child: IntrinsicWidth(
                    child: Row(
                      textDirection: TextDirection.ltr,
                      children: [playback],
                    ),
                  ),
                )
              : SizedBox(
                  width: 80,
                  child: IntrinsicHeight(child: Column(children: [playback])),
                ),
        ),
      );
      expect(tester.takeException(), isNull);
      await _until(tester, () => events.isNotEmpty);
      expect(tester.takeException(), isNull);
      final size = tester.getSize(find.byType(VapPlayback));
      expect(size, horizontal ? const Size(0, 80) : const Size(80, 0));
    }
  });

  testWidgets('legacy opt-in still rejects MP4 with no video track', (
    tester,
  ) async {
    final file = File('${directory.path}/header-only.mp4')
      ..writeAsBytesSync(_ftyp);
    final callbacks = <Object>[];
    await mount(tester, file, callbacks, legacy: true);
    await _until(tester, () => callbacks.isNotEmpty);
    expect(_failure(callbacks).kind, VapErrorKind.unsupported);
    expect(platform.calls, isNot(contains('create')));
  });

  testWidgets('preflight rejects an unsupported platform', (tester) async {
    final callbacks = <Object>[];
    await mount(tester, animated, callbacks);
    await _until(tester, () => callbacks.isNotEmpty);
    expect(_failure(callbacks).kind, VapErrorKind.unsupported);
    expect(platform.calls, isNot(contains('create')));
  }, variant: const TargetPlatformVariant({TargetPlatform.macOS}));

  testWidgets('malformed still reports decode error without native creation', (
    tester,
  ) async {
    final callbacks = <Object>[];
    await mount(
      tester,
      fixture('malformed', frames: 1, valid: false),
      callbacks,
    );
    await _until(tester, () => callbacks.isNotEmpty);
    expect(_failure(callbacks).kind, VapErrorKind.decode);
    expect(platform.calls, isNot(contains('create')));
  });

  testWidgets('still paints and honors the fractional authored interval', (
    tester,
  ) async {
    final callbacks = <Object>[];
    await mount(tester, fixture('still', frames: 1), callbacks);
    await _until(tester, () => callbacks.isNotEmpty);
    final ready = callbacks.single as VapPlaybackInfo;
    expect(ready.duration, const Duration(microseconds: 40817));
    expect(
      find.byWidgetPredicate(
        (widget) => widget is RawImage && widget.image != null,
      ),
      findsOneWidget,
    );

    await tester.pump(const Duration(microseconds: 40816));
    expect(callbacks, [ready]);
    await tester.pump(const Duration(microseconds: 1));
    await _until(tester, () => callbacks.length >= 2);
    expect(callbacks, [ready, 'completed']);
    expect(
      platform.calls.where((call) => call == 'decodePackedFrame'),
      hasLength(1),
    );
    expect(platform.calls, isNot(contains('create')));
  });

  testWidgets('VAPX still resolves slots once across equal parent rebuilds', (
    tester,
  ) async {
    final file = fixture('mix-still', frames: 1, mix: true);
    platform.decode = (_) async => base64Decode(_packedMix);
    final events = <Object>[];
    final slots = <String>[];
    final delegate = VapResourceDelegate(
      resolveImage: (slot) async {
        slots.add(slot.tag);
        return base64Decode(_red);
      },
      resolveTextImage: (slot) async {
        slots.add(slot.tag);
        return base64Decode(_green);
      },
      resolveText: (_) async =>
          fail('The styled text resolver takes precedence'),
    );
    await mount(tester, file, events, resources: delegate, loop: true);
    await _until(tester, () => events.isNotEmpty);
    final image = _stillImage(tester)!;

    for (final width in [90.0, 110.0, 130.0]) {
      await mount(
        tester,
        file,
        events,
        resources: delegate,
        loop: true,
        width: width,
      );
    }
    expect(slots, unorderedEquals(['photo', 'name']));
    expect(_stillImage(tester), same(image));
    expect(await _pixel(tester, image, 0, 0), [255, 0, 0, 255]);
    expect(await _pixel(tester, image, 1, 0), [128, 0, 127, 255]);
    expect(await _pixel(tester, image, 0, 1), [0, 0, 0, 0]);
    expect(await _pixel(tester, image, 2, 0), [0, 255, 0, 255]);

    final replacement = VapResourceDelegate(
      resolveImage: (_) async => base64Decode(_green),
      resolveText: (slot) async {
        slots.add(slot.tag);
        return 'A';
      },
    );
    await mount(tester, file, events, resources: replacement, loop: true);
    await _until(tester, () => !identical(_stillImage(tester), image));
    expect(await _pixel(tester, _stillImage(tester)!, 0, 0), [0, 255, 0, 255]);
    expect(slots, unorderedEquals(['photo', 'name', 'name']));
    expect(events.single, isA<VapPlaybackInfo>());
    expect(image.debugDisposed, isTrue);
    expect(platform.calls, ['decodePackedFrame']);
  });

  testWidgets('VAPX still takes the latest delegate and clears missing slots', (
    tester,
  ) async {
    final file = fixture('latest-slots', frames: 1, mix: true);
    platform.decode = (_) async => base64Decode(_packedMix);
    final events = <Object>[];
    final lateImage = Completer<Uint8List?>();
    var obsoleteRequested = false;
    final obsolete = _EqualResourceDelegate(
      resolveImage: (_) {
        obsoleteRequested = true;
        return lateImage.future;
      },
    );
    await mount(tester, file, events, resources: obsolete, loop: true);
    await _until(tester, () => obsoleteRequested);
    final latest = _EqualResourceDelegate(
      resolveImage: (_) async => base64Decode(_green),
    );
    await mount(tester, file, events, resources: latest, loop: true);
    await _until(tester, () => events.isNotEmpty);
    final image = _stillImage(tester)!;
    expect(await _pixel(tester, image, 0, 0), [0, 255, 0, 255]);

    lateImage.complete(base64Decode(_red));
    await tester.pump();
    expect(_stillImage(tester), same(image));
    await mount(
      tester,
      file,
      events,
      resources: const VapResourceDelegate(),
      loop: true,
    );
    await _until(tester, () => !identical(_stillImage(tester), image));
    expect(await _pixel(tester, _stillImage(tester)!, 0, 0), [0, 0, 255, 255]);
    expect(events.single, isA<VapPlaybackInfo>());
    expect(platform.calls, ['decodePackedFrame']);
  });

  testWidgets('disposing a VAPX still releases pending composition images', (
    tester,
  ) async {
    final file = fixture('disposed-slots', frames: 1, mix: true);
    platform.decode = (_) async => base64Decode(_packedMix);
    final events = <Object>[];
    final lateImage = Completer<Uint8List?>();
    final images = <ui.Image>[];
    final onCreate = ui.Image.onCreate;
    ui.Image.onCreate = (image) {
      onCreate?.call(image);
      images.add(image);
    };
    addTearDown(() => ui.Image.onCreate = onCreate);
    final delegate = VapResourceDelegate(
      resolveImage: (_) => lateImage.future,
      resolveTextImage: (_) async => base64Decode(_green),
    );
    await mount(tester, file, events, resources: delegate, loop: true);
    bool hasTextBitmap() => images.any((image) => image.width == 1);
    await _until(tester, hasTextBitmap);
    await tester.pumpWidget(const SizedBox());
    await _until(tester, () => images.every((image) => image.debugDisposed));
    lateImage.complete(base64Decode(_red));
    await tester.pump();
    expect(events, isEmpty);
    expect(images.every((image) => image.debugDisposed), isTrue);
  });

  testWidgets('failed and pending slot refreshes keep the still deadline', (
    tester,
  ) async {
    final file = fixture('slots-deadline', frames: 1, mix: true);
    platform.decode = (_) async => base64Decode(_packedMix);
    final events = <Object>[];
    final initial = VapResourceDelegate(
      resolveImage: (_) async => base64Decode(_red),
    );
    await mount(tester, file, events, resources: initial);
    await _until(tester, () => events.isNotEmpty);
    final ready = events.single as VapPlaybackInfo;
    final image = _stillImage(tester)!;
    await tester.pump(const Duration(milliseconds: 30));
    final failing = VapResourceDelegate(
      resolveImage: (_) async => throw StateError('unavailable image'),
    );
    await mount(tester, file, events, resources: failing);
    await _until(tester, () => !identical(_stillImage(tester), image));
    expect(await _pixel(tester, _stillImage(tester)!, 0, 0), [0, 0, 255, 255]);

    await tester.pump(const Duration(microseconds: 10816));
    final pending = Completer<Uint8List?>();
    var refreshing = false;
    final pendingDelegate = VapResourceDelegate(
      resolveImage: (_) {
        refreshing = true;
        return pending.future;
      },
    );
    await mount(tester, file, events, resources: pendingDelegate);
    await _until(tester, () => refreshing);
    expect(events, [ready]);
    await tester.pump(const Duration(microseconds: 1));
    await _until(tester, () => events.length >= 2);
    pending.complete(base64Decode(_green));
    await tester.pump();
    expect(events, [ready, 'completed']);
    expect(_stillImage(tester), isNull);
    expect(platform.calls, ['decodePackedFrame']);
  });

  testWidgets('native VAPX keeps its snapshot until playback starts again', (
    tester,
  ) async {
    final file = fixture('native-mix', mix: true);
    final events = <Object>[];
    const name = VapResource(id: '2', type: VapResourceType.text, tag: 'name');
    const photo = VapResource(
      id: '1',
      type: VapResourceType.image,
      tag: 'photo',
    );
    final pending = Completer<Uint8List?>();
    final first = VapResourceDelegate(
      resolveText: (resource) async {
        expect(resource.width, 2);
        expect(resource.height, 2);
        return 'Mina';
      },
      resolveImage: (_) => pending.future,
    );
    final changed = VapResourceDelegate(resolveText: (_) async => 'Jules');
    final snapshots = <VapResourceDelegate>[];
    platform.onPlay = (id) async =>
        snapshots.add(platform.resourceDelegates[id]!);
    await mount(tester, file, events, resources: first);
    await _until(tester, () => snapshots.length == 1);
    final original = snapshots.single;
    final resolving = original.resolveImage!(photo);
    await mount(tester, file, events, resources: changed);
    expect(snapshots, [original]);
    expect(await original.resolveText!(name), 'Mina');

    await mount(tester, file, events, resources: changed, loop: true);
    await _until(tester, () => snapshots.length == 2);
    expect(await resolving, isNull);
    expect(await original.resolveText!(name), isNull);
    expect(await snapshots.last.resolveText!(name), 'Jules');
    pending.complete(base64Decode(_red));
    await tester.pumpWidget(const SizedBox());
    await _until(tester, () => platform.disposedPlayers.length == 2);
    expect(platform.resourceDelegates.values, everyElement(isNull));
  });

  testWidgets('iOS VAPX reads new or empty delegates on automatic repeats', (
    tester,
  ) async {
    final file = fixture('repeating-native-mix', mix: true);
    final events = <Object>[];
    const name = VapResource(id: '2', type: VapResourceType.text, tag: 'name');
    const photo = VapResource(
      id: '1',
      type: VapResourceType.image,
      tag: 'photo',
    );
    final pending = Completer<Uint8List?>();
    final first = VapResourceDelegate(
      resolveText: (_) async => 'Mina',
      resolveImage: (_) => pending.future,
    );
    final latest = VapResourceDelegate(resolveText: (_) async => 'Jules');

    await mount(tester, file, events, loop: true);
    await _until(tester, () => platform.played.length == 1);
    final id = platform.played.single;
    final resolver = platform.resourceDelegates[id]!;
    await mount(tester, file, events, resources: first, loop: true);
    expect(await resolver.resolveText!(name), 'Mina');
    final resolving = resolver.resolveImage!(photo);
    await mount(tester, file, events, loop: true);
    expect(await resolver.resolveText!(name), 'Mina');

    Future<void> configReady() async {
      platform.sendEvent(
        id,
        const VapConfigReadyEvent(
          width: 4,
          height: 2,
          videoWidth: 12,
          videoHeight: 2,
          frameCount: 6,
          fps: 25,
          isMix: true,
        ),
      );
      await tester.pump();
    }

    await configReady();
    expect(await resolving, isNull);
    pending.completeError(StateError('late native image'));
    expect(await resolver.resolveText!(name), isNull);
    await mount(tester, file, events, resources: latest, loop: true);
    expect(await resolver.resolveText!(name), isNull);

    await configReady();
    expect(await resolver.resolveText!(name), 'Jules');
    expect(platform.played, [id]);
    expect(platform.disposedPlayers, isEmpty);
  }, variant: const TargetPlatformVariant({TargetPlatform.iOS}));

  for (final stream in [false, true]) {
    testWidgets('reports a platform failure once, from stream $stream', (
      tester,
    ) async {
      final callbacks = <Object>[];
      final error = StateError('native player failed');
      final stack = StackTrace.current;
      if (!stream) platform.onPlay = (_) => Future.error(error, stack);
      await mount(tester, animated, callbacks);
      await _until(tester, () => platform.played.isNotEmpty);
      final id = platform.played.single;
      if (stream) platform.sendError(id, error, stack);
      await _until(tester, () => callbacks.isNotEmpty);
      platform.sendEvent(id, const VapCompletedEvent());
      await tester.pump();
      final failure = _failure(callbacks);
      expect(failure.kind, VapErrorKind.platform);
      expect(failure.cause, same(error));
      expect(failure.stackTrace.toString(), stack.toString());
    });
  }

  for (final succeeds in [false, true]) {
    testWidgets(
      'replacement invalidates pending still decode, succeeds $succeeds',
      (tester) async {
        final decoding = Completer<Uint8List>();
        platform.decode = (_) => decoding.future;
        final obsolete = <Object>[];
        final latest = <Object>[];
        await mount(tester, fixture('still', frames: 1), obsolete);
        await _until(
          tester,
          () => platform.calls.contains('decodePackedFrame'),
        );
        await mount(tester, animated, latest);
        await _until(tester, () => platform.played.isNotEmpty);
        if (succeeds) {
          decoding.complete(
            await FakeVapPlayerPlatform().decodePackedFrame(animated.path),
          );
        } else {
          decoding.completeError(StateError('obsolete'));
        }
        platform.sendEvent(platform.played.single, const VapCompletedEvent());
        await _until(tester, () => latest.isNotEmpty);
        expect(obsolete, isEmpty);
        expect(latest, ['completed']);
      },
    );

    testWidgets(
      'replacement invalidates pending source inspection, succeeds $succeeds',
      (tester) async {
        final opening = Completer<RandomAccessFile>();
        final obsolete = <Object>[];
        final latest = <Object>[];
        final delayedFile = _DelayedFile(animated.path, opening.future);
        await mount(tester, delayedFile, obsolete);
        await _until(tester, () => delayedFile.opened);
        await mount(tester, fixture('replacement'), latest);
        await _until(tester, () => platform.played.isNotEmpty);
        if (succeeds) {
          final input = _TrackedInput(animated.openSync());
          opening.complete(input);
          await _until(tester, () => input.closed);
        } else {
          opening.completeError(StateError('obsolete file open'));
        }
        platform.sendEvent(platform.played.single, const VapCompletedEvent());
        await _until(tester, () => latest.isNotEmpty);
        expect(obsolete, isEmpty);
        expect(latest, ['completed']);
        expect(platform.played, [1]);
        expect(platform.calls.where((call) => call == 'create'), hasLength(1));
      },
    );
  }

  testWidgets('replacement releases the obsolete late native handle', (
    tester,
  ) async {
    final pending = Completer<void>();
    platform.onCreate = (id) => id == 1 ? pending.future : Future.value();
    final obsolete = <Object>[];
    final latest = <Object>[];
    await mount(tester, animated, obsolete);
    await _until(tester, () => platform.calls.contains('create'));
    await mount(tester, fixture('replacement'), latest);
    await _until(tester, () => platform.played.isNotEmpty);
    pending.complete();
    await _until(tester, () => platform.disposedPlayers.isNotEmpty);
    expect(platform.disposedPlayers, [1]);
    expect(platform.played, [2]);
    platform.sendEvent(2, const VapCompletedEvent());
    await _until(tester, () => latest.isNotEmpty);
    expect(obsolete, isEmpty);
    expect(latest, ['completed']);
  });

  testWidgets('disposal releases a handle created after unmount', (
    tester,
  ) async {
    final pending = Completer<void>();
    platform.onCreate = (_) => pending.future;
    final callbacks = <Object>[];
    await mount(tester, animated, callbacks);
    await _until(tester, () => platform.calls.contains('create'));
    await tester.pumpWidget(const SizedBox());
    pending.complete();
    await _until(tester, () => platform.disposedPlayers.isNotEmpty);
    expect(platform.disposedPlayers, [1]);
    expect(platform.played, isEmpty);
    expect(callbacks, isEmpty);
  });

  testWidgets('source replacement drops events and errors from pending play', (
    tester,
  ) async {
    final pending = Completer<void>();
    platform.onPlay = (id) => id == 1 ? pending.future : Future.value();
    final obsolete = <Object>[];
    final latest = <Object>[];
    await mount(tester, animated, obsolete);
    await _until(tester, () => platform.played.isNotEmpty);
    platform.sendEvent(1, const VapStartedEvent());
    platform.sendEvent(1, const VapFrameEvent(1));
    await mount(tester, fixture('replacement'), latest);
    await _until(tester, () => platform.played.length == 2);
    pending.completeError(StateError('obsolete'));
    platform.sendEvent(1, const VapCompletedEvent());
    platform.sendEvent(2, const VapCompletedEvent());
    await _until(tester, () => latest.isNotEmpty);
    expect(platform.disposedPlayers, contains(1));
    expect(obsolete, isEmpty);
    expect(latest, ['completed']);
  });
  group('Loop changes and recovery', () {
    Future<void> ready(WidgetTester tester, int id, List<Object> events) async {
      platform.sendEvent(id, const VapStartedEvent());
      platform.sendEvent(id, const VapFrameEvent(1));
      await _until(tester, () => events.isNotEmpty);
      expect(events.single, isA<VapPlaybackInfo>());
    }

    Future<void> unmountNative(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox());
      await _until(
        tester,
        () => platform.disposedPlayers.toSet().containsAll(
          platform.eventControllers.keys,
        ),
      );
    }

    void obsoleteEvents(int id) {
      platform.sendEvent(id, const VapFrameEvent(5));
      platform.sendEvent(id, const VapCompletedEvent());
      platform.sendEvent(id, const VapDestroyedEvent());
      platform.sendEvent(
        id,
        const VapErrorEvent(code: 42, message: 'obsolete'),
      );
    }

    testWidgets(
      'a still holds, then uses a fresh authored interval and replays',
      (tester) async {
        final still = fixture('looping-still', frames: 1);
        final events = <Object>[];
        await mount(tester, still, events, loop: true);
        await _until(tester, () => events.isNotEmpty);
        final readyInfo = events.single;
        final image = find.byWidgetPredicate(
          (widget) => widget is RawImage && widget.image != null,
        );
        await tester.pump(const Duration(milliseconds: 500));
        expect(events, [readyInfo]);
        expect(image, findsOneWidget);

        await mount(tester, still, events);
        await tester.pump(const Duration(microseconds: 40816));
        expect(events, [readyInfo]);
        expect(image, findsOneWidget);
        await tester.pump(const Duration(microseconds: 1));
        await _until(tester, () => events.length >= 2);
        expect(events, [readyInfo, 'completed']);
        expect(image, findsNothing);
        expect(
          platform.calls.where((call) => call == 'decodePackedFrame'),
          hasLength(1),
        );

        final replay = <Object>[];
        await mount(tester, still, replay, loop: true);
        await _until(tester, () => replay.isNotEmpty);
        await tester.pump(const Duration(milliseconds: 500));
        expect(replay.single, isA<VapPlaybackInfo>());
        expect(image, findsOneWidget);
      },
    );

    testWidgets('uses the latest loop flag when native creation is pending', (
      tester,
    ) async {
      final pending = Completer<void>();
      platform.onCreate = (_) => pending.future;
      final events = <Object>[];
      await mount(tester, animated, events);
      await _until(tester, () => platform.calls.contains('create'));
      await mount(tester, animated, events, loop: true);
      pending.complete();
      await _until(tester, () => platform.played.isNotEmpty);
      expect(platform.lastPlayOptions?.repeatCount, -1);
      expect(platform.played, [1]);
      await ready(tester, 1, events);
      platform.sendEvent(1, const VapFrameEvent(5));
      await tester.pump();
      expect(events, hasLength(1));
      await unmountNative(tester);
    });

    testWidgets(
      'muting replaces the run and applies mute from the first play',
      (tester) async {
        final events = <Object>[];
        await mount(tester, animated, events);
        await _until(tester, () => platform.played.isNotEmpty);
        expect(platform.lastPlayOptions?.mute, false);
        await ready(tester, 1, events);

        final replacement = <Object>[];
        await mount(tester, animated, replacement, muted: true);
        await _until(tester, () => platform.played.length == 2);
        expect(platform.lastPlayOptions?.mute, true);
        obsoleteEvents(1);
        await ready(tester, 2, replacement);
        expect(events, hasLength(1));
      },
    );

    testWidgets('enabling loop after native success starts a new ready run', (
      tester,
    ) async {
      final events = <Object>[];
      await mount(tester, animated, events);
      await _until(tester, () => platform.played.isNotEmpty);
      await ready(tester, 1, events);
      platform.sendEvent(1, const VapCompletedEvent());
      await _until(tester, () => events.length == 2);
      expect(events.last, 'completed');

      final replay = <Object>[];
      await mount(tester, animated, replay, loop: true);
      await _until(tester, () => platform.played.length == 2);
      expect(platform.lastPlayOptions?.repeatCount, -1);
      obsoleteEvents(1);
      await ready(tester, platform.played.last, replay);
      expect(events, hasLength(2));
      await unmountNative(tester);
    });

    testWidgets('updates Android repeat in place and completes once', (
      tester,
    ) async {
      final events = <Object>[];
      await mount(tester, animated, events, loop: true);
      await _until(tester, () => platform.played.isNotEmpty);
      await ready(tester, 1, events);
      platform.sendEvent(1, const VapFrameEvent(5));
      await tester.pump();
      expect(events, hasLength(1));

      await mount(tester, animated, events);
      await _until(tester, () => platform.lastRepeatCount == 0);
      expect(platform.played, [1]);
      expect(events, hasLength(1));
      platform.sendEvent(1, const VapFrameEvent(5));
      await tester.pump();
      await tester.pump();
      expect(events, hasLength(1));
      platform.sendEvent(1, const VapCompletedEvent());
      await _until(tester, () => events.length >= 2);
      expect(events, [isA<VapPlaybackInfo>(), 'completed']);
      await unmountNative(tester);
    });

    testWidgets('Android loop-on isolates a pending one-shot stop', (
      tester,
    ) async {
      final events = <Object>[];
      await mount(tester, animated, events);
      await _until(tester, () => platform.played.isNotEmpty);
      await ready(tester, 1, events);

      await mount(tester, animated, events, loop: true);
      await _until(tester, () => platform.played.length == 2);
      await mount(tester, animated, events);
      await _until(tester, () => platform.lastRepeatCount == 0);

      obsoleteEvents(1);
      platform.sendEvent(2, const VapStartedEvent());
      platform.sendEvent(2, const VapFrameEvent(5));
      await tester.pump();
      await tester.pump();
      expect(events, [isA<VapPlaybackInfo>()]);

      platform.sendEvent(2, const VapCompletedEvent());
      await _until(tester, () => events.length == 2);
      expect(events, [isA<VapPlaybackInfo>(), 'completed']);
      expect(platform.played, [1, 2]);
      await unmountNative(tester);
    });

    testWidgets('a failed Android repeat update ends the active run once', (
      tester,
    ) async {
      final events = <Object>[];
      final error = StateError('repeat update failed');
      await mount(tester, animated, events, loop: true);
      await _until(tester, () => platform.played.isNotEmpty);
      await ready(tester, 1, events);

      platform.onSetRepeatCount = () => Future.error(error);
      await mount(tester, animated, events);
      await _until(tester, () => events.length >= 2);
      obsoleteEvents(1);
      await tester.pump();
      expect(events, hasLength(2));
      await unmountNative(tester);
      final failure = events.last as VapPlaybackFailure;
      expect(failure.cause, same(error));
      expect(failure.kind, VapErrorKind.platform);
      await mount(tester, animated, events, loop: true);
      await tester.pump();
      expect(platform.played, [1]);
    });

    testWidgets('iOS repeat restart rejects events queued by the old stop', (
      tester,
    ) async {
      final events = <Object>[];
      await mount(tester, animated, events, loop: true);
      await _until(tester, () => platform.played.isNotEmpty);
      await ready(tester, 1, events);
      await mount(tester, animated, events);
      await _until(tester, () => platform.played.length == 2);
      expect(platform.lastPlayOptions?.repeatCount, 0);

      platform.sendEvent(2, const VapStartedEvent());
      platform.sendEvent(2, const VapFrameEvent(1));
      obsoleteEvents(1);
      await tester.pump();
      await tester.pump();
      expect(events, hasLength(1));
      platform.sendEvent(2, const VapFrameEvent(5));
      platform.sendEvent(2, const VapCompletedEvent());
      await _until(tester, () => events.length >= 2);
      expect(events, [isA<VapPlaybackInfo>(), 'completed']);
      await unmountNative(tester);
    }, variant: const TargetPlatformVariant({TargetPlatform.iOS}));

    testWidgets(
      'rapid iOS toggles apply the latest loop to a pending replacement',
      (tester) async {
        final pending = Completer<void>();
        platform.onCreate = (id) => id == 2 ? pending.future : Future.value();
        final events = <Object>[];
        await mount(tester, animated, events, loop: true);
        await _until(tester, () => platform.played.isNotEmpty);
        await ready(tester, 1, events);
        await mount(tester, animated, events);
        await _until(tester, () => platform.eventControllers.containsKey(2));
        await mount(tester, animated, events, loop: true);
        pending.complete();
        await _until(tester, () => platform.played.length == 2);
        expect(platform.played, [1, 2]);
        expect(platform.lastPlayOptions?.repeatCount, -1);

        platform.sendEvent(2, const VapStartedEvent());
        platform.sendEvent(2, const VapFrameEvent(1));
        obsoleteEvents(1);
        await tester.pump();
        expect(events, hasLength(1));
        platform.sendEvent(
          2,
          const VapErrorEvent(code: 7, message: 'current loop failed'),
        );
        await _until(tester, () => events.length >= 2);
        obsoleteEvents(2);
        await tester.pump();
        expect(events, [isA<VapPlaybackInfo>(), isA<VapPlaybackFailure>()]);
        await unmountNative(tester);
      },
      variant: const TargetPlatformVariant({TargetPlatform.iOS}),
    );

    for (final beforeReady in [false, true]) {
      testWidgets(
        'iOS loop coalesces repeated detach notices before ready $beforeReady',
        (tester) async {
          final events = <Object>[];
          await mount(tester, animated, events, loop: true);
          await _until(tester, () => platform.played.isNotEmpty);
          if (!beforeReady) await ready(tester, 1, events);
          platform.sendEvent(1, const VapDestroyedEvent());
          platform.sendEvent(1, const VapDestroyedEvent());
          await _until(tester, () => platform.played.length == 2);
          // Native delivers start/frame after the new view is attached.
          obsoleteEvents(1);
          platform.sendEvent(2, const VapStartedEvent());
          platform.sendEvent(2, const VapFrameEvent(1));
          await _until(tester, () => events.isNotEmpty);
          await _until(tester, () => platform.disposedPlayers.contains(1));
          final renderer = find.byType(_Renderer);
          final opacity = tester.widget<Opacity>(
            find.ancestor(of: renderer, matching: find.byType(Opacity)).first,
          );
          expect(opacity.opacity, 1);
          expect(events.single, isA<VapPlaybackInfo>());
          expect(platform.played, [1, 2]);
          expect(platform.disposedPlayers, [1]);
          await unmountNative(tester);
        },
        variant: const TargetPlatformVariant({TargetPlatform.iOS}),
      );
    }

    testWidgets(
      'disposal during iOS recovery releases its late native handle',
      (tester) async {
        final pending = Completer<void>();
        platform.onCreate = (id) => id == 2 ? pending.future : Future.value();
        final events = <Object>[];
        await mount(tester, animated, events, loop: true);
        await _until(tester, () => platform.played.isNotEmpty);
        platform.sendEvent(1, const VapDestroyedEvent());
        await _until(tester, () => platform.eventControllers.containsKey(2));
        await tester.pumpWidget(const SizedBox());
        pending.complete();
        await _until(tester, () => platform.disposedPlayers.length >= 2);
        expect(platform.disposedPlayers, unorderedEquals([1, 2]));
        expect(platform.played, [1]);
        expect(events, isEmpty);
      },
      variant: const TargetPlatformVariant({TargetPlatform.iOS}),
    );

    for (final (target, loop) in [
      (TargetPlatform.android, true),
      (TargetPlatform.iOS, false),
    ]) {
      testWidgets('detach does not replay loop=$loop on $target', (
        tester,
      ) async {
        final events = <Object>[];
        await mount(tester, animated, events, loop: loop);
        await _until(tester, () => platform.played.isNotEmpty);
        await ready(tester, 1, events);
        platform.sendEvent(1, const VapDestroyedEvent());
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        expect(platform.played, [1]);
        expect(events, hasLength(1));
        await unmountNative(tester);
      }, variant: TargetPlatformVariant({target}));
    }
  });
}

const _ftyp = [0, 0, 0, 16, 102, 116, 121, 112, 105, 115, 111, 109, 0, 0, 0, 0];

VapPlaybackFailure _failure(List<Object> callbacks) =>
    callbacks.single as VapPlaybackFailure;

const _packedMix =
    'iVBORw0KGgoAAAANSUhEUgAAAAwAAAACCAIAAADjHarAAAAAHElEQVR4nGNgYPgPR/+ROQwMDTAGA6o4EguJDQBCSRVsVaOy7wAAAABJRU5ErkJggg==';
const _red =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGP4z8AAAAMBAQDJ/pLvAAAAAElFTkSuQmCC';
const _green =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGNg+M8AAAICAQB7CYF4AAAAAElFTkSuQmCC';

class _EqualResourceDelegate extends VapResourceDelegate {
  const _EqualResourceDelegate({super.resolveImage});

  @override
  bool operator ==(Object other) => other is _EqualResourceDelegate;

  @override
  int get hashCode => 0;
}

ui.Image? _stillImage(WidgetTester tester) =>
    tester.widgetList<RawImage>(find.byType(RawImage)).firstOrNull?.image;

Future<List<int>> _pixel(
  WidgetTester tester,
  ui.Image image,
  int x,
  int y,
) async {
  final rgba = await tester.runAsync(image.toByteData);
  return rgba!.buffer.asUint8List((y * image.width + x) * 4, 4);
}

Future<void> _until(WidgetTester tester, bool Function() condition) async {
  for (var attempt = 0; attempt < 200; attempt++) {
    await tester.pump();
    if (condition()) return;
    // File inspection and image decoding require real asynchronous turns.
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
  }
  fail('Playback did not reach the expected state');
}

class _PlaybackPlatform extends FakeVapPlayerPlatform {
  final played = <int>[];
  Widget renderer = const _Renderer();
  Future<void> Function(int)? onCreate;
  Future<void> Function(int)? onPlay;

  @override
  Future<int> create(VapCreationOptions options) async {
    final id = await super.create(options);
    await onCreate?.call(id);
    return id;
  }

  @override
  Future<void> play(int playerId, VapPlayOptions options) async {
    await super.play(playerId, options);
    played.add(playerId);
    await onPlay?.call(playerId);
  }

  @override
  Widget buildViewWithOptions(VapViewOptions options) {
    super.buildViewWithOptions(options);
    return renderer;
  }
}

class _Renderer extends StatefulWidget {
  const _Renderer();

  @override
  State<_Renderer> createState() => _RendererState();
}

class _RendererState extends State<_Renderer> {
  @override
  Widget build(BuildContext context) => const SizedBox.expand();
}

class _PaintMarker extends CustomPainter {
  const _PaintMarker(this.onPaint);

  final VoidCallback onPaint;

  @override
  void paint(Canvas canvas, Size size) => onPaint();

  @override
  bool shouldRepaint(_PaintMarker oldDelegate) =>
      onPaint != oldDelegate.onPaint;
}

class _DelayedFile implements File {
  _DelayedFile(this.path, this.pending);

  @override
  final String path;
  final Future<RandomAccessFile> pending;
  bool opened = false;

  @override
  Future<RandomAccessFile> open({FileMode mode = FileMode.read}) {
    opened = true;
    return pending;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _TrackedInput implements RandomAccessFile {
  _TrackedInput(this.input);

  final RandomAccessFile input;
  bool closed = false;

  @override
  Future<void> close() async {
    await input.close();
    closed = true;
  }

  @override
  Future<int> length() => input.length();

  @override
  Future<RandomAccessFile> setPosition(int position) =>
      input.setPosition(position);

  @override
  Future<Uint8List> read(int bytes) => input.read(bytes);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
