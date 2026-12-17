import Flutter
import QGVAPlayer
import UIKit

/// A QGVAPWrapView that reports window attachment, so playback requested
/// before the platform view is mounted can be deferred until rendering is
/// actually possible (the VAP Metal view stops when detached from a window).
final class VapWrapView: QGVAPWrapView {
  var onDidMoveToWindow: (() -> Void)?

  override func didMoveToWindow() {
    super.didMoveToWindow()
    if window != nil {
      onDidMoveToWindow?()
    }
  }
}

/// A single VAP player: owns the native wrap view, bridges commands from
/// Dart and delegate callbacks back to Dart.
final class VapPlayerInstance: NSObject {
  private static let fetchTimeout: TimeInterval = 5.0
  private static let parseConfigErrorType: Int64 = 10005
  private static let parseConfigErrorMessage = "0x5 parse config fail"

  let playerId: Int64
  let wrapView: VapWrapView

  private let messenger: FlutterBinaryMessenger
  private let flutterApi: VapResourceFlutterApi
  private let enableFrameEvents: Bool
  private let eventChannel: FlutterEventChannel
  private let eventSink = QueuingEventSink<PlatformVapEvent>()

  private var hasResourceDelegate = false
  private var mute = false
  private var repeatCount: Int64 = 0
  private var enableOldVersion = false
  private var pendingPlay: PlatformPlayOptions?
  private var pendingImages: [UUID: (UIImage?, NSError?) -> Void] = [:]
  private var activePlay: PlatformPlayOptions?
  private var restartingForRepeatCount = false
  private var startRequest = 0

  init(
    playerId: Int64,
    messenger: FlutterBinaryMessenger,
    flutterApi: VapResourceFlutterApi,
    options: PlatformCreationOptions
  ) {
    self.playerId = playerId
    self.messenger = messenger
    self.flutterApi = flutterApi
    self.enableFrameEvents = options.enableFrameEvents
    self.wrapView = VapWrapView()
    self.eventChannel = FlutterEventChannel(
      name: "dev.flutter.pigeon.vap_player_ios.VapEventChannelApi.vapEvents.\(playerId)",
      binaryMessenger: messenger, codec: messagesPigeonMethodCodec)
    super.init()

    wrapView.autoDestoryAfterFinish = false
    wrapView.onDidMoveToWindow = { [weak self] in
      guard let self = self, let pending = self.pendingPlay else { return }
      self.pendingPlay = nil
      self.doPlay(pending)
    }
    wrapView.addVapTapGesture { [weak self] _, insideSource, source in
      guard let self = self, insideSource,
        let info = source?.sourceInfo
      else { return }
      self.sendEvent(ResourceClickedEvent(resource: Self.toPlatform(info)))
    }

    VapPlayerInstanceApiSetup.setUp(
      binaryMessenger: messenger, api: self,
      messageChannelSuffix: String(playerId))

    eventChannel.setStreamHandler(eventSink)
  }

  func dispose(notifyDart: Bool = true) {
    guard !eventSink.isClosed else { return }
    eventSink.close(notifyDart: notifyDart) { [eventChannel] in
      eventChannel.setStreamHandler(nil)
    }
    VapPlayerInstanceApiSetup.setUp(
      binaryMessenger: messenger, api: nil,
      messageChannelSuffix: String(playerId))

    startRequest += 1
    pendingPlay = nil
    activePlay = nil
    restartingForRepeatCount = false
    wrapView.onDidMoveToWindow = nil
    let cancelledImages = pendingImages.values
    pendingImages.removeAll()
    for finish in cancelledImages {
      finish(nil, Self.resourceError(-5, "Player disposed"))
    }
    wrapView.stopHWDMP4()
  }

  private func sendEvent(_ event: PlatformVapEvent) {
    let deliver = { [weak self] in
      guard let self else { return }
      if !self.restartingForRepeatCount || event is ResourceClickedEvent {
        self.eventSink.success(event)
      }
    }
    if Thread.isMainThread {
      deliver()
    } else {
      DispatchQueue.main.async(execute: deliver)
    }
  }

  private func doPlay(_ options: PlatformPlayOptions) {
    startRequest += 1
    let request = startRequest
    DispatchQueue.main.async { [weak self] in
      guard let self, !self.eventSink.isClosed, self.startRequest == request else { return }
      if self.restartingForRepeatCount {
        self.activePlay = options
        return
      }
      let view = self.wrapView
      // QGVAPWrapView positions its inner VAPView by dividing by the size
      // from the vapc config; for files without one the config model is
      // nil and aspectFit/aspectFill produce a NaN frame, which crashes
      // with CALayerInvalidGeometry. Fall back to scaleToFill (a no-op in
      // the wrap view's layout) for such files.
      let hasVapcBox = Self.fileHasVapcBox(options.path)
      let fileExists = FileManager.default.fileExists(atPath: options.path)
      if fileExists,
        let error = Self.oldVersionCompatibilityError(
          hasVapcBox: hasVapcBox,
          enableOldVersion: options.enableOldVersion)
      {
        self.sendEvent(error)
      }
      // Flutter sizes the platform view for fit/cover. The native renderer
      // should always fill that surface; QGVAPWrapView cannot calculate an
      // aspect mode for V1 because its vapc config model is nil.
      view.contentMode = QGVAPWrapViewContentMode.scaleToFill
      // setMute also creates the inner VAPView, which enableOldVersion
      // must be applied to before playback parses the file.
      view.setMute(self.mute)
      if let inner = view.value(forKey: "vapView") as? UIView {
        if options.enableOldVersion {
          inner.enableOldVersion(true)
        }
        // The wrap view's scaleToFill layout case is a no-op.
        inner.frame = view.bounds
        inner.autoresizingMask = [.flexibleWidth, .flexibleHeight]
      }
      self.activePlay = fileExists ? options : nil
      view.playHWDMP4(
        options.path,
        repeatCount: Int(self.repeatCount),
        delegate: self)
    }
  }

