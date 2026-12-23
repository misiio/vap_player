import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show Size;

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, immutable;
import 'package:vap_player_platform_interface/vap_player_platform_interface.dart'
    show VapResource;

import 'single_frame.dart';

/// Animation metadata read from a VAP mp4 before playback starts.
///
/// The native players only report this once they have parsed the file, which
/// for VAP v1 files is not until the first frame has been rendered. Reading it
/// up front lets the animation be laid out correctly from its very first
/// frame.
@immutable
class VapMetadata {
  /// Creates metadata for a VAP mp4.
  const VapMetadata({
    required this.size,
    required this.videoSize,
    required this.frameCount,
    required this.fps,
    required this.isMix,
    required this.hasVapcBox,
    this.slots = const <VapSlot>[],
    this.singleFrame,
  });

  /// Intended display size of the animation.
  final Size size;

  /// Size of the underlying mp4 video, which packs the alpha and colour
  /// frames side by side.
  final Size videoSize;

  /// Total number of frames, or 0 when the file does not declare it.
  final int frameCount;

  /// Frames per second, or 0 when the file does not declare it.
  final int fps;

  /// Whether the animation declares VAPX mix resources.
  final bool isMix;

  /// Whether the file carries a `vapc` box (a VAP v2 file).
  final bool hasVapcBox;

  /// The VAPX slots the `vapc` config declares, in declaration order.
  final List<VapSlot> slots;

  final SingleFrame? singleFrame;

  /// Returns [resource] with its slot's size, or [resource] unchanged when
  /// its slot cannot be identified.
  ///
  /// Android identifies a resource by its `srcId`; iOS only knows its tag,
  /// so a tag shared by slots of different sizes is left unsized there.
  VapResource withSlotSize(VapResource resource) {
    VapSlot? match;
    for (final VapSlot slot in slots) {
      if (slot.id == resource.id && slot.tag == resource.tag) {
        match = slot;
        break;
      }
    }
    if (match == null) {
      for (final VapSlot slot in slots) {
        if (slot.tag != resource.tag) {
          continue;
        }
        if (match != null &&
            (match.width != slot.width || match.height != slot.height)) {
          return resource;
        }
        match = slot;
      }
    }
    return match == null
        ? resource
        : resource.withSize(width: match.width, height: match.height);
  }
}

/// A VAPX slot declared by an animation's `vapc` config.
@immutable
class VapSlot {
  /// Creates a slot description.
  const VapSlot({
    required this.id,
    required this.tag,
    required this.width,
    required this.height,
  });

  /// The slot's `srcId`.
  final String id;

  /// The slot's `srcTag`.
  final String tag;

  /// The slot's width in the animation's own pixels.
  final int width;

  /// The slot's height in the animation's own pixels.
  final int height;
}

/// The size of a plain mp4 box header (32-bit size plus a four-character
/// type). Boxes that need a 64-bit size carry it in the following 8 bytes.
const int _boxHeaderSize = 8;

/// The `vapc` payload is a small JSON blob; anything larger is not one.
const int _maxVapcBoxSize = 4 * 1024 * 1024;

/// `moov` is read into memory to walk its children, so cap it.
const int _maxMoovBoxSize = 16 * 1024 * 1024;

/// Whether to try VAP playback for [file] on the current platform.
///
/// A plain MP4 only qualifies when [enableOldVersion] is set. If the file
/// cannot be inspected, the player gets a chance to open it. Malformed VAP
/// layouts handled by the compositor stay on the VAP error path.
Future<bool> shouldUseVap(File file, {bool enableOldVersion = false}) async {
  final platform = defaultTargetPlatform;
  if (platform != TargetPlatform.android && platform != TargetPlatform.iOS) {
    return false;
  }
  try {
    final input = await file.open();
    try {
      return await _probe(
        input,
        platform == TargetPlatform.iOS,
        enableOldVersion,
      );
    } finally {
      await input.close();
    }
  } on FileSystemException {
    return true;
  }
}

