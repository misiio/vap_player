import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';
import 'package:vap_player_platform_interface/vap_player_platform_interface.dart';

final class SingleFrame {
  const SingleFrame._(this._layout, this._slots);

  factory SingleFrame.fromVapc(
    Map<String, Object?> config,
    Map<String, Object?> info,
  ) {
    final width = _dimension(info['w']);
    final height = _dimension(info['h']);
    final fps = info['fps'];
    final rgb = _rectangle(info['rgbFrame']);
    final alpha = _rectangle(info['aFrame']);
    if (width == null ||
        height == null ||
        width * height > _maxPixels ||
        fps is! num ||
        !fps.isFinite ||
        fps < 1 ||
        rgb == null ||
        alpha == null) {
      return const SingleFrame._(null, []);
    }
    final layout = (
      bounds: Offset.zero & Size(width.toDouble(), height.toDouble()),
      duration: Duration(
        microseconds: (Duration.microsecondsPerSecond / fps).ceil(),
      ),
      rgb: rgb,
      alpha: alpha,
    );
    return SingleFrame._(
      layout,
      info['isVapx'] == 1 ? _readSlots(config) : const [],
    );
  }

  /// Legacy VAP packs alpha on the left and colour on the right.
  static SingleFrame? fromLegacy(Size videoSize, Duration duration) {
    final width = videoSize.width / 2;
    final height = videoSize.height;
    if (width != width.floorToDouble() || width * height > _maxPixels) {
      return null;
    }
    final bounds = Rect.fromLTWH(0, 0, width, height);
    return SingleFrame._((
      bounds: bounds,
      duration: duration,
      rgb: bounds.shift(Offset(width, 0)),
      alpha: bounds,
    ), const []);
  }

  final _Layout? _layout;
  final List<_Slot> _slots;

  _Layout get _validLayout =>
      _layout ??
      (throw const FormatException('Invalid single-frame VAP metadata'));

  Duration? get duration => _layout?.duration;

  VapResource? hitTest(Offset position) {
    if (_layout?.bounds.contains(position) != true) return null;
    for (final slot in _slots.reversed) {
      if (slot.bounds.contains(position)) return slot.source.resource;
    }
    return null;
  }

  Future<ui.Image> compose(
    Uint8List packedPng,
    VapResourceDelegate? delegate,
    bool Function() isCurrent, {
    Future<void>? cancelled,
  }) async {
    final (:bounds, :rgb, :alpha, duration: _) = _validLayout;
    void checkCurrent() {
      if (!isCurrent()) throw StateError('Single-frame composition superseded');
    }

    checkCurrent();
    final packed = await _decodeImage(
      packedPng,
      validate: (packedBounds) {
        if (!_contains(packedBounds, rgb) || !_contains(packedBounds, alpha)) {
          throw const FormatException('VAP planes exceed the decoded frame');
        }
      },
    );
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    final slotImages = <String, ui.Image?>{};
    ui.Picture? picture;
    try {
      checkCurrent();
      canvas.saveLayer(bounds, Paint());
      _drawImage(canvas, packed, rgb, bounds);
      _drawMask(canvas, packed, alpha, bounds);
      canvas.restore();
      if (delegate != null) {
        final packedBounds = _imageBounds(packed);
        final visible = _slots.where(
          (slot) =>
              slot.bounds.overlaps(bounds) &&
              _contains(packedBounds, slot.mask),
        );
        final sources = {
          for (final slot in visible) slot.source.resource.id: slot.source,
        };
        await Future.wait(
          sources.values.map((source) async {
            slotImages[source.resource.id] = await _resolveSlot(
              source,
              delegate,
              isCurrent,
              cancelled,
            );
          }),
        );
        checkCurrent();
        for (final slot in visible) {
          final visibleBounds = slot.bounds.intersect(bounds);
          final image = slotImages[slot.source.resource.id];
          if (image == null) continue;
          canvas.save();
          canvas.clipRect(visibleBounds);
          canvas.saveLayer(visibleBounds, Paint());
          _drawImage(canvas, image, _slotSource(image, slot), slot.bounds);
          if (slot.rotateMask) {
            canvas.save();
            canvas.translate(slot.bounds.right, slot.bounds.top);
            canvas.rotate(math.pi / 2);
            _drawMask(
              canvas,
              packed,
              slot.mask,
              Rect.fromLTWH(0, 0, slot.bounds.height, slot.bounds.width),
            );
            canvas.restore();
          } else {
            _drawMask(canvas, packed, slot.mask, slot.bounds);
          }
          canvas.restore();
          canvas.restore();
        }
      }
      picture = recorder.endRecording();
      final image = await picture.toImage(
        bounds.width.toInt(),
        bounds.height.toInt(),
      );
      try {
        checkCurrent();
        return image;
      } catch (_) {
        image.dispose();
        rethrow;
      }
    } finally {
      (picture ?? recorder.endRecording()).dispose();
      packed.dispose();
      for (final image in slotImages.values) {
        image?.dispose();
      }
    }
  }
}

