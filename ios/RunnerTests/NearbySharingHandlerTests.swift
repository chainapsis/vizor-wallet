import UIKit
import XCTest
@testable import Runner

@MainActor
final class NearbySharingHandlerTests: XCTestCase {
  func testDisableAndDeviceLockRemoveTheConfiguration() throws {
    let controller = UIViewController()
    let handler = NearbySharingHandler { controller }
    try handler.setOffer(uri: "zcash:u1receiver", title: "Request", token: "first")
    XCTAssertNotNil(controller.activityItemsConfiguration)
    handler.clear()
    XCTAssertNil(controller.activityItemsConfiguration)
    try handler.setOffer(uri: "zcash:u1receiver", title: "Request", token: "second")
    NotificationCenter.default.post(name: UIApplication.protectedDataWillBecomeUnavailableNotification, object: nil)
    XCTAssertNil(controller.activityItemsConfiguration)
  }

  func testRegistersActivityWithoutExportingPaymentFile() throws {
    let controller = UIViewController()
    let handler = NearbySharingHandler { controller }
    try handler.setOffer(uri: "zcash:u1receiver?amount=0.12345678", title: "Share", token: "offer")
    let provider = try XCTUnwrap(controller.activityItemsConfiguration?.itemProvidersForActivityItemsConfiguration.first)
    XCTAssertFalse(provider.registeredTypeIdentifiers.isEmpty)
    XCTAssertFalse(provider.hasItemConformingToTypeIdentifier(PaymentRequestDocument.typeIdentifier))
    XCTAssertFalse(provider.hasItemConformingToTypeIdentifier("public.file-url"))
  }

  func testReceiveOnlyAndRevocationAreDifferent() throws {
    let controller = UIViewController()
    let handler = NearbySharingHandler { controller }
    try handler.setOffer(uri: nil, title: "Receive", token: "receiver")
    XCTAssertNotNil(controller.activityItemsConfiguration)
    try handler.setOffer(uri: nil, title: "", token: nil)
    XCTAssertNil(controller.activityItemsConfiguration)
  }

  func testInvalidReplacementCannotLeaveOldOfferInstalled() throws {
    let controller = UIViewController()
    let handler = NearbySharingHandler { controller }
    try handler.setOffer(uri: "zcash:u1receiver", title: "Share", token: "first")
    XCTAssertThrowsError(try handler.setOffer(uri: "https://link.vizor.cash/gift#secret", title: "Share", token: "second"))
    XCTAssertNil(controller.activityItemsConfiguration)
  }

  func testActivityContainsNoPaymentTermsOrTransportKey() throws {
    let activity = VizorNearbyActivity(id: UUID(), mode: .offer, title: "Share")
    let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(activity)) as? [String: Any])
    XCTAssertEqual(Set(fields.keys), ["id", "mode", "title"])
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
