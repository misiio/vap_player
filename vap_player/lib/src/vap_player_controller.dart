import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, internal;
import 'package:flutter/widgets.dart';
import 'package:vap_player_platform_interface/vap_player_platform_interface.dart';

import 'single_frame.dart';
import 'source_cache.dart';
import 'vap_metadata.dart';
import 'vap_player_widget.dart';

part 'single_frame_playback.dart';
part 'vap_playback.dart';

VapPlayerPlatform get _platform => VapPlayerPlatform.instance;

/// A player id indicating that the controller has no native player.
const int kUninitializedPlayerId = -1;

/// The kind of data source a [VapPlayerController] plays.
enum VapDataSourceType {
  /// A Flutter asset bundled with the app.
  asset,

  /// A file on the local device.
  file,

  /// A network URL, downloaded to a local cache file before playback.
  network,
}

/// Static configuration for a [VapPlayerController].
@immutable
class VapPlayerOptions {
  /// Creates controller options.
  const VapPlayerOptions({
    this.viewType = VapViewType.platformView,
    int? repeatCount,
    bool? loop,
    this.mute = false,
    this.scaleType = VapScaleType.fitXY,
    this.fps,
    this.enableOldVersion = false,
    this.enableFrameEvents = false,
    this.completeOnLastFrame = false,
    this.resourceDelegate,
    this.onResourceClick,
  }) : repeatCount = repeatCount ?? (loop == null ? 0 : (loop ? -1 : 0));

  /// The requested view type. On iOS, [VapViewType.textureView] falls back
  /// to a platform view.
  final VapViewType viewType;

  /// Initial repeat count: 0 plays once, n plays n+1 times, -1 loops
  /// forever. Can be changed later with
  /// [VapPlayerController.setRepeatCount].
  ///
  /// `loop` is a convenience alias: `true` maps to -1, `false` maps to 0.
  /// If both [repeatCount] and `loop` are passed, [repeatCount] takes
  /// precedence and `loop` is ignored.
  final int repeatCount;

  /// Whether the audio track starts muted.
  final bool mute;

  /// How the animation is fitted into the [VapPlayer] widget. Applied by a
  /// stable Flutter layout around both texture and platform-view renderers.
  final VapScaleType scaleType;

  /// Optional fps override for single-frame clips and native Android playback.
  final int? fps;

  /// Enables VAP v1 mp4s that lack a `vapc` box.
  ///
  /// When false, attempting to play such a file reports a [VapErrorEvent]
  /// with error code 10005 asynchronously; [VapPlayerController.play] does
  /// not throw for this native playback failure.
  final bool enableOldVersion;

  /// Whether per-frame [VapFrameEvent]s are delivered (updates
  /// [VapPlayerValue.currentFrame] continuously). Off by default to limit
  /// platform-channel traffic.
  final bool enableFrameEvents;

  /// Completes one-shot native playback as soon as a ready player reaches
  /// its last frame. Requires [enableFrameEvents] and a known frame count.
  final bool completeOnLastFrame;

  /// Supplies VAPX mix resources (text and images) during playback.
  final VapResourceDelegate? resourceDelegate;

  /// Called when a VAPX resource is tapped. Multi-frame animations require
  /// platform-view mode.
  final void Function(VapResource resource)? onResourceClick;
}

/// The playback state of a [VapPlayerController].
@immutable
class VapPlayerValue {
  /// Creates a player value.
  const VapPlayerValue({
    this.isInitialized = false,
    this.isPlaying = false,
    this.isReady = false,
    this.isCompleted = false,
    this.size = Size.zero,
    this.videoSize = Size.zero,
    this.frameCount = 0,
    this.fps = 0,
    this.isMix = false,
    this.currentFrame = 0,
    this.canPause = false,
    this.errorDescription,
  });

  /// True after [VapPlayerController.initialize] completes.
  final bool isInitialized;

  /// True while an animation is playing.
  final bool isPlaying;

  /// True once there is a frame to display. With native frame events
  /// enabled, readiness waits for a visible frame or a 500 ms timeout.
  final bool isReady;

  /// True once playback has finished (all repeats done or stopped).
  final bool isCompleted;

  /// Intended display size of the animation. Read from the mp4 by
  /// [VapPlayerController.initialize], and refined by the platform once it
  /// has parsed the file.
  final Size size;