/// A source that cannot safely be opened by a VAP renderer.
class VapSourceUnsupported extends UnsupportedError {
  VapSourceUnsupported(super.message);
}

/// Inspects a declarative source before creating a native player.
Future<VapMetadata?> inspectVapFile(
  File file, {
  required bool enableOldVersion,
}) async {
  final platform = defaultTargetPlatform;
  if (platform != TargetPlatform.android && platform != TargetPlatform.iOS) {
    throw VapSourceUnsupported('VAP playback requires Android or iOS');
  }
  final input = await file.open();
  try {
    VapMetadata? metadata;
    final accepted = await _probe(
      input,
      platform == TargetPlatform.iOS,
      enableOldVersion,
      onMetadata: (value) => metadata = value,
    );
    if (!accepted) {
      throw VapSourceUnsupported('Unsupported VAP file: ${file.path}');
    }
    return metadata;
  } finally {
    await input.close();
  }
}

typedef _BoxHeader = ({String type, int size, int headerSize, bool toEnd});

Future<_BoxHeader?> _readBox(
  RandomAccessFile file,
  int offset,
  int remaining,
) async {
  await file.setPosition(offset);
  final header = await file.read(16);
  if (header.length < _boxHeaderSize) return null;
  final data = ByteData.sublistView(header);
  final declared = data.getUint32(0);
  final headerSize = declared == 1 ? 16 : _boxHeaderSize;
  final size = switch (declared) {
    0 => remaining,
    1 when header.length >= headerSize => data.getUint64(8),
    _ => declared,
  };
  return (
    type: _boxType(header, 4),
    size: size,
    headerSize: headerSize,
    toEnd: declared == 0,
  );
}

Future<bool> _probe(
  RandomAccessFile file,
  bool ios,
  bool legacy, {
  void Function(VapMetadata?)? onMetadata,
}) async {
  final strict = onMetadata != null;
  final length = await file.length();
  var hasFtyp = false;
  var hasConfig = false;
  int? moovOffset;
  int? moovSize;
  var offset = 0;
  while (offset < length) {
    final remaining = length - offset;
    final box = await _readBox(file, offset, remaining);
    if (box == null) return !strict;
    // QGVA never advances past a zero-size box, even after a valid vapc.
    if (box.toEnd && ios) return false;
    final payloadSize = box.size - box.headerSize;
    final firstConfig = box.type == 'vapc' && !hasConfig;
    final unsafeHeader = ios && firstConfig && box.headerSize != _boxHeaderSize;
    if (payloadSize < 0) return !strict && !unsafeHeader;
    if (firstConfig &&
        (!hasFtyp ||
            box.toEnd ||
            payloadSize == 0 ||
            payloadSize > _maxVapcBoxSize)) {
      return false;
    }
    if (box.size > remaining) return !strict && !unsafeHeader;
    if (box.type == 'ftyp' && payloadSize >= 8) hasFtyp = true;
    if (strict &&
        legacy &&
        box.type == 'moov' &&
        payloadSize > 0 &&
        payloadSize <= _maxMoovBoxSize) {
      moovOffset = offset + box.headerSize;
      moovSize = payloadSize;
    }
    if (firstConfig) {
      await file.setPosition(offset + box.headerSize);
      final bytes = await file.read(payloadSize);
      if (bytes.length != payloadSize) return !strict && !unsafeHeader;
      final config = _readConfig(bytes);
      if (config case {'info': final Map<String, Object?> info}) {
        if (strict) {
          final metadata = _metadataFromConfig(config, info);
          if (metadata == null) return false;
          onMetadata(metadata);
        }
        if (_isSingleFrame(info)) return true;
        if (!_validDimension(info['w']) || !_validDimension(info['h'])) {
          return false;
        }
      } else {
        return false;
      }
      if (!ios) return true;
      // QGVA assumes an eight-byte header and unpadded JSON.
      if (unsafeHeader || bytes.last == 0) return false;
      hasConfig = true;
    }
    offset += box.size;
  }
  if (!strict || hasConfig) return hasConfig || !hasFtyp || legacy;
  if (!hasFtyp || !legacy || moovOffset == null) return false;
  await file.setPosition(moovOffset);
  final metadata = _metadataFromMoov(await file.read(moovSize!));
  if (metadata == null) return false;
  onMetadata(metadata);
  return true;
}

