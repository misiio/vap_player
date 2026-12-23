import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_vap_player/src/vap_metadata.dart';
import 'package:vap_player_platform_interface/vap_player_platform_interface.dart';

void main() {
  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('vap_metadata_test');
  });

  tearDown(() {
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  String writeFile(List<int> bytes) {
    final File file = File('${tempDir.path}/sample.mp4');
    file.writeAsBytesSync(bytes);
    return file.path;
  }

  test('reads the vapc config of a v2 file', () async {
    final String path = writeFile(<int>[
      ..._ftyp(),
      ..._vapc(
        '{"info":{"v":2,"f":80,"w":736,"h":576,"videoW":752,"videoH":880,'
        '"orien":0,"fps":25,"isVapx":0,"aFrame":[4,588,368,288],'
        '"rgbFrame":[4,4,736,576]}}',
      ),
      ..._moov(<int>[..._videoTrak(752, 880)]),
    ]);

    final VapMetadata? metadata = await readVapMetadata(path);

    expect(metadata, isNotNull);
    expect(metadata!.size, const Size(736, 576));
    expect(metadata.videoSize, const Size(752, 880));
    expect(metadata.frameCount, 80);
    expect(metadata.fps, 25);
    expect(metadata.isMix, false);
    expect(metadata.hasVapcBox, true);
  });

  test('uses the first vapc config with a BOM and trailing padding', () async {
    final String path = writeFile(<int>[
      ..._ftyp(),
      ..._vapc(
        '\uFEFF{"info":{"f":1,"w":2,"h":2,"fps":25,'
        '"rgbFrame":[0,0,2,2],"aFrame":[2,0,2,2]}}\u0000',
      ),
      ..._vapc('{"info":{"f":3,"w":10,"h":20}}'),
    ]);

    final VapMetadata? metadata = await readVapMetadata(path);

    expect(metadata!.size, const Size(2, 2));
    expect(metadata.singleFrame!.duration, const Duration(milliseconds: 40));
  });

  test('reports isVapx as a mix animation', () async {
    final String path = writeFile(<int>[
      ..._ftyp(),
      ..._vapc(
        '{"info":{"v":2,"f":240,"w":672,"h":1504,"videoW":1104,'
        '"videoH":1504,"fps":20,"isVapx":1}}',
      ),
    ]);

    final VapMetadata? metadata = await readVapMetadata(path);

    expect(metadata!.isMix, true);
    expect(metadata.size, const Size(672, 1504));
  });

  test('reads the VAPX slots of the vapc config', () async {
    final String path = writeFile(<int>[
      ..._ftyp(),
      ..._vapc(
        '{"info":{"v":2,"f":246,"w":720,"h":1280,"isVapx":1},"src":['
        '{"srcId":"0","srcType":"img","srcTag":"user_name","w":177,"h":35},'
        '{"srcId":1,"srcType":"img","srcTag":"user_logo","w":110,"h":116},'
        '{"srcId":"2","srcType":"img","srcTag":"broken","w":0,"h":35},'
        '{"srcType":"img","srcTag":"no_id","w":10,"h":10}]}',
      ),
    ]);

    final VapMetadata? metadata = await readVapMetadata(path);

    expect(
      metadata!.slots.map(
        (VapSlot slot) => (slot.id, slot.tag, slot.width, slot.height),
      ),
      <(String, String, int, int)>[
        ('0', 'user_name', 177, 35),
        ('1', 'user_logo', 110, 116),
      ],
    );
  });

  group('withSlotSize', () {
    VapMetadata metadataWith(List<VapSlot> slots) => VapMetadata(
      size: const Size(720, 1280),
      videoSize: const Size(1088, 1280),
      frameCount: 0,
      fps: 0,
      isMix: true,
      hasVapcBox: true,
      slots: slots,
    );

    VapResource resource(String id, String tag) =>
        VapResource(id: id, type: VapResourceType.image, tag: tag);

    test('matches by srcId and tag, as Android reports them', () {
      final VapMetadata metadata = metadataWith(const <VapSlot>[
        VapSlot(id: '0', tag: 'name', width: 177, height: 35),
        VapSlot(id: '1', tag: 'name', width: 300, height: 60),
      ]);

      final VapResource sized = metadata.withSlotSize(resource('1', 'name'));

      expect((sized.width, sized.height), (300, 60));
    });

    test('matches by tag alone, as iOS reports it', () {
      final VapMetadata metadata = metadataWith(const <VapSlot>[
        VapSlot(id: '0', tag: 'user_name', width: 177, height: 35),
      ]);

      final VapResource sized = metadata.withSlotSize(
        resource('user_name', 'user_name'),
      );

      expect((sized.width, sized.height), (177, 35));
    });

    test('leaves a tag shared by slots of different sizes unsized', () {
      final VapMetadata metadata = metadataWith(const <VapSlot>[
        VapSlot(id: '0', tag: 'name', width: 177, height: 35),
        VapSlot(id: '1', tag: 'name', width: 300, height: 60),
      ]);

      final VapResource unsized = resource('name', 'name');

      expect(metadata.withSlotSize(unsized), same(unsized));
    });

    test('leaves an unknown slot unsized', () {
      final VapMetadata metadata = metadataWith(const <VapSlot>[
        VapSlot(id: '0', tag: 'user_name', width: 177, height: 35),
      ]);

      final VapResource unsized = resource('9', 'other');

      expect(metadata.withSlotSize(unsized), same(unsized));
    });
  });

  test('halves the video width of a v1 file with no vapc box', () async {
    final String path = writeFile(<int>[
      ..._ftyp(),
      ..._moov(<int>[..._videoTrak(1500, 1000)]),
    ]);

    final VapMetadata? metadata = await readVapMetadata(path);

    expect(metadata, isNotNull);
    // Alpha on the left, colour on the right.
    expect(metadata!.size, const Size(750, 1000));
    expect(metadata.videoSize, const Size(1500, 1000));
    expect(metadata.frameCount, 0);
    expect(metadata.fps, 0);
    expect(metadata.hasVapcBox, false);
  });

  test('rejects v1 dimensions without a usable display area', () async {
    for (final (width, height) in [(1, 1200), (2160, 0)]) {
      final path = writeFile(legacyVideoFixture(width, height));
      expect(await readVapMetadata(path), isNull);
    }
  });

  test('skips non-video tracks when deriving a v1 size', () async {
    final String path = writeFile(<int>[
      ..._ftyp(),
      ..._moov(<int>[..._audioTrak(), ..._videoTrak(800, 600)]),
    ]);

    final VapMetadata? metadata = await readVapMetadata(path);

    expect(metadata!.videoSize, const Size(800, 600));
    expect(metadata.size, const Size(400, 600));
  });

  test('skips a box that declares a 64-bit size', () async {
    final String path = writeFile(<int>[
      ..._ftyp(),
      ..._largeBox('mdat', 32),
      ..._moov(<int>[..._videoTrak(1200, 400)]),
    ]);

    final VapMetadata? metadata = await readVapMetadata(path);

    expect(metadata!.videoSize, const Size(1200, 400));
  });

  test('returns null when the vapc config cannot be parsed', () async {
    // A v2 file's frames sit at offsets only the config describes, so the
    // v1 halving must not be used as a fallback.
    final String path = writeFile(<int>[
      ..._ftyp(),
      ..._vapc('{"info":'),
      ..._moov(<int>[..._videoTrak(1500, 1000)]),
    ]);

    expect(await readVapMetadata(path), isNull);
  });

  test('returns null when the vapc config has no usable size', () async {
    final String path = writeFile(<int>[
      ..._ftyp(),
      ..._vapc('{"info":{"v":2,"f":10,"w":0,"h":0}}'),
    ]);

    expect(await readVapMetadata(path), isNull);
  });

  test('returns null for a file with no moov or vapc box', () async {
    expect(await readVapMetadata(writeFile(_ftyp())), isNull);
  });

  test('returns null for a truncated box header', () async {
    expect(await readVapMetadata(writeFile(<int>[0, 0, 1])), isNull);
  });

  test('returns null for a file that is not an mp4', () async {
    expect(
      await readVapMetadata(writeFile(utf8.encode('not an mp4 at all'))),
      isNull,
    );
  });

  test('returns null for a missing file', () async {
    expect(await readVapMetadata('${tempDir.path}/absent.mp4'), isNull);
  });

  test('returns null for a directory', () async {
    expect(await readVapMetadata(tempDir.path), isNull);
  });
}

// ---------------------------------------------------------------------------
// Minimal mp4 box fixtures.
// ---------------------------------------------------------------------------

List<int> _uint32(int value) => <int>[
  value >> 24 & 0xFF,
  value >> 16 & 0xFF,
  value >> 8 & 0xFF,
  value & 0xFF,
];

List<int> _uint16(int value) => <int>[value >> 8 & 0xFF, value & 0xFF];

List<int> _box(String type, List<int> payload) => <int>[
  ..._uint32(payload.length + 8),
  ...ascii.encode(type),
  ...payload,
];

/// A box using the 64-bit `largesize` form, with [payloadSize] filler bytes.
List<int> _largeBox(String type, int payloadSize) => <int>[
  ..._uint32(1),
  ...ascii.encode(type),
  ...Uint8List(4),
  ..._uint32(payloadSize + 16),
  ...Uint8List(payloadSize),
];

List<int> _ftyp() =>
    _box('ftyp', <int>[...ascii.encode('isom'), ..._uint32(512)]);

List<int> _vapc(String json) => _box('vapc', utf8.encode(json));

/// A minimal MP4 container with a video track and no VAP configuration.
List<int> legacyVideoFixture(int width, int height, {int? samples}) => [
  ..._ftyp(),
  ..._moov(_videoTrak(width, height, samples: samples)),
];

List<int> _moov(List<int> children) => _box('moov', children);

List<int> _videoTrak(
  int width,
  int height, {
  int? samples,
}) => _box('trak', <int>[
  ..._box('mdia', <int>[
    ..._hdlr('vide'),
    if (samples != null)
      ..._box('mdhd', [...Uint8List(12), ..._uint32(1000), ...Uint8List(8)]),
    ..._box('minf', <int>[
      ..._box('stbl', <int>[
        ..._stsd(width, height),
        if (samples != null) ...[
          ..._box('stsz', [..._uint32(0), ..._uint32(1), ..._uint32(samples)]),
          ..._box('stts', [
            ..._uint32(0),
            ..._uint32(1),
            ..._uint32(samples),
            ..._uint32(40),
          ]),
        ],
      ]),
    ]),
  ]),
]);

List<int> _audioTrak() => _box('trak', <int>[
  ..._box('mdia', <int>[
    ..._hdlr('soun'),
    ..._box('minf', <int>[
      ..._box('stbl', <int>[
        ..._box('stsd', <int>[
          ..._uint32(0),
          ..._uint32(1),
          ..._box('mp4a', Uint8List(28)),
        ]),
      ]),
    ]),
  ]),
]);

/// version and flags, pre_defined, handler_type, reserved, name.
List<int> _hdlr(String handler) => _box('hdlr', <int>[
  ..._uint32(0),
  ..._uint32(0),
  ...ascii.encode(handler),
  ...Uint8List(12),
  0,
]);

/// version and flags, entry_count, then one visual sample entry.
List<int> _stsd(int width, int height) =>
    _box('stsd', <int>[..._uint32(0), ..._uint32(1), ..._avc1(width, height)]);

/// reserved, data_reference_index, pre_defined, reserved, pre_defined[3],
/// width, height, then the remainder of the visual sample entry.
List<int> _avc1(int width, int height) => _box('avc1', <int>[
  ...Uint8List(6),
  ..._uint16(1),
  ...Uint8List(16),
  ..._uint16(width),
  ..._uint16(height),
  ...Uint8List(50),
]);
