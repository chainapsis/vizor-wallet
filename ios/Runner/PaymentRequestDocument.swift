import Foundation

/// Transport envelope only. Dart's ZIP-321 parser owns payment validation.
/// No address, amount, memo or document path is included in error messages.
enum PaymentRequestDocument {
  static let typeIdentifier = "com.keplr.vizor.payment-request"
  static let fileExtension = "vizorrequest"
  static let maximumBytes = 32 * 1024
  static let maximumURIBytes = 16 * 1024

  struct Envelope: Codable {
    let version: Int
    let uri: String
  }

  enum Invalid: Error { case document }

  static func encode(uri: String) throws -> Data {
    try validate(uri: uri)
    let data = try JSONEncoder().encode(Envelope(version: 1, uri: uri))
    guard data.count <= maximumBytes else { throw Invalid.document }
    return data
  }

  static func decode(_ data: Data) throws -> String {
    guard data.count <= maximumBytes else { throw Invalid.document }
    let envelope = try JSONDecoder().decode(Envelope.self, from: data)
    guard envelope.version == 1 else { throw Invalid.document }
    try validate(uri: envelope.uri)
    return envelope.uri
  }

  private static func validate(uri: String) throws {
    guard uri.hasPrefix("zcash:"), uri.utf8.count > 6,
          uri.utf8.count <= maximumURIBytes,
          uri.utf8.allSatisfy({ $0 >= 0x21 && $0 <= 0x7e })
    else { throw Invalid.document }
  }

  static func claims(_ url: URL) -> Bool {
    url.isFileURL && url.pathExtension.lowercased() == fileExtension
  }

  static func read(_ url: URL) throws -> String {
    guard claims(url) else { throw Invalid.document }
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
    guard values.isRegularFile == true, values.isSymbolicLink != true,
          let size = values.fileSize, size <= maximumBytes else { throw Invalid.document }
    let file = try FileHandle(forReadingFrom: url)
    defer { try? file.close() }
    let data = try file.read(upToCount: maximumBytes + 1) ?? Data()
    return try decode(data)
  }
}