  static func oldVersionCompatibilityError(
    hasVapcBox: Bool,
    enableOldVersion: Bool
  ) -> FailedEvent? {
    guard !hasVapcBox && !enableOldVersion else { return nil }
    return FailedEvent(
      errorType: parseConfigErrorType,
      errorMsg: parseConfigErrorMessage)
  }

  /// Scans the top-level MP4 boxes of the file for a `vapc` box.
  private static func fileHasVapcBox(_ path: String) -> Bool {
    guard let handle = FileHandle(forReadingAtPath: path) else { return false }
    defer { handle.closeFile() }
    let fileSize = handle.seekToEndOfFile()

    func bigEndian(_ data: Data, _ range: Range<Int>) -> UInt64 {
      data.subdata(in: range).reduce(0) { ($0 << 8) | UInt64($1) }
    }

    var offset: UInt64 = 0
    while offset + 8 <= fileSize {
      handle.seek(toFileOffset: offset)
      let header = handle.readData(ofLength: 16)
      guard header.count >= 8 else { return false }
      if header.subdata(in: 4..<8) == Data("vapc".utf8) { return true }
      var boxSize = bigEndian(header, 0..<4)
      if boxSize == 1 {
        guard header.count >= 16 else { return false }
        boxSize = bigEndian(header, 8..<16)
      } else if boxSize == 0 {
        return false  // Box extends to the end of the file.
      }
      guard boxSize >= 8 else { return false }
      offset += boxSize
    }
    return false
  }

  private static func toPlatform(_ info: QGVAPSourceInfo) -> PlatformVapResource {
    let isImage =
      info.type == QGAGAttachmentSourceType.imgUrl
      || info.type == QGAGAttachmentSourceType.img
    return PlatformVapResource(
      id: info.contentTag,
      type: isImage ? .image : .text,
      tag: info.contentTag)
  }
}

// MARK: - VapPlayerInstanceApi (called from Dart on the platform thread)

extension VapPlayerInstance: VapPlayerInstanceApi {
  func play(options: PlatformPlayOptions) throws {
    mute = options.mute
    repeatCount = options.repeatCount
    if restartingForRepeatCount {
      activePlay = options
      return
    }
    if wrapView.window == nil {
      // Platform view not mounted yet; start once it is in a window.
      startRequest += 1
      pendingPlay = options
      return
    }
    doPlay(options)
  }

  func stop() throws {
    startRequest += 1
    pendingPlay = nil
    restartingForRepeatCount = false
    DispatchQueue.main.async { [weak self] in
      guard let self, !self.eventSink.isClosed else { return }
      self.wrapView.stopHWDMP4()
    }
  }

  func pause() throws {
    DispatchQueue.main.async { [weak self] in
      guard let self, !self.eventSink.isClosed else { return }
      self.wrapView.pauseHWDMP4()
    }
  }

  func resume() throws {
    DispatchQueue.main.async { [weak self] in
      guard let self, !self.eventSink.isClosed else { return }
      self.wrapView.resumeHWDMP4()
    }
  }

  func setMute(mute: Bool) throws {
    self.mute = mute
    DispatchQueue.main.async { [weak self] in
      guard let self, !self.eventSink.isClosed else { return }
      self.wrapView.setMute(mute)
    }
  }

  func setRepeatCount(repeatCount: Int64) throws {
    guard self.repeatCount != repeatCount else { return }
    self.repeatCount = repeatCount
    guard activePlay != nil, !restartingForRepeatCount else { return }
    // QGVAPlayer accepts a repeat count when starting an animation.
    restartingForRepeatCount = true
    wrapView.stopHWDMP4()
  }

  func setHasResourceDelegate(hasDelegate: Bool) throws {
    hasResourceDelegate = hasDelegate
  }
}

// MARK: - VAPWrapViewDelegate (callbacks arrive on a background queue)

