import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_vap_player/flutter_vap_player.dart';

List<int> _box(String tag, List<int> bytes, {int? size}) {
  final header = ByteData(4)..setUint32(0, size ?? 8 + bytes.length);
  return [...header.buffer.asUint8List(), ...tag.codeUnits, ...bytes];
}

void main() {
  late Directory directory;
  late File file;
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('vap-probe');
    file = File('${directory.path}/sample.mp4');
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
  });
  tearDown(() async {
    debugDefaultTargetPlatformOverride = null;
    await directory.delete(recursive: true);
  });

  test('unreadable files can be attempted only on mobile', () async {
    for (final platform in TargetPlatform.values) {
      debugDefaultTargetPlatformOverride = platform;
      expect(
        await shouldUseVap(file),
        platform == TargetPlatform.android || platform == TargetPlatform.iOS,
      );
    }
  });

  final ftyp = _box('ftyp', 'isom0000'.codeUnits);
  final config = utf8.encode('{"info":{"w":100,"h":60}}');
  final vp = _box('vapc', config);
  final broken = _box('vapc', utf8.encode('{"info":{}}'));
  final extendedSize = ByteData(8)..setUint64(0, config.length + 16);
  final testCases = <String, (List<int>, ({bool normal, bool legacy}))>{
    '64-bit size': (
      [
        ...ftyp,
        ..._box('vapc', [
          ...extendedSize.buffer.asUint8List(),
          ...config,
        ], size: 1),
      ],
      (normal: true, legacy: true),
    ),
    'size zero media box': (
      [...ftyp, ..._box('mdat', vp, size: 0)],
      (normal: false, legacy: true),
    ),
    'size zero vapc': (
      [...ftyp, ..._box('vapc', config, size: 0)],
      (normal: false, legacy: false),
    ),
    'first valid vapc wins': (
      [...ftyp, ...vp, ...broken],
      (normal: true, legacy: true),
    ),
    'first invalid vapc wins': (
      [...ftyp, ...broken, ...vp],
      (normal: false, legacy: false),
    ),
    'missing ftyp': (_box('mdat', []), (normal: true, legacy: true)),
    'vapc without ftyp': (vp, (normal: false, legacy: false)),
    'late ftyp': ([...vp, ...ftyp], (normal: false, legacy: false)),
    'short ftyp': (_box('ftyp', []), (normal: true, legacy: true)),
    'box length below its header': (
      [...ftyp, ..._box('mdat', [], size: 6)],
      (normal: true, legacy: true),
    ),
    'box length beyond file': (
      [...ftyp, ..._box('mdat', [], size: 128)],
      (normal: true, legacy: true),
    ),
    'truncated extended size': (
      [
        ...ftyp,
        ..._box('mdat', [0, 1], size: 1),
      ],
      (normal: true, legacy: true),
    ),
    'trailing truncated header': (
      [...ftyp, 0, 0, 0],
      (normal: true, legacy: true),
    ),
    'empty vapc': (
      [...ftyp, ..._box('vapc', [])],
      (normal: false, legacy: false),
    ),
    'oversized vapc': (
      [...ftyp, ..._box('vapc', Uint8List(4 * 1024 * 1024 + 1))],
      (normal: false, legacy: false),
    ),
    'zero width': (
      [...ftyp, ..._box('vapc', '{"info":{"w":0,"h":2}}'.codeUnits)],
      (normal: false, legacy: false),
    ),
    'negative height': (
      [...ftyp, ..._box('vapc', '{"info":{"w":1,"h":-2}}'.codeUnits)],
      (normal: false, legacy: false),
    ),
    'string dimensions': (
      [...ftyp, ..._box('vapc', '{"info":{"w":"1","h":2}}'.codeUnits)],
      (normal: false, legacy: false),
    ),
    'NUL padded config': (
      [
        ...ftyp,
        ..._box('vapc', [...config, 0, 0, 0]),
      ],
      (normal: true, legacy: true),
    ),
  };

  for (final MapEntry(key: name, value: (bytes, result)) in testCases.entries) {
    test('reads $name', () async {
      await file.writeAsBytes(bytes);
      expect(await shouldUseVap(file), result.normal);
      expect(await shouldUseVap(file, enableOldVersion: true), result.legacy);
    });
  }

  for (final frames in ['1', '1.0', '6', '"1"', 'true']) {
    test(
      'routing on iOS with frame count $frames and terminal zero size',
      () async {
        debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
        await file.writeAsBytes([
          ...ftyp,
          ..._box('vapc', utf8.encode('{"info":{"w":100,"h":60,"f":$frames}}')),
          ..._box('mdat', [], size: 0),
        ]);
        expect(await shouldUseVap(file), frames == '1' || frames == '1.0');
      },
    );
  }

  test('invalid declared frame reaches the decoder error path', () async {
    await file.writeAsBytes([
      ...ftyp,
      ..._box('vapc', utf8.encode('{"info":{"w":0,"h":60,"f":1}}')),
    ]);
    expect(await shouldUseVap(file), isTrue);
  });

  for (final (label, bytes) in [
    (
      'truncated extended vapc header',
      [
        ...ftyp,
        ..._box('vapc', [0, 0], size: 1),
      ],
    ),
    (
      'overrunning extended vapc',
      [...ftyp, ..._box('vapc', extendedSize.buffer.asUint8List(), size: 1)],
    ),
    (
      'short extended vapc size',
      [
        ...ftyp,
        ..._box(
          'vapc',
          (ByteData(8)..setUint64(0, 9)).buffer.asUint8List(),
          size: 1,
        ),
      ],
    ),
    (
      'zero-sized media after vapc',
      [...ftyp, ...vp, ..._box('mdat', [], size: 0)],
    ),
    ('zero-sized media without vapc', [...ftyp, ..._box('mdat', [], size: 0)]),
    (
      'extended vapc',
      [
        ...ftyp,
        ..._box('vapc', [
          ...extendedSize.buffer.asUint8List(),
          ...config,
        ], size: 1),
      ],
    ),
    (
      'NUL-padded vapc',
      [
        ...ftyp,
        ..._box('vapc', [...config, 0]),
      ],
    ),
  ]) {
    test('blocks $label on native iOS only', () async {
      await file.writeAsBytes(bytes);
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      expect(await shouldUseVap(file, enableOldVersion: true), isFalse);
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      expect(await shouldUseVap(file, enableOldVersion: true), isTrue);
    });
  }
}
