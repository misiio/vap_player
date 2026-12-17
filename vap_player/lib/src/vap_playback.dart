part of 'vap_player_controller.dart';

/// Metadata for content ready to display.
@immutable
class VapPlaybackInfo {
  /// Creates playback metadata.
  const VapPlaybackInfo({required this.size, this.duration});

  /// The authored display size in pixels.
  final Size size;

  /// The duration of one pass, when known.
  final Duration? duration;
}

/// The reason a playback run failed.
@immutable
class VapPlaybackFailure {
  /// Creates a playback failure.
  const VapPlaybackFailure({
    required this.kind,
    required this.cause,
    required this.stackTrace,
  });

  /// The category of the failure.
  final VapErrorKind kind;

  /// The underlying error or platform error event.
  final Object cause;

  /// The original stack trace if available.
  final StackTrace stackTrace;
}

/// Plays a VAP clip when mounted.
class VapPlayback extends StatefulWidget {
  /// Plays [file] when mounted. Change its path or the widget key to replay.
  const VapPlayback.file(
    File file, {
    super.key,
    this.fit = BoxFit.contain,
    this.muted = false,
    this.loop = false,
    this.allowLegacyVap = false,
    this.resources,
    this.onReady,
    this.onCompleted,
    this.onError,
  }) : _file = file,
       _asset = null,
       _network = null;

  /// Plays a bundled VAP asset, optionally from [package].
  const VapPlayback.asset(
    String name, {
    String? package,
    super.key,
    this.fit = BoxFit.contain,
    this.muted = false,
    this.loop = false,
    this.allowLegacyVap = false,
    this.resources,
    this.onReady,
    this.onCompleted,
    this.onError,
  }) : _file = null,
       _asset = (name, package),
       _network = null;

  /// Plays a network VAP clip using a snapshot of [headers].
  VapPlayback.network(
    Uri uri, {
    Map<String, String>? headers,
    super.key,
    this.fit = BoxFit.contain,
    this.muted = false,
    this.loop = false,
    this.allowLegacyVap = false,
    this.resources,
    this.onReady,
    this.onCompleted,
    this.onError,
  }) : _file = null,
       _asset = null,
       _network = VapNetworkSource(uri, headers);

  /// The original file passed to [VapPlayback.file].
  ///
  /// Throws a [StateError] for asset and network sources.
  File get file =>
      _file ?? (throw StateError('Only VapPlayback.file has a local file.'));

  final File? _file;
  final (String name, String? package)? _asset;
  final VapNetworkSource? _network;

  bool _hasSameSource(VapPlayback other) =>
      _file?.path == other._file?.path &&
      _asset == other._asset &&
      _network?.cacheKey == other._network?.cacheKey;

  /// How the animation fits in the supplied layout constraints.
  final BoxFit fit;

  /// Whether to mute audio from the start.
  final bool muted;

  /// Whether to repeat native playback or hold a still on screen.
  final bool loop;

  /// Enables playback of known legacy VAP files without a VAP config box.
  final bool allowLegacyVap;

  /// Supplies text and images for VAPX slots.
  ///
  /// Reuse the same delegate across equal rebuilds. Replacing it recomposes
  /// a still in place. Native playback snapshots it when it starts resolving
  /// the slots, and uses it for every slot in that pass.
  final VapResourceDelegate? resources;

  /// Called at most once per run when the content is ready to show.
  final ValueChanged<VapPlaybackInfo>? onReady;

  /// Called at most once per run after successful playback.
  final VoidCallback? onCompleted;

  /// Called at most once per run if playback fails.
  final ValueChanged<VapPlaybackFailure>? onError;

  @override
  State<VapPlayback> createState() => _VapPlaybackState();
}

class _VapPlaybackState extends State<VapPlayback> {
  late VapPlayerController _controller;
  late StreamSubscription<VapEvent> _events;
  VapPlaybackInfo? _pendingReady;
  VapPlaybackFailure? _failure;
  bool _ready = false;
  bool _visible = false;
  bool _playRequested = false;
  bool _terminal = false;
  bool _callbackScheduled = false;

  @override
  void initState() {
    super.initState();
    _startRun();
  }