  /// Size of the underlying mp4 video.
  final Size videoSize;

  /// Total number of frames, or 0 when the file does not declare one (VAP v1
  /// files only report it once playback has started).
  final int frameCount;

  /// Frames per second, or 0 when the file does not declare one (VAP v1
  /// files only report it once playback has started).
  final int fps;

  /// Whether the animation declares VAPX mix resources.
  final bool isMix;

  /// The most recently rendered frame index. Only updated when
  /// [VapPlayerOptions.enableFrameEvents] is set.
  final int currentFrame;

  /// Whether pause/resume are supported (single-frame clips or native iOS).
  final bool canPause;

  /// A description of the last playback error, or null.
  final String? errorDescription;

  /// True if playback has failed.
  bool get hasError => errorDescription != null;

  /// The display aspect ratio, or 1 when unknown.
  double get aspectRatio {
    if (!size.isEmpty && size.width > 0 && size.height > 0) {
      return size.width / size.height;
    }
    return 1;
  }

  /// Returns a copy with the given fields replaced.
  VapPlayerValue copyWith({
    bool? isInitialized,
    bool? isPlaying,
    bool? isReady,
    bool? isCompleted,
    Size? size,
    Size? videoSize,
    int? frameCount,
    int? fps,
    bool? isMix,
    int? currentFrame,
    bool? canPause,
    String? errorDescription = _defaultErrorDescription,
  }) {
    return VapPlayerValue(
      isInitialized: isInitialized ?? this.isInitialized,
      isPlaying: isPlaying ?? this.isPlaying,
      isReady: isReady ?? this.isReady,
      isCompleted: isCompleted ?? this.isCompleted,
      size: size ?? this.size,
      videoSize: videoSize ?? this.videoSize,
      frameCount: frameCount ?? this.frameCount,
      fps: fps ?? this.fps,
      isMix: isMix ?? this.isMix,
      currentFrame: currentFrame ?? this.currentFrame,
      canPause: canPause ?? this.canPause,
      errorDescription: identical(errorDescription, _defaultErrorDescription)
          ? this.errorDescription
          : errorDescription,
    );
  }

  static const String _defaultErrorDescription = '__defaultError__';

  @override
  String toString() =>
      'VapPlayerValue(isInitialized: $isInitialized, isPlaying: $isPlaying, '
      'isReady: $isReady, isCompleted: $isCompleted, '
      'size: $size, frameCount: $frameCount, '
      'fps: $fps, isMix: $isMix, currentFrame: $currentFrame, '
      'errorDescription: $errorDescription)';
}

/// Controls VAP playback and publishes its state.
///
/// Unlike video_player there is no prepare/seek step: [play] always starts
/// the animation from the first frame. The animation's size is read from the
/// mp4 during [initialize], so [VapPlayerValue.size] is usable for layout
/// before playback begins.
class VapPlayerController extends ValueNotifier<VapPlayerValue> {
  /// Plays a VAP mp4 bundled as a Flutter asset.
  VapPlayerController.asset(
    this.dataSource, {
    this.package,
    VapPlayerOptions? options,
  }) : dataSourceType = VapDataSourceType.asset,
       httpHeaders = null,
       options = options ?? const VapPlayerOptions(),
       super(const VapPlayerValue());

  /// Plays a VAP mp4 from a local [File].
  VapPlayerController.file(File file, {VapPlayerOptions? options})
    : dataSource = file.path,
      dataSourceType = VapDataSourceType.file,
      package = null,
      httpHeaders = null,
      options = options ?? const VapPlayerOptions(),
      super(const VapPlayerValue());

  /// Plays a VAP mp4 from a network [url], downloading it to a local
  /// cache file first.
  VapPlayerController.networkUrl(
    Uri url, {
    this.httpHeaders,
    VapPlayerOptions? options,
  }) : dataSource = url.toString(),
       dataSourceType = VapDataSourceType.network,
       package = null,
       options = options ?? const VapPlayerOptions(),
       super(const VapPlayerValue());

  /// The asset name, file path, or URL this controller plays.
  final String dataSource;

  /// The kind of data source.
  final VapDataSourceType dataSourceType;

  /// The asset package for [VapPlayerController.asset] sources.
  final String? package;

