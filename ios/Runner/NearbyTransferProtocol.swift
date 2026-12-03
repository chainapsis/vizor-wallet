import Foundation

/// Bounded, one-request protocol. Payment terms have exactly one representation:
/// ZIP-321. IDs and expiry bind a frame to this particular SharePlay exchange.
enum NearbyTransferProtocol {
  static let serviceType = "_vizor-zec._tcp"
  static let maximumFrameBytes = 32 * 1024
  static let lifetime: TimeInterval = 45

  enum Invalid: Error { case message }

  struct Bootstrap: Codable {
    let version: Int
    let activityID: UUID
    let transferID: UUID
    let serviceName: String
    let key: Data
    let expiresAt: Date

    func validate(activityID: UUID, now: Date = Date()) throws {
      guard version == 1, self.activityID == activityID, key.count == 32,
            serviceName == transferID.uuidString,
            expiresAt > now, expiresAt.timeIntervalSince(now) <= NearbyTransferProtocol.lifetime
      else { throw Invalid.message }
    }
  }

  struct Ready: Codable { let activityID: UUID }

  struct Message: Codable {
    enum Kind: String, Codable { case request, acknowledgement }
    let version: Int
    let transferID: UUID
    let kind: Kind
    let uri: String?

    func validate(transferID: UUID, expected: Kind) throws {
      guard version == 1, self.transferID == transferID, kind == expected else {
        throw Invalid.message
      }
      if expected == .request {
        guard let uri else { throw Invalid.message }
        _ = try PaymentRequestDocument.encode(uri: uri)
      } else if uri != nil {
        throw Invalid.message
      }
    }
  }

  static func frame(_ message: Message) throws -> Data {
    let body = try JSONEncoder().encode(message)
    guard !body.isEmpty, body.count <= maximumFrameBytes else { throw Invalid.message }
    let length = UInt32(body.count)
    return Data([
      UInt8((length >> 24) & 255), UInt8((length >> 16) & 255),
      UInt8((length >> 8) & 255), UInt8(length & 255),
    ]) + body
  }

  static func bodyLength(_ header: Data) throws -> Int {
    guard header.count == 4 else { throw Invalid.message }
    let length = header.reduce(0) { ($0 << 8) | Int($1) }
    guard length > 0, length <= maximumFrameBytes else { throw Invalid.message }
    return length
  }

  static func decode(_ data: Data, transferID: UUID, expected: Message.Kind) throws -> Message {
    guard !data.isEmpty, data.count <= maximumFrameBytes else { throw Invalid.message }
    let message = try JSONDecoder().decode(Message.self, from: data)
    try message.validate(transferID: transferID, expected: expected)
    return message
  }
}
