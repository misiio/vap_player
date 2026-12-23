part of 'vap_player_controller.dart';

const _decodeError = 10004;
const _configError = 10005;
const _frameWait = Duration(milliseconds: 100);

class _SingleFramePlayback {
  _SingleFramePlayback(this.controller, this.frame);

  final VapPlayerController controller;
  final SingleFrame frame;

  late final Duration? duration = _displayDuration();

  Duration? _displayDuration() {
    final authored = frame.duration;
    if (authored == null) return null;
    final fps = controller.options.fps;
    return fps != null && fps > 0
        ? Duration(microseconds: (Duration.microsecondsPerSecond / fps).ceil())
        : authored;
  }

  Future<Uint8List>? _packedPng;
  _SingleFrameRun? run;

  void play() {
    disposeRun();
    controller._stillFailure = null;
    final next = run = _SingleFrameRun();
    controller.value = controller.value.copyWith(
      isPlaying: false,
      isReady: false,
      isCompleted: false,
      errorDescription: null,
    );
    unawaited(_compose(next));
  }

  Future<void> refreshResources() async {
    final current = run;
    if (current == null || !controller.value.isMix) return;
    await _compose(current);
  }

  Future<void> _compose(_SingleFrameRun current) async {
    current.cancelComposition?.complete();
    final delegate = controller._resourceDelegate;
    final cancellation = current.cancelComposition = delegate == null
        ? null
        : Completer<void>();
    final revision = ++current.composition;
    bool isCurrent() => run == current && current.composition == revision;

    var errorCode = _configError;
    try {
      if (duration == null) {
        throw const FormatException('Invalid single-frame VAP metadata');
      }
      errorCode = _decodeError;
      final packed = await (_packedPng ??= _decode());
      if (!isCurrent()) return;
      final image = await frame.compose(
        packed,
        delegate,
        isCurrent,
        cancelled: cancellation?.future,
      );
      if (!isCurrent()) {
        image.dispose();
        return;
      }

      final previous = current.image;
      current.image = image;
      previous?.dispose();
      if (previous == null) {
        final value = controller.value;
        controller._onEvent(
          VapConfigReadyEvent(
            width: value.size.width.toInt(),
            height: value.size.height.toInt(),
            videoWidth: value.videoSize.width.toInt(),
            videoHeight: value.videoSize.height.toInt(),
            frameCount: 1,
            fps: value.fps,
            isMix: value.isMix,
          ),
        );
        _start(current);
      } else {
        controller.value = controller.value.copyWith();
      }
    } on Object catch (error, stack) {
      if (!isCurrent()) return;
      controller._stillFailure = VapPlaybackFailure(
        kind: VapErrorKind.decode,
        cause: error,
        stackTrace: stack,
      );
      disposeRun();
      controller._onEvent(
        VapErrorEvent(
          code: errorCode,
          message: '$error',
          kind: VapErrorKind.decode,
        ),
      );
    } finally {
      if (identical(current.cancelComposition, cancellation)) {
        current.cancelComposition = null;
      }
    }
  }

  Future<Uint8List> _decode() async {
    try {
      return await Future<Uint8List>.sync(
        () => _platform.decodePackedFrame(controller._localPath!),
      );
    } on Object {
      _packedPng = null;
      rethrow;
    }
  }

  void _start(_SingleFrameRun current) {
    if (run != current || current.paused || current.image == null) return;
    if (!current.started) {
      current.started = true;
      controller._onEvent(const VapStartedEvent());
      if (run != current) return;
      if (controller.options.enableFrameEvents) {
        controller._onEvent(const VapFrameEvent(0));
      }
    }
    _scheduleVisibleTime(current);
  }

  void _scheduleVisibleTime(_SingleFrameRun current) {
    if (run != current || !current.started || current.paused) return;
    if (controller._repeatCount >= 0) _startTimer(current);
  }

  void didPaint(_SingleFrameRun current) {
    if (run != current || current.painted) return;
    current.painted = true;
    current.cancelTimer();
    current.elapsed = Duration.zero;
    _scheduleVisibleTime(current);
  }

  void _startTimer(_SingleFrameRun current) {
    if (current.timer != null) return;
    final remaining =
        duration! * (controller._repeatCount + 1) - current.elapsed;
    final stopwatch = current.painted
        ? WidgetsBinding.instance.samplingClock.stopwatch()
        : Stopwatch();
    current.clock = stopwatch..start();

    late Timer timer;
    void complete() {
      if (run == current && current.timer == timer) stop();
    }

    timer = current.timer = Timer(remaining, () {
      final binding = WidgetsBinding.instance;
      if (!binding.framesEnabled || !binding.hasScheduledFrame) {
        complete();
        return;
      }
      timer = current.timer = Timer(_frameWait, complete);
      binding.addPostFrameCallback((_) => scheduleMicrotask(complete));
    });
  }

  void repeatCountChanged() {
    final current = run;
    if (current == null) return;
    current.suspendTimer();
    if (controller._repeatCount < 0) current.elapsed = Duration.zero;
    _scheduleVisibleTime(current);
  }

  void pause() {
    final current = run;
    if (current == null || current.paused) return;
    current.paused = true;
    current.suspendTimer();
    if (current.started) {
      controller.value = controller.value.copyWith(isPlaying: false);
    }
  }

  void resume() {
    final current = run;
    if (current == null || !current.paused) return;
    current.paused = false;
    if (current.started) {
      controller.value = controller.value.copyWith(isPlaying: true);
    }
    _start(current);
  }

  void stop() {
    if (run == null) return;
    disposeRun();
    controller._onEvent(const VapCompletedEvent());
  }

  void disposeRun() {
    final previous = run;
    run = null;
    previous?.cancelComposition?.complete();
    previous?.cancelTimer();
    previous?.image?.dispose();
  }
}

class _SingleFrameRun {
  ui.Image? image;
  Duration elapsed = Duration.zero;
  Stopwatch? clock;
  Timer? timer;
  Completer<void>? cancelComposition;
  int composition = 0;
  bool started = false;
  bool paused = false;
  bool painted = false;

  void suspendTimer() {
    if (clock case final stopwatch?) elapsed += stopwatch.elapsed;
    cancelTimer();
  }

  void cancelTimer() {
    timer?.cancel();
    timer = null;
    clock?.stop();
    clock = null;
  }
}

class _SingleFramePainter extends CustomPainter {
  const _SingleFramePainter(this.playback, this.run);

  final _SingleFramePlayback playback;
  final _SingleFrameRun run;

  @override
  void paint(Canvas canvas, Size size) {
    if (run.painted || size.isEmpty) return;
    WidgetsBinding.instance.addPostFrameCallback((_) => playback.didPaint(run));
  }

  @override
  bool shouldRepaint(_SingleFramePainter oldDelegate) => oldDelegate.run != run;
}