  /// HTTP headers for [VapPlayerController.networkUrl] sources.
  final Map<String, String>? httpHeaders;

  /// Static configuration for this controller.
  final VapPlayerOptions options;

  int _playerId = kUninitializedPlayerId;
  String? _localPath;
  ({String path, VapMetadata? metadata})? _preparedNative;
  VapNetworkLoad? _networkLoad;
  final StreamController<VapEvent> _eventsController =
      StreamController<VapEvent>.broadcast();
  StreamSubscription<VapEvent>? _eventSubscription;
  bool _isDisposed = false;
  late int _repeatCount = options.repeatCount;
  late VapResourceDelegate? _resourceDelegate = options.resourceDelegate;
  _NativeResourceBatch? _nativeResources;

  _SingleFramePlayback? _singleFrame;
  VapPlaybackFailure? _stillFailure;
  bool _nativeStarted = false;
  int _pendingNativeRepeatUpdates = 0;
  int? _lastNativeFrame;
  Timer? _readyTimer;
  bool _completedAtLastFrame = false;
  bool _waitForNativeCompletion = false;

  /// The duration of one playback of the animation, or null when unknown.
  /// A still's interval is precise to the microsecond. Native frame timing
  /// is rounded up to the next millisecond.
  Duration? get duration {
    if (_singleFrame case final playback?) return playback.duration;
    final VapPlayerValue(:frameCount, :fps) = value;
    if (frameCount <= 0 || fps <= 0) return null;
    return Duration(
      milliseconds: (Duration.millisecondsPerSecond * frameCount / fps).ceil(),
    );
  }

  /// The platform player id, or [kUninitializedPlayerId] until a native
  /// player is created. Single-frame playback has no platform player id.
  int get playerId => _playerId;

  /// Visible for testing only.
  @visibleForTesting
  set playerId(int playerId) => _playerId = playerId;

  /// Playback and interaction events emitted by this player.
  ///
  /// This is a broadcast stream, does not replay events, and closes when the
  /// controller is disposed. Read [value] for the player's current state.
  Stream<VapEvent> get events => _eventsController.stream;

  /// Resolves the data source to a local file, reads the animation's size,
  /// and prepares playback. Multi-frame clips use a native player.
  ///
  /// This performs real file I/O, so widget tests must call it inside
  /// `tester.runAsync` rather than the FakeAsync test zone.
  Future<void> initialize() => _initialize();

  Future<void> _initialize({
    bool preflight = false,
    File? preflightFile,
    VapNetworkSource? networkSource,
    ({String path, VapMetadata? metadata})? preparedNative,
  }) async {
    final String localPath =
        preparedNative?.path ??
        switch (dataSourceType) {
          VapDataSourceType.asset => await SourceCache.materializeAsset(
            package == null ? dataSource : 'packages/$package/$dataSource',
          ),
          VapDataSourceType.file => dataSource,
          VapDataSourceType.network => await _loadNetwork(
            networkSource ??
                VapNetworkSource(Uri.parse(dataSource), httpHeaders),
          ),
        };
    if (_isDisposed) {
      return;
    }
    _localPath = localPath;

    // Read the animation's dimensions up front so [VapPlayer] can fit it from
    // its first frame. The platform's config-ready event refines this later,
    // and covers files this cannot parse.
    final metadata = preparedNative != null
        ? preparedNative.metadata
        : preflight
        ? await inspectVapFile(
            preflightFile ?? File(localPath),
            enableOldVersion: options.enableOldVersion,
          )
        : await readVapMetadata(localPath);
    if (_isDisposed || _singleFrame != null) {
      return;
    }

    final frame = metadata?.hasVapcBox == false && !options.enableOldVersion
        ? null
        : metadata?.singleFrame;
    if (frame != null) {
      _singleFrame = _SingleFramePlayback(this, frame);
      value = value.copyWith(
        isInitialized: true,
        canPause: true,
        size: metadata?.size,
        videoSize: metadata?.videoSize,
        frameCount: 1,
        fps: metadata?.fps,
        isMix: metadata?.isMix,
      );
      return;
    }

    _preparedNative = (path: localPath, metadata: metadata);
    final playerId = await _platform.create(
      VapCreationOptions(
        viewType: options.viewType,
        enableFrameEvents: options.enableFrameEvents,
      ),
    );
    if (_isDisposed) {
      await _platform.dispose(playerId);
      return;
    }

    _playerId = playerId;
    if (options.resourceDelegate case final delegate?) {
      _registerResourceDelegate(delegate);
    }
    _eventSubscription = _platform
        .vapEventsFor(_playerId)
        .listen(_onEvent, onError: _onError);

    value = value.copyWith(
      isInitialized: true,
      canPause: _platform.isPauseResumeSupported,
      size: metadata?.size,
      videoSize: metadata?.videoSize,
      frameCount: metadata?.frameCount,
      fps: metadata?.fps,
      isMix: metadata?.isMix,
    );
  }