bool _isSingleFrame(Map<String, Object?> info) => info['f'] == 1;

bool _validDimension(Object? value) =>
    value is num && value.isFinite && value >= 1;

Map<String, Object?>? _readConfig(Uint8List bytes) {
  var end = bytes.length;
  while (end > 0 && bytes[end - 1] == 0) {
    end--;
  }
  try {
    final Object? config = jsonDecode(
      utf8.decode(Uint8List.sublistView(bytes, 0, end)),
    );
    if (config is Map<String, Object?>) return config;
  } on FormatException {
    return null;
  }
  return null;
}

/// Reads the animation metadata from the VAP mp4 at [path].
///
/// Returns null when the file cannot be read or does not describe a VAP
/// animation; callers then fall back to the platform's config-ready event.
/// This never throws.
Future<VapMetadata?> readVapMetadata(String path) async {
  final RandomAccessFile file;
  try {
    file = await File(path).open();
  } catch (_) {
    return null;
  }
  try {
    return await _readMetadata(file);
  } catch (_) {
    return null;
  } finally {
    try {
      await file.close();
    } catch (_) {
      // Nothing useful to do when the handle cannot be closed.
    }
  }
}

Future<VapMetadata?> _readMetadata(RandomAccessFile file) async {
  final int fileLength = await file.length();
  Uint8List? moovPayload;

  int offset = 0;
  while (offset < fileLength) {
    final remaining = fileLength - offset;
    final box = await _readBox(file, offset, remaining);
    if (box == null || box.size < box.headerSize) break;
    final (:type, :headerSize, size: _, toEnd: _) = box;
    // Tolerate a final box whose declared size overruns the file.
    final boxSize = math.min(box.size, remaining);
    final payloadSize = boxSize - headerSize;
    if (type == 'vapc') {
      if (payloadSize <= 0 || payloadSize > _maxVapcBoxSize) {
        return null;
      }
      await file.setPosition(offset + headerSize);
      return _metadataFromVapc(await file.read(payloadSize));
    }
    if (type == 'moov' && payloadSize > 0 && payloadSize <= _maxMoovBoxSize) {
      await file.setPosition(offset + headerSize);
      moovPayload = await file.read(payloadSize);
    }
    offset += boxSize;
  }

  return moovPayload == null ? null : _metadataFromMoov(moovPayload);
}

VapMetadata? _metadataFromMoov(Uint8List moovPayload) {
  final track = _videoTrack(moovPayload);
  final videoSize = track?.size;
  if (videoSize == null || videoSize.width < 2 || videoSize.height <= 0) {
    return null;
  }
  // VAP v1 files carry no config. Their frames are split horizontally into
  // two equal halves — alpha on the left, colour on the right — which is what
  // VAP's default video mode assumes on both platforms.
  final duration = track?.duration;
  return VapMetadata(
    size: Size((videoSize.width / 2).floorToDouble(), videoSize.height),
    videoSize: videoSize,
    frameCount: 0,
    fps: 0,
    isMix: false,
    hasVapcBox: false,
    singleFrame: duration != null
        ? SingleFrame.fromLegacy(videoSize, duration)
        : null,
  );
}

