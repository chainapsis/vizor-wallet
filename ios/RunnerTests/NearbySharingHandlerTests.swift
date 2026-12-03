import UIKit
import XCTest
@testable import Runner

final class NearbySharingHandlerTests: XCTestCase {
  func testDisableAndDeviceLockRemoveTheConfiguration() {
    let done = expectation(description: "main thread")
    DispatchQueue.main.async {
      let controller = UIViewController()
      let handler = NearbySharingHandler { controller }
      do {
        try handler.setContent(uri: "zcash:u1receiver", title: "Request")
        XCTAssertNotNil(controller.activityItemsConfiguration)
        handler.clear()
        XCTAssertNil(controller.activityItemsConfiguration)
        try handler.setContent(uri: "zcash:u1receiver", title: "Request")
        NotificationCenter.default.post(name: UIApplication.protectedDataWillBecomeUnavailableNotification, object: nil)
        XCTAssertNil(controller.activityItemsConfiguration)
      } catch { XCTFail("Valid request failed to configure") }
      done.fulfill()
    }
    waitForExpectations(timeout: 5)
  }

  func testOldProviderCannotLoadAfterReplacement() {
    let done = expectation(description: "revoked provider")
    DispatchQueue.main.async {
      let controller = UIViewController()
      let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
      window.rootViewController = controller
      window.isHidden = false
      let handler = NearbySharingHandler { controller }
      do {
        try handler.setContent(uri: "zcash:u1old", title: "Request")
        guard let configuration = controller.activityItemsConfiguration,
              let provider = configuration.itemProvidersForActivityItemsConfiguration.first else {
          XCTFail("Missing sharing provider"); done.fulfill(); return
        }
        try handler.setContent(uri: "zcash:u1new", title: "Request")
        provider.loadFileRepresentation(forTypeIdentifier: PaymentRequestDocument.typeIdentifier) { url, error in
          withExtendedLifetime(handler) {
            XCTAssertNil(url)
            XCTAssertNotNil(error)
            DispatchQueue.main.async { window.isHidden = true; done.fulfill() }
          }
        }
      } catch { XCTFail("Valid request failed to configure"); done.fulfill() }
    }
    waitForExpectations(timeout: 5)
  }

  func testCurrentProviderExportsTheExactRequest() {
    let done = expectation(description: "current provider")
    DispatchQueue.main.async {
      let controller = UIViewController()
      let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
      window.rootViewController = controller
      window.isHidden = false
      let handler = NearbySharingHandler { controller }
      let uri = "zcash:u1receiver?amount=0.12345678&memo=SGVsbG8"
      do {
        try handler.setContent(uri: uri, title: "Request")
        guard let provider = controller.activityItemsConfiguration?.itemProvidersForActivityItemsConfiguration.first else {
          XCTFail("Missing sharing provider"); done.fulfill(); return
        }
        provider.loadFileRepresentation(forTypeIdentifier: PaymentRequestDocument.typeIdentifier) { url, error in
          withExtendedLifetime(handler) {
            XCTAssertNil(error)
            if let url {
              XCTAssertEqual(try? PaymentRequestDocument.decode(Data(contentsOf: url)), uri)
            } else { XCTFail("Missing exported file") }
            DispatchQueue.main.async { window.isHidden = true; done.fulfill() }
          }
        }
      } catch { XCTFail("Valid request failed to configure"); done.fulfill() }
    }
    waitForExpectations(timeout: 5)
  }
}

final class IncomingPaymentRequestFileTests: XCTestCase {
  func testDocumentAndLinkOrderAndInvalidFileNotice() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let valid = dir.appendingPathComponent("valid.vizorrequest")
    let invalid = dir.appendingPathComponent("invalid.vizorrequest")
    let uri = "zcash:u1receiver?amount=0.00000001"
    try PaymentRequestDocument.encode(uri: uri).write(to: valid)
    try Data("not a payment request".utf8).write(to: invalid)
    let link = "zcash:u1later?amount=2"
    let done = expectation(description: "ordered document intake")
    DispatchQueue.main.async {
      let bridge = IncomingUriChannelBridge()
      XCTAssertTrue(bridge.handle(urls: [valid]))
      XCTAssertTrue(bridge.handle(urls: [URL(string: link)!]))
      XCTAssertTrue(bridge.handle(urls: [invalid]))
      var received: [Any] = []
      let deadline = Date().addingTimeInterval(3)
      func collect() {
        received.append(contentsOf: bridge.takePendingEvents())
        if received.count >= 3 || Date() >= deadline {
          XCTAssertEqual(received.count, 3)
          XCTAssertEqual((received.first as? [String: String])?["requestFileUri"], uri)
          XCTAssertEqual(received[1] as? String, link)
          XCTAssertEqual((received.last as? [String: Bool])?["invalidRequestFile"], true)
          done.fulfill()
        } else {
          DispatchQueue.main.asyncAfter(deadline: .now() + 0.01, execute: collect)
        }
      }
      collect()
    }
    waitForExpectations(timeout: 5)
  }
}