  void _registerResourceDelegate(VapResourceDelegate delegate) {
    final metadata = _preparedNative?.metadata;
    _platform.setResourceDelegate(
      _playerId,
      metadata == null || metadata.slots.isEmpty
          ? delegate
          : _withSlotSizes(delegate, metadata),
    );
  }

  void _bindNativePlaybackResources() {
    if (!value.isMix && _resourceDelegate == null) return;
    final batch = _nativeResources = _NativeResourceBatch();
    _registerResourceDelegate(
      VapResourceDelegate(
        resolveText: (resource) => batch.resolve(
          resource,
          batch.snapshot(_resourceDelegate)?.resolveText,
        ),
        resolveImage: (resource) => batch.resolve(
          resource,
          batch.snapshot(_resourceDelegate)?.resolveImage,
        ),
      ),
    );
  }

  Future<String> _loadNetwork(VapNetworkSource source) async {
    final load = _networkLoad = SourceCache.acquireNetwork(source);
    try {
      return await load.filePath;
    } finally {
      load.release();
      if (identical(_networkLoad, load)) _networkLoad = null;
    }
  }

  void _onEvent(VapEvent event) {
    if (_isDisposed) return;
    final native = _singleFrame == null;
    if (native) {
      if (event is VapCompletedEvent && _completedAtLastFrame) return;
      if (event case VapErrorEvent(
        code: _configError,
        kind: VapErrorKind.platform,
        :final message,
      )) {
        event = VapErrorEvent(
          code: _configError,
          message: message,
          kind: VapErrorKind.unsupported,
        );
      }
    }
    // Broadcast delivery is asynchronous, even if a value listener
    // synchronously queues another playback event.
    _eventsController.add(event);
    var next = value;
    switch (event) {
      case VapConfigReadyEvent():
        // Native players report the config after they have loaded its slots.
        _nativeResources?.finish();
        next = next.copyWith(
          size: Size(event.width.toDouble(), event.height.toDouble()),
          videoSize: Size(
            event.videoWidth.toDouble(),
            event.videoHeight.toDouble(),
          ),
          frameCount: event.frameCount,
          fps: event.fps,
          isMix: event.isMix,
        );
      case VapStartedEvent():
        final readyOnStart = !native || !options.enableFrameEvents;
        if (native) {
          _nativeStarted = true;
          if (!readyOnStart && !next.isReady) {
            _readyTimer ??= Timer(const Duration(milliseconds: 500), () {
              _readyTimer = null;
              if (_nativeStarted && !_isDisposed) {
                value = value.copyWith(isReady: true);
              }
            });
          }
        }
        next = next.copyWith(
          isReady: next.isReady || readyOnStart,
          isPlaying: !_completedAtLastFrame,
          isCompleted: _completedAtLastFrame,
          errorDescription: null,
        );
      case VapFrameEvent():
        if (native &&
            options.enableFrameEvents &&
            _pendingNativeRepeatUpdates == 0) {
          _lastNativeFrame = event.frameIndex;
        }
        next = next.copyWith(currentFrame: event.frameIndex);
      case VapCompletedEvent():
        _resetNativeReadiness();
        next = next.copyWith(isPlaying: false, isCompleted: true);
      case VapDestroyedEvent():
        _resetNativeReadiness();
        next = next.copyWith(isPlaying: false, isReady: false);
      case VapErrorEvent():
        _resetNativeReadiness();
        next = next.copyWith(
          isPlaying: false,
          isReady: false,
          errorDescription:
              event.message ?? 'VAP playback failed (${event.code})',
        );
      case VapResourceClickEvent():
        break;
    }

    if (_lastNativeFrame case final frame? when _nativeStarted) {
      final frameCount = next.frameCount;
      if (!next.isReady && (frame >= 1 || frameCount == 1 && frame == 0)) {
        _readyTimer?.cancel();
        _readyTimer = null;
        next = next.copyWith(isReady: true);
      }
      if (options.completeOnLastFrame &&
          !_waitForNativeCompletion &&
          _repeatCount == 0 &&
          next.isReady &&
          !next.isCompleted &&
          frameCount > 0 &&
          frame >= frameCount - 1) {
        _completedAtLastFrame = true;
        _resetNativeReadiness();
        next = next.copyWith(isPlaying: false, isCompleted: true);
        _eventsController.add(const VapCompletedEvent());
      }
    }
    value = next;

    if (event case VapResourceClickEvent(:final resource)) {
      options.onResourceClick?.call(resource);
    }
  }