VapMetadata? _metadataFromVapc(Uint8List payload) {
  final Object? decoded;
  try {
    // The box can carry padding after the JSON object, so stop at the closing
    // brace rather than feeding the whole payload to the parser.
    final String text = utf8.decode(payload, allowMalformed: true);
    final int end = text.lastIndexOf('}');
    if (end < 0) {
      return null;
    }
    decoded = jsonDecode(text.substring(0, end + 1));
  } catch (_) {
    return null;
  }
  if (decoded is! Map<String, Object?>) {
    return null;
  }
  final Object? info = decoded['info'];
  if (info is! Map<String, Object?>) {
    return null;
  }
  return _metadataFromConfig(decoded, info);
}

VapMetadata? _metadataFromConfig(
  Map<String, Object?> decoded,
  Map<String, Object?> info,
) {
  final int? width = _asInt(info['w']);
  final int? height = _asInt(info['h']);
  final SingleFrame? singleFrame = _isSingleFrame(info)
      ? SingleFrame.fromVapc(decoded, info)
      : null;
  final Size size = width != null && height != null && width > 0 && height > 0
      ? Size(width.toDouble(), height.toDouble())
      : Size.zero;
  if (size.isEmpty && singleFrame == null) {
    return null;
  }
  return VapMetadata(
    size: size,
    videoSize: Size(
      _asInt(info['videoW'])?.toDouble() ?? size.width,
      _asInt(info['videoH'])?.toDouble() ?? size.height,
    ),
    frameCount: _asInt(info['f']) ?? 0,
    fps: _asInt(info['fps']) ?? 0,
    isMix: _asInt(info['isVapx']) == 1,
    hasVapcBox: true,
    slots: _slotsFromVapc(decoded['src']),
    singleFrame: singleFrame,
  );
}

List<VapSlot> _slotsFromVapc(Object? src) {
  if (src is! List<Object?>) {
    return const <VapSlot>[];
  }
  return <VapSlot>[
    for (final Object? entry in src)
      if (entry is Map<String, Object?>)
        if (_slotFromVapc(entry) case final VapSlot slot) slot,
  ];
}

VapSlot? _slotFromVapc(Map<String, Object?> entry) {
  final Object? id = entry['srcId'];
  final Object? tag = entry['srcTag'];
  final int? width = _asInt(entry['w']);
  final int? height = _asInt(entry['h']);
  if ((id is! String && id is! num) ||
      tag is! String ||
      width == null ||
      height == null ||
      width <= 0 ||
      height <= 0) {
    return null;
  }
  return VapSlot(id: id.toString(), tag: tag, width: width, height: height);
}

/// Returns the coded size of the first video track described by [moov].
typedef _VideoTrack = ({Size size, Duration? duration});

_VideoTrack? _videoTrack(Uint8List moov) {
  final fragmented = _childBoxes(
    moov,
    0,
    moov.length,
  ).any((box) => box.type == 'mvex');
  for (final _Box trak in _childBoxes(moov, 0, moov.length)) {
    if (trak.type != 'trak') {
      continue;
    }
    final track = _videoTrackInTrak(moov, trak, fragmented: fragmented);
    if (track != null) {
      return track;
    }
  }
  return null;
}

_VideoTrack? _videoTrackInTrak(
  Uint8List data,
  _Box trak, {
  required bool fragmented,
}) {
  final _Box? mdia = _firstChild(data, trak, 'mdia');
  if (mdia == null) {
    return null;
  }
  // hdlr payload: version and flags (4), pre_defined (4), handler_type (4).
  final _Box? hdlr = _firstChild(data, mdia, 'hdlr');
  if (hdlr == null ||
      hdlr.start + 12 > hdlr.end ||
      _boxType(data, hdlr.start + 8) != 'vide') {
    return null;
  }
  final _Box? minf = _firstChild(data, mdia, 'minf');
  final _Box? stbl = minf == null ? null : _firstChild(data, minf, 'stbl');
  final _Box? stsd = stbl == null ? null : _firstChild(data, stbl, 'stsd');
  if (stsd == null || stsd.start + 8 > stsd.end) {
    return null;
  }

  // stsd payload: version and flags (4), entry_count (4), sample entries.
  final ByteData view = ByteData.sublistView(data);
  for (final _Box entry in _childBoxes(data, stsd.start + 8, stsd.end)) {
    // VisualSampleEntry payload: reserved (6), data_reference_index (2),
    // pre_defined (2), reserved (2), pre_defined[3] (12), width, height.
    if (entry.start + 28 > entry.end) {
      continue;
    }
    final int width = view.getUint16(entry.start + 24);
    final int height = view.getUint16(entry.start + 26);
    if (width > 0 && height > 0) {
      return (
        size: Size(width.toDouble(), height.toDouble()),
        duration: fragmented ? null : _singleSampleDuration(data, mdia, stbl!),
      );
    }
  }
  return null;
}

