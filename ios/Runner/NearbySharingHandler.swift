import Foundation
import UIKit

/// Provides system-owned proximity sharing. No BLE/UWB discovery is performed.
/// A captured item provider is revocable until it hands bytes to the system.
final class NearbySharingHandler {
  private let viewController: () -> UIViewController?
  private var revision = 0
  private var installed: UIActivityItemsConfiguration?
  private weak var installedController: UIViewController?
  private var observers: [NSObjectProtocol] = []

  init(viewController: @escaping () -> UIViewController?) {
    self.viewController = viewController
    for name in [UIApplication.didEnterBackgroundNotification,
                 UIApplication.protectedDataWillBecomeUnavailableNotification] {
      observers.append(NotificationCenter.default.addObserver(
        forName: name, object: nil, queue: .main
      ) { [weak self] _ in self?.clear() })
    }
  }

  deinit {
    for observer in observers { NotificationCenter.default.removeObserver(observer) }
  }

  var isSupported: Bool {
    if #available(iOS 17.0, *) { return true }
    return false
  }

  func clear() {
    revision += 1
    if let controller = installedController,
       let configuration = installed,
       controller.activityItemsConfiguration === configuration {
      controller.activityItemsConfiguration = nil
    }
    installed = nil
    installedController = nil
  }

  func setContent(uri: String?, title: String) throws {
    clear()
    guard isSupported, let uri else { return }
    let bytes = try PaymentRequestDocument.encode(uri: uri)
    guard let controller = viewController(), controller.activityItemsConfiguration == nil,
          UIApplication.shared.applicationState != .background,
          UIApplication.shared.isProtectedDataAvailable else { return }
    let generation = revision
    let lease = NearbySharingExport()
    let provider = NSItemProvider()
    provider.suggestedName = "vizor-request.\(PaymentRequestDocument.fileExtension)"
    provider.registerFileRepresentation(
      forTypeIdentifier: PaymentRequestDocument.typeIdentifier,
      fileOptions: [], visibility: .all
    ) { [weak self, lease] completion in
      // Foundation may load on a worker queue. Validate the generation and
      // materialize the small immutable file at one main-thread boundary.
      DispatchQueue.main.async {
        guard let self, generation == self.revision,
              UIApplication.shared.applicationState != .background,
              UIApplication.shared.isProtectedDataAvailable,
              self.installedController?.viewIfLoaded?.window != nil else {
          completion(nil, false, PaymentRequestDocument.Invalid.document)
          return
        }
        do { completion(try lease.materialize(bytes), false, nil) }
        catch { completion(nil, false, PaymentRequestDocument.Invalid.document) }
      }
      return nil
    }
    let configuration = UIActivityItemsConfiguration(itemProviders: [provider])
    configuration.supportedInteractions = [.share]
    configuration.metadataProvider = { key in key == .title ? title : nil }
    installed = configuration
    installedController = controller
    controller.activityItemsConfiguration = configuration
  }
}

/// Retained by the system's item provider; never delete a file while the
/// system is still using that provider. Only this private directory is removed.
private final class NearbySharingExport {
  private var directory: URL?
  func materialize(_ bytes: Data) throws -> URL {
    if let directory { return directory.appendingPathComponent("request.vizorrequest") }
    var dir = FileManager.default.temporaryDirectory
      .appendingPathComponent("vizor-request-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try dir.setResourceValues(values)
    let file = dir.appendingPathComponent("request.vizorrequest")
    do { try bytes.write(to: file, options: [.atomic, .completeFileProtection]) }
    catch { try? FileManager.default.removeItem(at: dir); throw error }
    directory = dir
    return file
  }
  deinit {
    if let directory { try? FileManager.default.removeItem(at: directory) }
  }
}