  void _resetNativeReadiness() {
    _nativeStarted = false;
    _lastNativeFrame = null;
    _readyTimer?.cancel();
    _readyTimer = null;
  }

  void _onError(Object error, StackTrace stackTrace) {
    if (_isDisposed) {
      return;
    }
    _resetNativeReadiness();
    value = value.copyWith(isReady: false, errorDescription: error.toString());
    _eventsController.addError(error, stackTrace);
  }

  /// Starts playback from the first frame.
  Future<void> play() async {
    _ensureLive('play');
    if (_singleFrame case final playback?) {
      playback.play();
      return;
    }
    _resetNativeReadiness();
    _completedAtLastFrame = false;
    value = value.copyWith(isReady: false);
    await _platform.play(
      _playerId,
      VapPlayOptions(
        path: _localPath!,
        repeatCount: _repeatCount,
        mute: options.mute,
        scaleType: options.scaleType,
        fps: options.fps,
        enableOldVersion: options.enableOldVersion,
      ),
    );
  }

  /// Stops playback.
  Future<void> stop() async {
    _ensureLive('stop');
    if (_singleFrame case final playback?) {
      playback.stop();
      return;
    }
    await _platform.stop(_playerId);
  }

  /// Pauses playback. Only supported when [VapPlayerValue.canPause] is
  /// true. Native Android playback throws [UnsupportedError].
  Future<void> pause() async {
    _ensureLive('pause');
    if (_singleFrame case final playback?) {
      playback.pause();
      return;
    }
    await _platform.pause(_playerId);
  }

  /// Resumes playback after [pause] on a player that supports pausing.
  Future<void> resume() async {
    _ensureLive('resume');
    if (_singleFrame case final playback?) {
      playback.resume();
      return;
    }
    await _platform.resume(_playerId);
  }

  /// Mutes or unmutes the audio track. On iOS this takes effect at the
  /// next play/loop start.
  Future<void> setMute(bool mute) async {
    _ensureLive('setMute');
    if (_singleFrame != null) return;
    await _platform.setMute(_playerId, mute);
  }

  /// Changes the repeat count for active and subsequent plays. 0 plays
  /// once, n plays n+1 times and -1 loops forever. Changing the count
  /// restarts an active native iOS animation.
  Future<void> setRepeatCount(int repeatCount) async {
    _ensureLive('setRepeatCount');
    if (_singleFrame case final playback?) {
      if (_repeatCount != repeatCount) {
        _repeatCount = repeatCount;
        playback.repeatCountChanged();
      }
      return;
    }
    final changed = _repeatCount != repeatCount;
    _repeatCount = repeatCount;
    if (changed) {
      _lastNativeFrame = null;
      _pendingNativeRepeatUpdates++;
    }
    try {
      await _platform.setRepeatCount(_playerId, repeatCount);
    } finally {
      if (changed) _pendingNativeRepeatUpdates--;
    }
  }

  /// Resolves VAPX slots again during single-frame playback, keeping the
  /// current frame visible and the playback deadline intact.
  ///
  /// Native players resolve their slots at the start of playback.
  Future<void> refreshResources() async {
    _ensureLive('refreshResources');
    await _singleFrame?.refreshResources();
  }

  void _ensureLive(String operation) {
    if (_isDisposed) {
      throw StateError('$operation() was called on a disposed controller.');
    }
    if (_playerId == kUninitializedPlayerId && _singleFrame == null) {
      throw StateError(
        '$operation() was called before initialize() completed.',
      );
    }
  }