typedef _Layout = ({Rect bounds, Duration duration, Rect rgb, Rect alpha});

typedef _Source = ({
  VapResource resource,
  bool centerCrop,
  bool bold,
  Color color,
});

typedef _Slot = ({
  _Source source,
  Rect bounds,
  Rect mask,
  bool rotateMask,
  int z,
});

const _maxDimension = 8192;
const _maxPixels = 8 * 1024 * 1024;

List<_Slot> _readSlots(Map<String, Object?> config) {
  if (config case {
    'src': List<Object?> sources,
    'frame': List<Object?> frames,
  }) {
    final byId = <String, _Source>{};
    for (final source in sources) {
      if (source case {
        'srcId': (String() || num()) && final Object id,
        'srcTag': final String tag,
        'srcType': ('img' || 'txt') && final String type,
        'w': final Object width,
        'h': final Object height,
      }) {
        final values = source as Map<String, Object?>;
        final resource = VapResource(
          id: id.toString(),
          type: type == 'img' ? VapResourceType.image : VapResourceType.text,
          tag: tag,
          width: _dimension(width),
          height: _dimension(height),
        );
        byId[resource.id] = (
          resource: resource,
          centerCrop: values['fitType'] == 'centerFull',
          bold: values['style'] == 'b',
          color: _textColor(values['color']),
        );
      }
    }
    for (final frame in frames) {
      if (frame case {'i': 0, 'obj': List<Object?> objects}) {
        final slots = <_Slot>[];
        for (final object in objects) {
          if (object case {
            'srcId': (String() || num()) && final Object id,
            'z': final int z,
            'frame': final Object destination,
            'mFrame': final Object mask,
            'mt': (0 || 90) && final int rotation,
          }) {
            final source = byId[id.toString()];
            final bounds = _rectangle(destination, placement: true);
            final maskBounds = _rectangle(mask);
            if (source == null || bounds == null || maskBounds == null) {
              continue;
            }
            slots.add((
              source: source,
              bounds: bounds,
              mask: maskBounds,
              rotateMask: rotation == 90,
              z: z,
            ));
          }
        }
        slots.sort((left, right) => left.z.compareTo(right.z));
        return slots;
      }
    }
  }
  return const [];
}

Color _textColor(Object? value) {
  if (value is String && value.startsWith('#')) {
    final hex = value.substring(1);
    final color = int.tryParse(hex, radix: 16);
    if (color != null && (hex.length == 6 || hex.length == 8)) {
      return Color(hex.length == 6 ? color | 0xff000000 : color);
    }
  }
  return const Color(0xff000000);
}

int? _dimension(Object? value) =>
    value is num &&
        value >= 1 &&
        value <= _maxDimension &&
        value == value.toInt()
    ? value.toInt()
    : null;

Rect? _rectangle(Object? value, {bool placement = false}) {
  if (value case [int x, int y, final Object w, final Object h]) {
    final width = _dimension(w);
    final height = _dimension(h);
    if (width != null &&
        height != null &&
        (placement
            ? x > -width &&
                  y > -height &&
                  x < _maxDimension &&
                  y < _maxDimension
            : x >= 0 &&
                  y >= 0 &&
                  x <= _maxDimension - width &&
                  y <= _maxDimension - height)) {
      return Rect.fromLTWH(
        x.toDouble(),
        y.toDouble(),
        width.toDouble(),
        height.toDouble(),
      );
    }
  }
  return null;
}

const _resourceTimeout = Duration(seconds: 5);

Future<ui.Image?> _resolveSlot(
  _Source source,
  VapResourceDelegate delegate,
  bool Function() isCurrent,
  Future<void>? cancelled,
) async {
  final resource = source.resource;
  final isText = resource.type == VapResourceType.text;
  final resolveText = delegate.resolveText;
  final resolveTextImage = isText ? delegate.resolveTextImage : null;
  Future<T?> waitForSlot<T>(Future<T?> resolved) {
    final result = cancelled == null
        ? resolved
        : Future.any([resolved, cancelled.then<T?>((_) => null)]);
    return result.timeout(_resourceTimeout);
  }

  try {
    if (isText && resolveTextImage == null && resolveText != null) {
      final text = await waitForSlot(resolveText(resource));
      return text == null || text.isEmpty || !isCurrent()
          ? null
          : await _renderText(text, source);
    }
    final resolveImage = resolveTextImage ?? delegate.resolveImage;
    if (resolveImage == null) return null;
    final bytes = await waitForSlot(resolveImage(resource));
    return bytes == null || !isCurrent() ? null : await _decodeImage(bytes);
  } on Object {
    return null;
  }
}

