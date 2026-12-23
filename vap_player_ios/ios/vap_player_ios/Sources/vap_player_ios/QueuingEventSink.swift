import Flutter
import Foundation

/// Buffers events until Dart subscribes. All access is on the platform thread.
final class QueuingEventSink<T>: NSObject, FlutterStreamHandler {
  private var delegate: FlutterEventSink?
  private var queue: [T] = []
  private var unregisterOnCancel: (() -> Void)?
  private(set) var isClosed = false

  func onListen(
    withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink
  ) -> FlutterError? {
    guard !isClosed else { return nil }
    delegate = events
    let buffered = queue
    queue.removeAll()
    for event in buffered {
      success(event)
    }
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    delegate = nil
    let unregister = unregisterOnCancel
    unregisterOnCancel = nil
    unregister?()
    return nil
  }

  func close(notifyDart: Bool, unregister: @escaping () -> Void) {
    guard !isClosed else { return }
    isClosed = true
    let subscriber = delegate
    delegate = nil
    queue.removeAll()
    if notifyDart, let subscriber {
      // EventChannel cancels its native subscription after receiving end-of-stream.
      unregisterOnCancel = unregister
      subscriber(FlutterEndOfEventStream)
    } else {
      unregister()
    }
  }

  func success(_ event: T) {
    guard !isClosed else { return }
    if let delegate {
      delegate(event)
    } else {
      queue.append(event)
    }
  }
}