  @override
  Future<void> dispose() async {
    if (_isDisposed) {
      return;
    }
    _isDisposed = true;
    _networkLoad?.release();
    _nativeResources?.dispose();
    _resetNativeReadiness();
    if (_singleFrame case final playback?) {
      playback.disposeRun();
      _singleFrame = null;
      value = value.copyWith(isPlaying: false);
    }
    try {
      await _eventSubscription?.cancel();
      if (_playerId != kUninitializedPlayerId) {
        _platform.setResourceDelegate(_playerId, null);
        await _platform.dispose(_playerId);
        _playerId = kUninitializedPlayerId;
      }
    } finally {
      await _eventsController.close();
      super.dispose();
    }
  }
}

class _NativeResourceBatch {
  ({VapResourceDelegate? delegate})? _snapshot;
  final _pending = <VoidCallback>{};
  bool _disposed = false;

  VapResourceDelegate? snapshot(VapResourceDelegate? delegate) =>
      _disposed ? null : (_snapshot ??= (delegate: delegate)).delegate;

  Future<T?> resolve<T>(
    VapResource resource,
    Future<T?> Function(VapResource)? resolver,
  ) {
    if (resolver == null) return Future<T?>.value();
    final result = Completer<T?>();
    final pending = _pending;
    void cancel() => result.complete(null);
    pending.add(cancel);
    Future.sync(() => resolver(resource)).then(
      (value) {
        if (pending.remove(cancel)) result.complete(value);
      },
      onError: (Object error, StackTrace stack) {
        if (pending.remove(cancel)) result.completeError(error, stack);
      },
    );
    return result.future;
  }

  void finish() {
    _snapshot = null;
    for (final cancel in _pending) {
      cancel();
    }
    _pending.clear();
  }

  void dispose() {
    _disposed = true;
    finish();
  }
}

@internal
extension VapPlayerViewBinding on VapPlayerController {
  bool get usesSingleFrame => _singleFrame != null;

  Object? get singleFrameImage => _singleFrame?.run?.image;

  Widget buildSingleFrameView() {
    final playback = _singleFrame!;
    final run = playback.run;
    final image = run?.image;
    if (run == null || image == null) return const Align();

    final child = LayoutBuilder(
      builder: (context, constraints) => CustomPaint(
        foregroundPainter: _SingleFramePainter(playback, run),
        child: RawImage(
          image: image,
          width: constraints.hasBoundedWidth
              ? constraints.maxWidth
              : value.size.width,
          height: constraints.hasBoundedHeight
              ? constraints.maxHeight
              : value.size.height,
          fit: BoxFit.fill,
        ),
      ),
    );
    if (!value.isMix) return child;
    return Builder(
      builder: (context) => GestureDetector(
        onTapUp: (details) {
          if (playback.run != run) return;
          final size = context.size!;
          if (size.isEmpty) return;
          final displaySize = value.size;
          final local = details.localPosition;
          final resource = playback.frame.hitTest(
            Offset(
              local.dx * displaySize.width / size.width,
              local.dy * displaySize.height / size.height,
            ),
          );
          if (resource != null) _onEvent(VapResourceClickEvent(resource));
        },
        child: child,
      ),
    );
  }
}

/// Wraps [delegate] so each resource it receives carries its slot's size
/// from the animation's `vapc` config.
VapResourceDelegate _withSlotSizes(
  VapResourceDelegate delegate,
  VapMetadata metadata,
) {
  final Future<String?> Function(VapResource)? resolveText =
      delegate.resolveText;
  final Future<Uint8List?> Function(VapResource)? resolveImage =
      delegate.resolveImage;
  final resolveTextImage = delegate.resolveTextImage;
  return VapResourceDelegate(
    resolveTextImage: resolveTextImage == null
        ? null
        : (VapResource resource) =>
              resolveTextImage(metadata.withSlotSize(resource)),
    resolveText: resolveText == null
        ? null
        : (VapResource resource) =>
              resolveText(metadata.withSlotSize(resource)),
    resolveImage: resolveImage == null
        ? null
        : (VapResource resource) =>
              resolveImage(metadata.withSlotSize(resource)),
  );
}
