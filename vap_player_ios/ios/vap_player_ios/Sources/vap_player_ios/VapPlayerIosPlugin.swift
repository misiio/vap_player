import Flutter
import UIKit

/// iOS implementation of the vap_player plugin.
public final class VapPlayerIosPlugin: NSObject, FlutterPlugin {
  static let platformViewType = "app.misi/vap_player_ios"

  private var players: [Int64: VapPlayerInstance] = [:]
  private var nextPlayerId: Int64 = 1
  private var isShutDown = false
  private let messenger: FlutterBinaryMessenger
  private let flutterApi: VapResourceFlutterApi

  private init(messenger: FlutterBinaryMessenger) {
    self.messenger = messenger
    self.flutterApi = VapResourceFlutterApi(binaryMessenger: messenger)
    super.init()
  }

  public static func register(with registrar: FlutterPluginRegistrar) {
    let plugin = VapPlayerIosPlugin(messenger: registrar.messenger())
    IosVapPlayerApiSetup.setUp(binaryMessenger: plugin.messenger, api: plugin)
    registrar.register(
      VapPlatformViewFactory(playerLookup: { [weak plugin] playerId in
        plugin?.players[playerId]
      }),
      withId: platformViewType)
    registrar.publish(plugin)
  }

  public func detachFromEngine(for registrar: FlutterPluginRegistrar) {
    shutDown()
  }

  /// Shuts down VAP for this engine. Hosts can call this on the platform thread
  /// before forcing the engine to release its context.
  @objc public func shutDown() {
    guard !isShutDown else { return }
    isShutDown = true
    IosVapPlayerApiSetup.setUp(binaryMessenger: messenger, api: nil)
    disposeAllPlayers(notifyDart: false)
  }

  private func disposeAllPlayers(notifyDart: Bool) {
    let ownedPlayers = players.values
    players.removeAll()
    ownedPlayers.forEach { $0.dispose(notifyDart: notifyDart) }
  }
}

extension VapPlayerIosPlugin: IosVapPlayerApi {
  func initialize() throws {
    disposeAllPlayers(notifyDart: true)
  }

  func decodePackedFrame(path: String) throws -> FlutterStandardTypedData {
    guard !path.isEmpty else {
      throw PigeonError(
        code: "invalid_argument", message: "Expected a local video path.", details: nil)
    }

    do {
      let png = try autoreleasepool { try PackedFrameDecoder.decode(path: path) }
      return FlutterStandardTypedData(bytes: png)
    } catch {
      throw PigeonError(
        code: "decode_failed", message: "Could not decode the packed video frame.", details: nil)
    }
  }

  func create(options: PlatformCreationOptions) throws -> Int64 {
    let playerId = nextPlayerId
    nextPlayerId += 1
    players[playerId] = VapPlayerInstance(
      playerId: playerId,
      messenger: messenger,
      flutterApi: flutterApi,
      options: options)
    return playerId
  }

  func dispose(playerId: Int64) throws {
    players.removeValue(forKey: playerId)?.dispose()
  }
}
