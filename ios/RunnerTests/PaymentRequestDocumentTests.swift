import Foundation
import XCTest
@testable import Runner

final class PaymentRequestDocumentTests: XCTestCase {
  func testRoundTripsAddressAndExactRequest() throws {
    for uri in ["zcash:u1receiver", "zcash:u1receiver?amount=0.12345678&memo=SGVsbG8"] {
      XCTAssertEqual(try PaymentRequestDocument.decode(PaymentRequestDocument.encode(uri: uri)), uri)
    }
  }

  func testRejectsSecretLinksAndUnsupportedEnvelopes() {
    for json in [
      #"{"version":2,"uri":"zcash:u1receiver"}"#,
      #"{"version":true,"uri":"zcash:u1receiver"}"#,
      #"{"version":1,"uri":"https://link.vizor.cash/payment-links/open#secret"}"#,
      #"{"version":1,"uri":"zcash:u1receiver trailing"}"#,
      #"{"version":1,"uri":"zcash:"}"#,
      #"{"version":1}"#,
      "not json",
    ] {
      XCTAssertThrowsError(try PaymentRequestDocument.decode(Data(json.utf8)))
    }
    XCTAssertThrowsError(try PaymentRequestDocument.decode(Data(repeating: 65, count: 32769)))
    XCTAssertThrowsError(try PaymentRequestDocument.encode(uri: "zcash:" + String(repeating: "a", count: 16384)))
    XCTAssertThrowsError(try PaymentRequestDocument.decode(Data([0xff, 0xfe])))
  }

  func testReadsOnlyBoundedRegularRequestFiles() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let file = dir.appendingPathComponent("request.vizorrequest")
    let bytes = try PaymentRequestDocument.encode(uri: "zcash:u1receiver?amount=0.00000001")
    try bytes.write(to: file)
    XCTAssertEqual(try PaymentRequestDocument.read(file), "zcash:u1receiver?amount=0.00000001")
    let link = dir.appendingPathComponent("link.vizorrequest")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
    XCTAssertThrowsError(try PaymentRequestDocument.read(link))
    XCTAssertThrowsError(try PaymentRequestDocument.read(dir))
    XCTAssertFalse(PaymentRequestDocument.claims(URL(string: "https://example.com/request.vizorrequest")!))
    try Data(repeating: 65, count: 32769).write(to: file)
    XCTAssertThrowsError(try PaymentRequestDocument.read(file))
  }
}
