import Foundation
import XCTest
@testable import Runner

final class NearbyTransferProtocolTests: XCTestCase {
  func testTermsRoundTripAndReceiptsAreBoundToThisTransfer() throws {
    let id = UUID()
    let uri = "zcash:u1recipient?amount=0.12345678&memo=SGVsbG8"
    let message = NearbyTransferProtocol.Message(version: 1, transferID: id, kind: .request, uri: uri)
    let frame = try NearbyTransferProtocol.frame(message)
    XCTAssertEqual(try NearbyTransferProtocol.bodyLength(frame.prefix(4)), frame.count - 4)
    XCTAssertEqual(try NearbyTransferProtocol.decode(Data(frame.dropFirst(4)), transferID: id, expected: .request).uri, uri)
    XCTAssertThrowsError(try NearbyTransferProtocol.decode(Data(frame.dropFirst(4)), transferID: UUID(), expected: .request))
    XCTAssertThrowsError(try NearbyTransferProtocol.decode(Data(frame.dropFirst(4)), transferID: id, expected: .acknowledgement))
    let ack = NearbyTransferProtocol.Message(version: 1, transferID: id, kind: .acknowledgement, uri: nil)
    XCTAssertNoThrow(try ack.validate(transferID: id, expected: .acknowledgement))
  }

  func testUnboundedAndMalformedFramesAreRejectedBeforeAllocation() {
    for header in [Data(), Data([0, 0, 0, 0]), Data([255, 255, 255, 255]), Data([0, 0, 128, 1])] {
      XCTAssertThrowsError(try NearbyTransferProtocol.bodyLength(header))
    }
    XCTAssertThrowsError(try NearbyTransferProtocol.decode(Data(repeating: 0, count: 32769), transferID: UUID(), expected: .request))
  }

  func testWrongVersionMissingURIAndGiftSecretsAreRejected() {
    let id = UUID()
    for message in [
      NearbyTransferProtocol.Message(version: 2, transferID: id, kind: .request, uri: "zcash:u1recipient"),
      .init(version: 1, transferID: id, kind: .request, uri: nil),
      .init(version: 1, transferID: id, kind: .request, uri: "https://link.vizor.cash/gift#secret"),
      .init(version: 1, transferID: id, kind: .acknowledgement, uri: "zcash:u1recipient"),
    ] {
      XCTAssertThrowsError(try message.validate(transferID: id, expected: message.kind))
    }
  }

  func testBootstrapRequiresFreshKeyAndMatchingActivity() throws {
    let activity = UUID(), id = UUID()
    let now = Date()
    let valid = NearbyTransferProtocol.Bootstrap(version: 1, activityID: activity, transferID: id,
      serviceName: id.uuidString, key: Data(repeating: 42, count: 32), expiresAt: now.addingTimeInterval(20))
    XCTAssertNoThrow(try valid.validate(activityID: activity, now: now))
    XCTAssertThrowsError(try valid.validate(activityID: UUID(), now: now))
    XCTAssertThrowsError(try valid.validate(activityID: activity, now: now.addingTimeInterval(21)))
    XCTAssertThrowsError(try valid.validate(activityID: activity, now: now.addingTimeInterval(-30)))
    let bad = NearbyTransferProtocol.Bootstrap(version: 1, activityID: activity, transferID: id,
      serviceName: "other", key: Data(repeating: 42, count: 31), expiresAt: now.addingTimeInterval(20))
    XCTAssertThrowsError(try bad.validate(activityID: activity, now: now))
  }
}