Future<ui.Image?> _renderText(String text, _Source source) async {
  final width = source.resource.width;
  final height = source.resource.height;
  if (width == null || height == null || width * height > _maxPixels) {
    return null;
  }
  final painter = TextPainter(
    textAlign: TextAlign.center,
    textDirection: TextDirection.ltr,
    maxLines: 1,
    ellipsis: '…',
  );
  try {
    for (var scale = 8; scale >= 1; scale--) {
      painter.text = TextSpan(
        text: text,
        style: TextStyle(
          color: source.color,
          fontSize: height * scale / 10,
          fontWeight: source.bold ? FontWeight.bold : FontWeight.normal,
        ),
      );
      painter.layout(minWidth: width.toDouble(), maxWidth: width.toDouble());
      if (!painter.didExceedMaxLines && painter.height <= height) break;
    }
    final recorder = ui.PictureRecorder();
    painter.paint(Canvas(recorder), Offset(0, (height - painter.height) / 2));
    final picture = recorder.endRecording();
    try {
      return await picture.toImage(width, height);
    } finally {
      picture.dispose();
    }
  } finally {
    painter.dispose();
  }
}

Rect _imageBounds(ui.Image image) =>
    Offset.zero & Size(image.width.toDouble(), image.height.toDouble());

Rect _slotSource(ui.Image image, _Slot slot) {
  final source = _imageBounds(image);
  if (!slot.source.centerCrop) return source;

  final resource = slot.source.resource;
  final slotSize = Size(
    resource.width?.toDouble() ?? source.width,
    resource.height?.toDouble() ?? source.height,
  );
  final authored =
      source.size *
      math.max(slotSize.width / source.width, slotSize.height / source.height);
  final destination = slot.bounds.size;
  final crop =
      authored.width >= destination.width &&
          authored.height >= destination.height
      ? destination
      : applyBoxFit(BoxFit.cover, authored, destination).source;
  return Alignment.center.inscribe(
    Size(
      source.width * crop.width / authored.width,
      source.height * crop.height / authored.height,
    ),
    source,
  );
}

bool _contains(Rect container, Rect rect) =>
    rect.left >= container.left &&
    rect.top >= container.top &&
    rect.right <= container.right &&
    rect.bottom <= container.bottom;

void _drawImage(Canvas canvas, ui.Image image, Rect source, Rect destination) {
  canvas.drawImageRect(
    image,
    source,
    destination,
    Paint()..filterQuality = FilterQuality.low,
  );
}

void _drawMask(Canvas canvas, ui.Image packed, Rect source, Rect destination) {
  // The mask layer makes dstIn apply to every destination pixel.
  canvas.saveLayer(destination, Paint()..blendMode = BlendMode.dstIn);
  canvas.drawImageRect(
    packed,
    source,
    destination,
    Paint()
      ..filterQuality = FilterQuality.low
      ..colorFilter = _redAsAlpha,
  );
  canvas.restore();
}

// dart format off
const _redAsAlpha = ColorFilter.matrix(<double>[
  0, 0, 0, 0, 0,
  0, 0, 0, 0, 0,
  0, 0, 0, 0, 0,
  1, 0, 0, 0, 0,
]);
// dart format on

Future<ui.Image> _decodeImage(
  Uint8List bytes, {
  void Function(Rect bounds)? validate,
}) async {
  final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
  try {
    final descriptor = await ui.ImageDescriptor.encoded(buffer);
    try {
      final width = descriptor.width;
      final height = descriptor.height;
      if (width > _maxDimension ||
          height > _maxDimension ||
          width * height > _maxPixels) {
        throw const FormatException(
          'Decoded VAP frame exceeds the image limit',
        );
      }
      validate?.call(Offset.zero & Size(width.toDouble(), height.toDouble()));
      final codec = await descriptor.instantiateCodec();
      try {
        return (await codec.getNextFrame()).image;
      } finally {
        codec.dispose();
      }
    } finally {
      descriptor.dispose();
    }
  } finally {
    buffer.dispose();
  }
}