/// Reads timing only when both sample tables declare exactly one sample.
Duration? _singleSampleDuration(Uint8List data, _Box mdia, _Box stbl) {
  final stsz = _firstChild(data, stbl, 'stsz');
  final stts = _firstChild(data, stbl, 'stts');
  final mdhd = _firstChild(data, mdia, 'mdhd');
  if (stsz == null ||
      stsz.end - stsz.start < 12 ||
      stts == null ||
      stts.end - stts.start < 16 ||
      mdhd == null ||
      mdhd.start == mdhd.end) {
    return null;
  }
  final view = ByteData.sublistView(data);
  if (view.getUint32(stsz.start + 8) != 1 ||
      view.getUint32(stts.start + 4) != 1 ||
      view.getUint32(stts.start + 8) != 1) {
    return null;
  }
  final sampleSize = view.getUint32(stsz.start + 4);
  if (sampleSize == 0 &&
      (stsz.end - stsz.start < 16 || view.getUint32(stsz.start + 12) == 0)) {
    return null;
  }
  final timescaleOffset = switch (data[mdhd.start]) {
    0 => mdhd.start + 12,
    1 => mdhd.start + 20,
    _ => mdhd.end,
  };
  if (timescaleOffset + 4 > mdhd.end) return null;
  final timescale = view.getUint32(timescaleOffset);
  final ticks = view.getUint32(stts.start + 12);
  if (timescale == 0 || ticks == 0) return null;
  return Duration(
    microseconds:
        (ticks * Duration.microsecondsPerSecond + timescale - 1) ~/ timescale,
  );
}

/// A child box's four-character type and the bounds of its payload.
class _Box {
  const _Box(this.type, this.start, this.end);

  final String type;
  final int start;
  final int end;
}

Iterable<_Box> _childBoxes(Uint8List data, int start, int end) sync* {
  final ByteData view = ByteData.sublistView(data);
  int offset = start;
  while (offset + _boxHeaderSize <= end) {
    int headerSize = _boxHeaderSize;
    int boxSize = view.getUint32(offset);
    if (boxSize == 1) {
      if (offset + 16 > end) {
        return;
      }
      boxSize = view.getUint64(offset + 8);
      headerSize = 16;
    } else if (boxSize == 0) {
      boxSize = end - offset;
    }
    if (boxSize < headerSize) {
      return;
    }
    yield _Box(
      _boxType(data, offset + 4),
      offset + headerSize,
      math.min(offset + boxSize, end),
    );
    offset += boxSize;
  }
}

_Box? _firstChild(Uint8List data, _Box parent, String type) {
  for (final _Box child in _childBoxes(data, parent.start, parent.end)) {
    if (child.type == type) {
      return child;
    }
  }
  return null;
}

String _boxType(Uint8List data, int offset) {
  if (offset + 4 > data.length) {
    return '';
  }
  return String.fromCharCodes(data, offset, offset + 4);
}

int? _asInt(Object? value) {
  if (value is int) {
    return value;
  }
  if (value is double && value.isFinite) {
    return value.round();
  }
  if (value is String) {
    return int.tryParse(value);
  }
  return null;
}