  @override
  void didUpdateWidget(VapPlayback oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget._hasSameSource(oldWidget) ||
        oldWidget.muted != widget.muted ||
        oldWidget.allowLegacyVap != widget.allowLegacyVap) {
      _release();
      _startRun();
      return;
    }
    if (_failure != null) return;
    if (!identical(oldWidget.resources, widget.resources)) {
      _controller._resourceDelegate = widget.resources;
      if (_controller.usesSingleFrame) {
        unawaited(_controller.refreshResources());
      }
    }
    if (oldWidget.loop != widget.loop) {
      _changeLoop();
    }
  }

  bool _isCurrent(VapPlayerController controller) =>
      mounted && identical(controller, _controller);

  void _startRun() {
    _pendingReady = null;
    _failure = null;
    _ready = false;
    _terminal = false;
    _startAttempt();
  }

  void _startAttempt({({String path, VapMetadata? metadata})? preparedNative}) {
    _visible = false;
    _playRequested = false;
    _callbackScheduled = false;
    final options = VapPlayerOptions(
      viewType: VapViewType.textureView,
      mute: widget.muted,
      loop: widget.loop,
      enableOldVersion: widget.allowLegacyVap,
      enableFrameEvents: true,
      completeOnLastFrame: true,
    );
    final controller = _controller = switch (widget) {
      VapPlayback(_file: final file?) => VapPlayerController.file(
        file,
        options: options,
      ),
      VapPlayback(_asset: (final name, final package)) =>
        VapPlayerController.asset(name, package: package, options: options),
      _ => VapPlayerController.networkUrl(
        widget._network!.uri,
        options: options,
      ),
    };
    controller._resourceDelegate = widget.resources;
    controller.addListener(_readValue);
    _events = controller.events.listen(
      (event) {
        if (!_isCurrent(controller) || _terminal) return;
        switch (event) {
          case VapCompletedEvent():
            if (widget.loop) return;
            _terminal = true;
            _scheduleCallbacks();
          case VapDestroyedEvent():
            if (widget.loop &&
                defaultTargetPlatform == TargetPlatform.iOS &&
                !controller.usesSingleFrame) {
              setState(_restartNative);
            }
          case VapErrorEvent(:final kind):
            final failure = controller._stillFailure;
            _fail(
              controller,
              kind,
              failure?.cause ?? event,
              failure?.stackTrace ?? StackTrace.current,
            );
          default:
            break;
        }
      },
      onError: (Object error, StackTrace stack) =>
          _fail(controller, VapErrorKind.platform, error, stack),
    );
    unawaited(
      _initialize(controller, widget._file, widget._network, preparedNative),
    );
  }

  // iOS restarts on a repeat change. A new event stream keeps queued
  // events from stopping or revealing the replacement.
  void _restartNative() {
    final preparedNative = _controller._preparedNative;
    _release();
    _startAttempt(preparedNative: preparedNative);
  }

  void _changeLoop() {
    final controller = _controller;
    final repeatCount = widget.loop ? -1 : 0;
    if (!_playRequested) {
      controller._repeatCount = repeatCount;
      return;
    }
    final replay = _terminal || widget.loop && controller.value.isCompleted;
    if (replay) {
      _pendingReady = null;
      _ready = false;
      _visible = false;
      _terminal = false;
    }
    if (!controller.usesSingleFrame) {
      // A one-shot may have already committed its native stop. Enabling
      // looping needs a separate event stream even if that stop is pending.
      if (widget.loop || defaultTargetPlatform == TargetPlatform.iOS) {
        _restartNative();
        return;
      }
      // A queued Android frame may be from a prior iteration. The decoder's
      // own completion identifies when the active playback actually stops.
      controller._waitForNativeCompletion = true;
    }
    unawaited(_updateRepeatCount(controller, repeatCount, replay));
  }

  Future<void> _updateRepeatCount(
    VapPlayerController controller,
    int repeatCount,
    bool replay,
  ) async {
    try {
      await controller.setRepeatCount(repeatCount);
      if (replay && _isCurrent(controller) && !_terminal) {
        await controller.play();
      }
    } on Object catch (error, stack) {
      _fail(controller, VapErrorKind.platform, error, stack);
    }
  }

  Future<void> _initialize(
    VapPlayerController controller,
    File? file,
    VapNetworkSource? network,
    ({String path, VapMetadata? metadata})? preparedNative,
  ) async {
    try {
      await controller._initialize(
        preflight: true,
        preflightFile: file,
        networkSource: network,
        preparedNative: preparedNative,
      );
      if (_isCurrent(controller) && !_terminal) {
        if (!controller.usesSingleFrame) {
          controller._bindNativePlaybackResources();
        }
        _playRequested = true;
        await controller.play();
      }
    } on Object catch (error, stack) {
      _fail(
        controller,
        error is VapSourceUnsupported
            ? VapErrorKind.unsupported
            : VapErrorKind.platform,
        error,
        stack,
      );
    }
  }

  void _readValue() {
    if (_visible || _terminal || !_controller.value.isReady) return;
    setState(() {
      _visible = true;
      if (_ready) return;
      _ready = true;
      _pendingReady = VapPlaybackInfo(
        size: _controller.value.size,
        duration: _controller.duration,
      );
    });
    if (_pendingReady != null) _scheduleCallbacks();
  }

  void _fail(
    VapPlayerController controller,
    VapErrorKind kind,
    Object error,
    StackTrace stack,
  ) {
    if (!_isCurrent(controller) || _terminal) return;
    setState(() {
      _terminal = true;
      _failure = VapPlaybackFailure(
        kind: kind,
        cause: error,
        stackTrace: stack,
      );
    });
    _scheduleCallbacks();
    _release();
  }

  void _scheduleCallbacks() {
    if (_callbackScheduled) return;
    _callbackScheduled = true;
    final controller = _controller;
    final binding = WidgetsBinding.instance;
    void deliver() {
      if (!_isCurrent(controller)) return;
      final ready = _pendingReady;
      _pendingReady = null;
      final terminal = _terminal;
      final failure = _failure;
      _callbackScheduled = false;
      if (ready != null) widget.onReady?.call(ready);
      if (!terminal || !_isCurrent(controller)) return;
      if (failure != null) {
        widget.onError?.call(failure);
      } else {
        widget.onCompleted?.call();
      }
    }

    if (!binding.framesEnabled) {
      scheduleMicrotask(deliver);
      return;
    }
    binding.addPostFrameCallback((_) => deliver());
    binding.ensureVisualUpdate();
  }

  void _release() {
    _controller.removeListener(_readValue);
    unawaited(_events.cancel());
    unawaited(
      _controller.dispose().catchError((Object error, StackTrace stack) {
        FlutterError.reportError(
          FlutterErrorDetails(exception: error, stack: stack),
        );
      }),
    );
  }

  @override
  void dispose() {
    _release();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_failure != null) return const SizedBox.expand();
    return Opacity(
      opacity: _visible
          ? 1
          : defaultTargetPlatform == TargetPlatform.iOS
          ? 0.01
          : 0,
      child: VapPlayer(_controller, fit: widget.fit),
    );
  }
}
