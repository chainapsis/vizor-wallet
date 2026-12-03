import Foundation
import Network
import XCTest
@testable import Runner

final class NearbyPeerConnectionTests: XCTestCase {
  func testTLSRequestAndAcknowledgementInBothDirections() throws {
    for hostSends in [true, false] {
      let bootstrap = try NearbyPeerConnection.makeBootstrap(activityID: UUID())
      let uri = "zcash:u1recipient?amount=0.00000001&memo=SGVsbG8"
      let done = expectation(description: "TLS exchange")
      done.expectedFulfillmentCount = 2
      var peers: [NearbyPeerConnection] = []
      DispatchQueue.main.async {
        let server = NearbyPeerConnection(bootstrap: bootstrap, outgoingURI: hostSends ? uri : nil,
          isCurrent: { true }, completed: { result in
            switch result {
            case .success(let received): XCTAssertEqual(received, hostSends ? nil : uri)
            case .failure(let error): XCTFail("TLS server failed: \(error)")
            }
            done.fulfill()
          })
        let client = NearbyPeerConnection(bootstrap: bootstrap, outgoingURI: hostSends ? nil : uri,
          isCurrent: { true }, completed: { result in
            switch result {
            case .success(let received): XCTAssertEqual(received, hostSends ? uri : nil)
            case .failure(let error): XCTFail("TLS client failed: \(error)")
            }
            done.fulfill()
          })
        peers = [server, client]
        do { try server.listen(advertise: false) { port in
          client.connect(to: .hostPort(host: "127.0.0.1", port: port))
        } } catch { XCTFail("Listener failed: \(error)"); done.fulfill(); done.fulfill() }
      }
      waitForExpectations(timeout: 8)
      for peer in peers { peer.cancel() }
    }
  }

  func testWrongPSKCannotReceivePaymentTerms() throws {
    let original = try NearbyPeerConnection.makeBootstrap(activityID: UUID())
    let bootstrap = NearbyTransferProtocol.Bootstrap(version: 1, activityID: original.activityID,
      transferID: original.transferID, serviceName: original.serviceName,
      key: original.key, expiresAt: Date().addingTimeInterval(1))
    let wrong = NearbyTransferProtocol.Bootstrap(version: 1, activityID: bootstrap.activityID,
      transferID: bootstrap.transferID, serviceName: bootstrap.serviceName,
      key: Data(repeating: 0, count: 32), expiresAt: bootstrap.expiresAt)
    let rejected = expectation(description: "wrong key rejected")
    var peers: [NearbyPeerConnection] = []
    DispatchQueue.main.async {
      let server = NearbyPeerConnection(bootstrap: bootstrap, outgoingURI: "zcash:u1recipient",
        isCurrent: { true }, completed: { result in
          if case .success = result { XCTFail("Unauthenticated peer completed") }
        })
      let client = NearbyPeerConnection(bootstrap: wrong, outgoingURI: nil,
        isCurrent: { true }, completed: { result in
          if case .success = result { XCTFail("Wrong key received a request") }
          rejected.fulfill()
        })
      peers = [server, client]
      do { try server.listen(advertise: false) { port in
        client.connect(to: .hostPort(host: "127.0.0.1", port: port))
      } } catch { XCTFail("Listener failed: \(error)"); rejected.fulfill() }
    }
    waitForExpectations(timeout: 8)
    for peer in peers { peer.cancel() }
  }

  func testRevocationSuppressesLateCompletion() throws {
    let bootstrap = try NearbyPeerConnection.makeBootstrap(activityID: UUID())
    let quiet = expectation(description: "revoked transfer")
    quiet.isInverted = true
    var current = true
    var peers: [NearbyPeerConnection] = []
    DispatchQueue.main.async {
      let server = NearbyPeerConnection(bootstrap: bootstrap, outgoingURI: "zcash:u1recipient",
        isCurrent: { current }, completed: { _ in quiet.fulfill() })
      let client = NearbyPeerConnection(bootstrap: bootstrap, outgoingURI: nil,
        isCurrent: { current }, completed: { _ in quiet.fulfill() })
      peers = [server, client]
      do { try server.listen(advertise: false) { port in
        current = false
        client.connect(to: .hostPort(host: "127.0.0.1", port: port))
        server.cancel(); client.cancel()
      } } catch { XCTFail("Listener failed: \(error)") }
    }
    waitForExpectations(timeout: 0.3)
    for peer in peers { peer.cancel() }
  }
}