extension VapPlayerInstance: VAPWrapViewDelegate {
  func vapWrap_viewshouldStartPlayMP4(
    _ container: UIView, config: QGVAPConfigModel
  ) -> Bool {
    if let info = config.info {
      sendEvent(
        ConfigReadyEvent(
          width: Int64(info.size.width),
          height: Int64(info.size.height),
          videoWidth: Int64(info.videoSize.width),
          videoHeight: Int64(info.videoSize.height),
          frameCount: Int64(info.framesCount),
          fps: Int64(info.fps),
          isMix: info.isMerged))
    }
    return true
  }

  func vapWrap_viewDidStartPlayMP4(_ container: UIView) {
    sendEvent(StartedEvent())
  }

  func vapWrap_viewDidPlayMP4(
    at frame: QGMP4AnimatedImageFrame, view container: UIView
  ) {
    if enableFrameEvents {
      sendEvent(FrameRenderedEvent(frameIndex: Int64(frame.frameIndex)))
    }
  }

  // viewDidFinishPlayMP4 fires once per loop iteration; the definitive
  // end of playback (all repeats done, or an explicit stop) is
  // viewDidStopPlayMP4, so completion is reported from there.
  func vapWrap_viewDidStopPlayMP4(
    _ lastFrameIndex: Int, view container: UIView
  ) {
    DispatchQueue.main.async { [weak self] in
      guard let self, !self.eventSink.isClosed else { return }
      let active = self.activePlay
      self.activePlay = nil
      if self.restartingForRepeatCount, let active = active {
        self.restartingForRepeatCount = false
        if self.wrapView.window == nil {
          self.pendingPlay = active
        } else {
          self.doPlay(active)
        }
        return
      }
      self.sendEvent(CompletedEvent())
      self.sendEvent(DestroyedEvent())
    }
  }

  func vapWrap_viewDidFailPlayMP4(_ error: Error) {
    let nsError = error as NSError
    sendEvent(
      FailedEvent(
        errorType: Int64(nsError.code),
        errorMsg: nsError.localizedDescription))
  }

  func vapWrapview_content(
    forVapTag tag: String, resource info: QGVAPSourceInfo
  ) -> String {
    guard !eventSink.isClosed else { return "" }
    let isImage =
      info.type == QGAGAttachmentSourceType.imgUrl
      || info.type == QGAGAttachmentSourceType.img
    if isImage {
      // Pass the tag through so loadVapImageWithURL is invoked with it
      // and the image can be fetched from Dart.
      return tag
    }
    guard hasResourceDelegate else { return "" }
    var answer = ""
    var finished = false
    flutterApi.resolveText(
      playerId: self.playerId,
      resource: Self.toPlatform(info)
    ) { result in
      if case .success(let text) = result, let text = text {
        answer = text
      }
      finished = true
    }
    Self.waitForTextReply(timeout: Self.fetchTimeout) { finished || eventSink.isClosed }
    return eventSink.isClosed ? "" : answer
  }

  // QGVAP asks synchronously on main, where Flutter also delivers the reply.
  // A timer can deliver it without ending the run loop pass. Recheck within
  // one 120 Hz frame instead of sleeping until the full request deadline.
  static func waitForTextReply(timeout: TimeInterval, finished: () -> Bool) {
    let deadline = ProcessInfo.processInfo.systemUptime + timeout
    while !finished() {
      let remaining = deadline - ProcessInfo.processInfo.systemUptime
      guard remaining > 0 else { break }
      CFRunLoopRunInMode(.defaultMode, min(remaining, 1.0 / 120), true)
    }
  }

  func vapWrapView_loadVapImage(
    withURL urlStr: String,
    context: [AnyHashable: Any],
    completion completionBlock: @escaping VAPImageCompletionBlock
  ) {
    DispatchQueue.main.async { [weak self] in
      guard let self, !self.eventSink.isClosed else {
        completionBlock(nil, Self.resourceError(-5, "Player disposed"), urlStr)
        return
      }
      guard self.hasResourceDelegate else {
        completionBlock(nil, Self.resourceError(-1, "No resource delegate"), urlStr)
        return
      }

      let requestID = UUID()
      self.pendingImages[requestID] = { image, error in
        completionBlock(image, error, urlStr)
      }
      self.flutterApi.resolveImage(
        playerId: self.playerId,
        resource: PlatformVapResource(id: urlStr, type: .image, tag: urlStr)
      ) { [weak self] result in
        guard let finish = self?.pendingImages.removeValue(forKey: requestID) else { return }
        switch result {
        case .success(let data):
          if let data, let image = UIImage(data: data.data) {
            finish(image, nil)
          } else {
            finish(nil, Self.resourceError(-2, "No image for tag \(urlStr)"))
          }
        case .failure(let error):
          finish(nil, Self.resourceError(-3, error.message ?? "resolveImage failed"))
        }
      }
      DispatchQueue.main.asyncAfter(deadline: .now() + Self.fetchTimeout) { [weak self] in
        let finish = self?.pendingImages.removeValue(forKey: requestID)
        finish?(nil, Self.resourceError(-4, "resolveImage timed out"))
      }
    }
  }

  private static func resourceError(_ code: Int, _ message: String) -> NSError {
    NSError(domain: "vap_player_ios", code: code, userInfo: [NSLocalizedDescriptionKey: message])
  }
}
