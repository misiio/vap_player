import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_vap_player/src/vap_metadata.dart';
import 'package:vap_player_platform_interface/vap_player_platform_interface.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tempDir;

  setUp(() => tempDir = Directory.systemTemp.createTempSync('single_frame'));
  tearDown(() => tempDir.deleteSync(recursive: true));

  Future<VapMetadata?> readMetadata({
    Map<String, Object?> info = const {},
    List<Map<String, Object?>> sources = const [],
    List<Map<String, Object?>> objects = const [],
  }) async {
    final payload = utf8.encode(
      jsonEncode({
        'info': {
          'f': 1,
          'w': 2,
          'h': 2,
          'aFrame': [2, 0, 2, 2],
          'rgbFrame': [0, 0, 2, 2],
          'fps': 24.5,
          'isVapx': sources.isEmpty ? 0 : 1,
          ...info,
        },
        'src': sources,
        'frame': [
          {'i': 0, 'obj': objects},
        ],
      }),
    );
    final bytes = Uint8List(8 + payload.length);
    ByteData.sublistView(bytes).setUint32(0, bytes.length);
    bytes
      ..setRange(4, 8, 'vapc'.codeUnits)
      ..setRange(8, bytes.length, payload);
    final file = File('${tempDir.path}/sample.mp4');
    await file.writeAsBytes(bytes);
    return readVapMetadata(file.path);
  }

  test(
    'only a numeric frame count of exactly one selects Dart composition',
    () async {
      for (final count in [2, 1.2, '1', null]) {
        final metadata = await readMetadata(info: {'f': count});
        expect(metadata?.singleFrame, isNull);
      }
      final metadata = await readMetadata(info: {'f': 1.0});
      expect(metadata!.singleFrame, isNotNull);
    },
  );

  for (final info in [
    {'w': 0},
    {'h': null},
    {'w': 8193},
    {'w': 4096, 'h': 4096},
    {'fps': null},
    {'aFrame': null},
  ]) {
    test(
      'keeps malformed still metadata on the Dart path with $info',
      () async {
        final metadata = await readMetadata(info: info);
        final frame = metadata!.singleFrame!;
        expect(frame.duration, isNull);
        await expectLater(
          frame.compose(Uint8List(0), null, () => true),
          throwsFormatException,
        );
      },
    );
  }

  Future<Uint8List> packedPng() => _png([
    [
      0xff0000ff,
      0xff00ff00,
      0xff000000,
      0xff808080,
      0xff000000,
      0xff000000,
      0xffffffff,
      0xffffffff,
    ],
    [
      0xffff0000,
      0xffffffff,
      0xffffffff,
      0xff404040,
      0xff000000,
      0xff000000,
      0xffffffff,
      0xffffffff,
    ],
  ]);

  test('composes RGB and the red alpha channel at authored timing', () async {
    final metadata = await readMetadata();
    final frame = metadata!.singleFrame!;
    expect(frame.duration, const Duration(microseconds: 40817));
    final image = await frame.compose(await packedPng(), null, () => true);
    try {
      expect(await _rgba(image), [
        0,
        0,
        0,
        0,
        0,
        255,
        0,
        128,
        255,
        0,
        0,
        255,
        255,
        255,
        255,
        64,
      ]);
    } finally {
      image.dispose();
    }
  });

  test('fails when an authored plane exceeds the decoded frame', () async {
    final metadata = await readMetadata(
      info: {
        'aFrame': [7, 0, 2, 2],
      },
    );
    await expectLater(
      metadata!.singleFrame!.compose(await packedPng(), null, () => true),
      throwsFormatException,
    );
  });

  const photo = {
    'srcId': 'photo',
    'srcTag': 'featured_photo',
    'srcType': 'img',
    'w': 6,
    'h': 4,
    'fitType': 'centerFull',
  };
  const photoPlacement = {
    'srcId': 'photo',
    'z': 1,
    'frame': [0, 0, 2, 2],
    'mFrame': [2, 0, 2, 2],
    'mt': 0,
  };
  const caption = {
    'srcId': 'caption',
    'srcTag': 'title',
    'srcType': 'txt',
    'w': 48,
    'h': 16,
    'color': '#ffff00',
    'style': 'b',
  };

  test(
    'requests visible slots together once each and paints in layer order',
    () async {
      final metadata = await readMetadata(
        sources: [
          photo,
          {...photo, 'srcId': 'front'},
        ],
        objects: [
          photoPlacement,
          photoPlacement,
          {
            ...photoPlacement,
            'srcId': 'front',
            'z': 2,
            'mFrame': [6, 0, 2, 2],
          },
        ],
      );
      final front = Completer<void>();
      final requests = <String>[];
      final image = await metadata!.singleFrame!
          .compose(
            await packedPng(),
            VapResourceDelegate(
              resolveImage: (resource) async {
                requests.add(resource.id);
                if (resource.id == 'front') {
                  front.complete();
                  return _png([
                    [0xff00ff00],
                  ]);
                }
                await front.future;
                return _png([
                  [0xffff0000],
                ]);
              },
            ),
            () => true,
          )
          .timeout(const Duration(seconds: 2));
      try {
        expect(requests, unorderedEquals(['photo', 'front']));
        expect((await _rgba(image)).take(4), [0, 255, 0, 255]);
      } finally {
        image.dispose();
      }
    },
  );

  for (final left in [0, -1]) {
    test('centerFull keeps a wide image proportional at x=$left', () async {
      final metadata = await readMetadata(
        info: {
          'aFrame': [4, 0, 2, 2],
        },
        sources: [
          {...photo, 'w': 2, 'h': 2},
        ],
        objects: [
          {
            ...photoPlacement,
            'frame': [left, 0, 2, 2],
            'mFrame': [6, 0, 2, 2],
          },
        ],
      );
      const row = [0xffff0000, 0xff00ff00, 0xff0000ff, 0xffff0000];
      final frame = metadata!.singleFrame!;
      final image = await frame.compose(
        await packedPng(),
        VapResourceDelegate(resolveImage: (_) => _png([row, row])),
        () => true,
      );
      try {
        final pixels = await _rgba(image);
        expect(
          pixels.take(8),
          left == 0
              ? [0, 255, 0, 255, 0, 0, 255, 255]
              : [0, 0, 255, 255, 0, 0, 0, 0],
        );
        expect(frame.hitTest(const ui.Offset(0.5, 0.5))?.id, 'photo');
        expect(frame.hitTest(const ui.Offset(-0.5, 0.5)), isNull);
      } finally {
        image.dispose();
      }
    });
  }

  test(
    'crops centerFull, rotates its mask independently and uses authored slot dimensions',
    () async {
      final metadata = await readMetadata(
        info: {
          'aFrame': [4, 0, 2, 2],
        },
        sources: [photo],
        objects: [
          {...photoPlacement, 'mt': 90},
        ],
      );
      final frame = metadata!.singleFrame!;
      final requests = <VapResource>[];
      final delegate = VapResourceDelegate(
        resolveImage: (resource) async {
          requests.add(resource);
          const border = 0xffff0000;
          const center = 0xffffff00;
          return _png([
            [border, border, border, border, border, border],
            [border, border, center, center, border, border],
            [border, border, center, center, border, border],
            [border, border, border, border, border, border],
          ]);
        },
      );

      final composed = await frame.compose(
        await packedPng(),
        delegate,
        () => true,
      );
      try {
        expect(requests.single.width, 6);
        expect(requests.single.height, 4);
        expect(frame.hitTest(const ui.Offset(0.5, 0.5)), requests.single);
        expect(frame.hitTest(const ui.Offset(2, 1)), isNull);
        expect(await _rgba(composed), [
          255,
          255,
          0,
          255,
          0,
          0,
          0,
          0,
          255,
          255,
          0,
          64,
          255,
          255,
          0,
          128,
        ]);
      } finally {
        composed.dispose();
      }
    },
  );

  test(
    'resolves the topmost text slot with its authored color and dimensions',
    () async {
      final metadata = await readMetadata(
        info: {
          'w': 48,
          'h': 16,
          'aFrame': [4, 0, 2, 2],
        },
        sources: [photo, caption],
        objects: [
          {
            'srcId': 'caption',
            'z': 2,
            'frame': [0, 0, 48, 16],
            'mFrame': [6, 0, 2, 2],
            'mt': 0,
          },
          photoPlacement,
        ],
      );
      final frame = metadata!.singleFrame!;
      final textRequests = <VapResource>[];
      final imageRequests = <VapResource>[];
      final delegate = VapResourceDelegate(
        resolveText: (resource) async {
          textRequests.add(resource);
          return 'A';
        },
        resolveImage: (resource) async {
          imageRequests.add(resource);
          return null;
        },
      );

      final composed = await frame.compose(
        await packedPng(),
        delegate,
        () => true,
      );
      try {
        expect(imageRequests.single.id, 'photo');
        final textResource = textRequests.single;
        expect(textResource.type, VapResourceType.text);
        expect(textResource.width, 48);
        expect(textResource.height, 16);
        expect(frame.hitTest(const ui.Offset(1, 1)), textResource);
        final rgba = await _rgba(composed);
        final yellowPixels = [
          for (var i = 0; i < rgba.length; i += 4)
            if (rgba[i] == 255 &&
                rgba[i + 1] == 255 &&
                rgba[i + 2] == 0 &&
                rgba[i + 3] > 0)
              i,
        ];
        expect(yellowPixels, isNotEmpty);
      } finally {
        composed.dispose();
      }
    },
  );

  test('allows image-only delegates to provide pre-rendered text', () async {
    final metadata = await readMetadata(
      sources: [caption],
      objects: [
        {
          ...photoPlacement,
          'srcId': 'caption',
          'mFrame': [6, 0, 2, 2],
        },
      ],
    );
    final frame = metadata!.singleFrame!;
    final delegate = VapResourceDelegate(
      resolveImage: (resource) async {
        expect(resource.type, VapResourceType.text);
        return _png([
          [0xff00ffff],
        ]);
      },
    );
    final composed = await frame.compose(
      await packedPng(),
      delegate,
      () => true,
    );
    try {
      expect(await _rgba(composed), [
        for (var i = 0; i < 4; i++) ...[0, 255, 255, 255],
      ]);
    } finally {
      composed.dispose();
    }
  });
}

Future<Uint8List> _png(List<List<int>> pixels) async {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  for (var y = 0; y < pixels.length; y++) {
    for (var x = 0; x < pixels[y].length; x++) {
      canvas.drawRect(
        ui.Rect.fromLTWH(x.toDouble(), y.toDouble(), 1, 1),
        ui.Paint()..color = ui.Color(pixels[y][x]),
      );
    }
  }
  final picture = recorder.endRecording();
  try {
    final image = await picture.toImage(pixels.first.length, pixels.length);
    try {
      final bytes = (await image.toByteData(format: ui.ImageByteFormat.png))!;
      return Uint8List.sublistView(bytes);
    } finally {
      image.dispose();
    }
  } finally {
    picture.dispose();
  }
}

Future<Uint8List> _rgba(ui.Image image) async {
  final bytes = await image.toByteData(
    format: ui.ImageByteFormat.rawStraightRgba,
  );
  return Uint8List.sublistView(bytes!);
}
