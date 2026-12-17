import Flutter
import UIKit
import XCTest
@testable import vap_player_ios

class RunnerTests: XCTestCase {

  func testTextReplyFromTimerReturnsBeforeTimeout() {
    let timer = Timer(timeInterval: 0.005, repeats: false) { _ in }
    RunLoop.current.add(timer, forMode: .default)
    let start = ProcessInfo.processInfo.systemUptime

    VapPlayerInstance.waitForTextReply(timeout: 1) { !timer.isValid }

    XCTAssertFalse(timer.isValid)
    XCTAssertLessThan(ProcessInfo.processInfo.systemUptime - start, 0.5)
  }

  func testMissingTextReplyStopsAtDeadline() {
    let start = ProcessInfo.processInfo.systemUptime

    VapPlayerInstance.waitForTextReply(timeout: 0.05) { false }

    let elapsed = ProcessInfo.processInfo.systemUptime - start
    XCTAssertGreaterThanOrEqual(elapsed, 0.05)
    XCTAssertLessThan(elapsed, 0.5)
  }

  func testOldVersionCompatibilityError() {
    let error = VapPlayerInstance.oldVersionCompatibilityError(
      hasVapcBox: false,
      enableOldVersion: false)

    XCTAssertEqual(error?.errorType, 10005)
    XCTAssertEqual(error?.errorMsg, "0x5 parse config fail")
  }

  func testOldVersionCompatibilityAllowsExplicitlyEnabledFiles() {
    XCTAssertNil(
      VapPlayerInstance.oldVersionCompatibilityError(
        hasVapcBox: false,
        enableOldVersion: true))
  }

  func testOldVersionCompatibilityAllowsFilesWithVapcBox() {
    XCTAssertNil(
      VapPlayerInstance.oldVersionCompatibilityError(
        hasVapcBox: true,
        enableOldVersion: false))
  }
  @MainActor
  func testDisposeDropsQueuedPlaybackAndImageCallbacks() async throws {
    let messenger = RecordingMessenger()
    let player = VapPlayerInstance(
      playerId: 1, messenger: messenger,
      flutterApi: VapResourceFlutterApi(binaryMessenger: messenger),
      options: PlatformCreationOptions(enableFrameEvents: true))
    defer { player.dispose() }
    let events = eventChannel(1)
    try messenger.streamCall("listen", on: events)
    try player.setHasResourceDelegate(hasDelegate: true)

    player.vapWrap_viewDidStartPlayMP4(player.wrapView)
    XCTAssertNotNil(messenger.sent.first?.data)
    queuePlaybackCallback(for: player)

    var imageCompletions = 0
    player.vapWrapView_loadVapImage(withURL: "avatar", context: [:]) { image, error, _ in
      XCTAssertNil(image)
      XCTAssertNotNil(error)
      imageCompletions += 1
    }
    player.dispose()
    player.dispose()
    await drainMainQueue()

    XCTAssertEqual(imageCompletions, 1)
    XCTAssertEqual(messenger.sent.map(\.channel), [events, events])
    XCTAssertNil(messenger.sent.last?.data)
    try messenger.streamCall("cancel", on: events)
    XCTAssertFalse(messenger.hasHandler(for: events))
  }

  @MainActor
  func testDisposeCompletesInFlightImageOnceAndIgnoresLateReply() async throws {
    let messenger = RecordingMessenger()
    let player = VapPlayerInstance(
      playerId: 1, messenger: messenger,
      flutterApi: VapResourceFlutterApi(binaryMessenger: messenger),
      options: PlatformCreationOptions(enableFrameEvents: false))
    defer { player.dispose() }
    try player.setHasResourceDelegate(hasDelegate: true)
    var imageCompletions = 0
    player.vapWrapView_loadVapImage(withURL: "avatar", context: [:]) { image, error, _ in
      XCTAssertNil(image)
      XCTAssertNotNil(error)
      imageCompletions += 1
    }
    await drainMainQueue()
    let request = try XCTUnwrap(messenger.sent.first)
    XCTAssertTrue(request.channel.hasSuffix(".resolveImage"))
    XCTAssertEqual(imageCompletions, 0)

    player.dispose()
    XCTAssertEqual(imageCompletions, 1)
    request.reply?(MessagesPigeonCodec.shared.encode([nil] as [Any?]))
    XCTAssertEqual(imageCompletions, 1)
  }

  @MainActor
  func testSilentDisposalDropsQueuedPlaybackCallbackWithoutSendingEndOfStream() async throws {
    let messenger = RecordingMessenger()
    let player = VapPlayerInstance(
      playerId: 1, messenger: messenger,
      flutterApi: VapResourceFlutterApi(binaryMessenger: messenger),
      options: PlatformCreationOptions(enableFrameEvents: true))
    let events = eventChannel(1)
    try messenger.streamCall("listen", on: events)
    queuePlaybackCallback(for: player)

    player.dispose(notifyDart: false)
    await drainMainQueue()

    XCTAssertTrue(messenger.sent.isEmpty)
    XCTAssertFalse(messenger.hasHandler(for: events))
  }

