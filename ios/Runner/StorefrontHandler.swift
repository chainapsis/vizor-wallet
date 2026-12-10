import Flutter
import StoreKit
import UIKit

/// Storefront belongs to this session, never to a wallet or a saved profile.
@MainActor
final class StorefrontHandler: NSObject, @preconcurrency FlutterStreamHandler {
  private var sink: FlutterEventSink?
  private var updatesTask: Task<Void, Never>?
  private var readTask: Task<Void, Never>?
  private var activeObserver: NSObjectProtocol?
  private var revision = 0

  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink)
    -> FlutterError?
  {
    close()
    sink = events
    activeObserver = NotificationCenter.default.addObserver(
      forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
    ) { [weak self] _ in
      Task { @MainActor [weak self] in self?.refresh() }
    }
    updatesTask = Task { @MainActor [weak self] in
      for await storefront in StoreKit.Storefront.updates {
        guard !Task.isCancelled else { return }
        self?.publish(storefront.countryCode)
      }
    }
    refresh()
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    close()
    return nil
  }

  func close() {
    revision += 1
    readTask?.cancel()
    readTask = nil
    updatesTask?.cancel()
    updatesTask = nil
    if let activeObserver {
      NotificationCenter.default.removeObserver(activeObserver)
    }
    activeObserver = nil
    sink = nil
  }

  private func refresh() {
    revision += 1
    let expectedRevision = revision
    readTask?.cancel()
    sink?(nil)
    readTask = Task { @MainActor [weak self] in
      let storefront = await StoreKit.Storefront.current
      guard !Task.isCancelled, let self, self.revision == expectedRevision else { return }
      self.publish(storefront?.countryCode)
    }
  }

  private func publish(_ countryCode: String?) {
    // A change supersedes any older asynchronous current-storefront read.
    revision += 1
    readTask?.cancel()
    readTask = nil
    sink?(countryCode)
  }
}