  @MainActor
  func testEngineDetachSilentlyClosesOnlyItsOwnStreams() throws {
    let first = TestVapRegistrar()
    let second = TestVapRegistrar()
    VapPlayerIosPlugin.register(with: first)
    VapPlayerIosPlugin.register(with: second)
    let firstPlugin = try XCTUnwrap(first.published as? VapPlayerIosPlugin)
    let secondPlugin = try XCTUnwrap(second.published as? VapPlayerIosPlugin)
    let options = PlatformCreationOptions(enableFrameEvents: false)
    let firstId = try firstPlugin.create(options: options)
    let secondId = try secondPlugin.create(options: options)
    try first.messages.streamCall("listen", on: eventChannel(firstId))
    try second.messages.streamCall("listen", on: eventChannel(secondId))

    let registered: FlutterPlugin = firstPlugin
    registered.detachFromEngine?(for: first)
    registered.detachFromEngine?(for: first)

    XCTAssertFalse(first.messages.hasHandler(for: eventChannel(firstId)))
    XCTAssertTrue(first.messages.sent.isEmpty)
    XCTAssertTrue(second.messages.hasHandler(for: eventChannel(secondId)))
    try secondPlugin.dispose(playerId: secondId)
    XCTAssertEqual(second.messages.sent.map(\.channel), [eventChannel(secondId)])
    try second.messages.streamCall("cancel", on: eventChannel(secondId))
  }

  @MainActor
  private func queuePlaybackCallback(for player: VapPlayerInstance) {
    let workerFinished = DispatchSemaphore(value: 0)
    let callback = DispatchWorkItem {
      player.vapWrap_viewDidStartPlayMP4(player.wrapView)
      workerFinished.signal()
    }
    DispatchQueue.global().async(execute: callback)
    XCTAssertEqual(workerFinished.wait(timeout: .now() + 2), .success)
  }

  private func eventChannel(_ playerId: Int64) -> String {
    "dev.flutter.pigeon.vap_player_ios.VapEventChannelApi.vapEvents.\(playerId)"
  }

  @MainActor
  private func drainMainQueue() async {
    await withCheckedContinuation { continuation in
      DispatchQueue.main.async { continuation.resume() }
    }
  }
}

private final class RecordingMessenger: NSObject, FlutterBinaryMessenger {
  struct Message {
    let channel: String
    let data: Data?
    let reply: FlutterBinaryReply?
  }

  private var handlers: [String: FlutterBinaryMessageHandler] = [:]
  private var connections: [FlutterBinaryMessengerConnection: String] = [:]
  private var nextConnection: FlutterBinaryMessengerConnection = 1
  private(set) var sent: [Message] = []

  func send(onChannel channel: String, message: Data?) {
    send(onChannel: channel, message: message, binaryReply: nil)
  }

  func send(onChannel channel: String, message: Data?, binaryReply callback: FlutterBinaryReply?) {
    sent.append(Message(channel: channel, data: message, reply: callback))
  }

  func setMessageHandlerOnChannel(
    _ channel: String, binaryMessageHandler handler: FlutterBinaryMessageHandler?
  ) -> FlutterBinaryMessengerConnection {
    handlers[channel] = handler
    let connection = nextConnection
    nextConnection += 1
    connections[connection] = channel
    return connection
  }

  func cleanUpConnection(_ connection: FlutterBinaryMessengerConnection) {
    if let channel = connections.removeValue(forKey: connection) {
      handlers[channel] = nil
    }
  }

  func hasHandler(for channel: String) -> Bool {
    handlers[channel] != nil
  }

  func streamCall(_ method: String, on channel: String) throws {
    let handler = try XCTUnwrap(handlers[channel], "No handler for \(channel)")
    let call = FlutterMethodCall(methodName: method, arguments: nil)
    handler(messagesPigeonMethodCodec.encode(call)) { _ in }
  }
}

private final class TestVapRegistrar: NSObject, FlutterPluginRegistrar {
  let messages = RecordingMessenger()
  @objc let engineIdentifier: Int64 = 0
  var published: NSObject?
  var viewController: UIViewController? { nil }

  func messenger() -> FlutterBinaryMessenger { messages }
  func textures() -> FlutterTextureRegistry { fatalError("VAP uses a platform view") }
  func register(_ factory: FlutterPlatformViewFactory, withId factoryId: String) {}
  func register(
    _ factory: FlutterPlatformViewFactory, withId factoryId: String,
    gestureRecognizersBlockingPolicy: FlutterPlatformViewGestureRecognizersBlockingPolicy
  ) {}
  func publish(_ value: NSObject) { published = value }
  func addApplicationDelegate(_ delegate: FlutterPlugin) {}
  func addSceneDelegate(_ delegate: FlutterSceneLifeCycleDelegate) {}
  func addMethodCallDelegate(_ delegate: FlutterPlugin, channel: FlutterMethodChannel) {}
  func lookupKey(forAsset asset: String) -> String { asset }
  func lookupKey(forAsset asset: String, fromPackage package: String) -> String { asset }
  func valuePublished(byPlugin pluginKey: String) -> NSObject? { published }
}
