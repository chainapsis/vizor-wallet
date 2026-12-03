import Foundation
import Network
import Security

/// All callbacks and state live on the main queue. A random per-transfer TLS
/// PSK is delivered only to the selected SharePlay participant, never Bonjour.
/// TLS-PSK uses TLS 1.2 with Network.framework; no certificate bypass is used.
final class NearbyPeerConnection {
  private let bootstrap: NearbyTransferProtocol.Bootstrap
  private let outgoingURI: String?
  private let isCurrent: () -> Bool
  private let completed: (Result<String?, Error>) -> Void
  private var listener: NWListener?
  private var browser: NWBrowser?
  private var connection: NWConnection?
  private var candidates: [ObjectIdentifier: NWConnection] = [:]
  private var timeout: DispatchWorkItem?
  private var finished = false

  init(bootstrap: NearbyTransferProtocol.Bootstrap, outgoingURI: String?,
       isCurrent: @escaping () -> Bool,
       completed: @escaping (Result<String?, Error>) -> Void) {
    self.bootstrap = bootstrap
    self.outgoingURI = outgoingURI
    self.isCurrent = isCurrent
    self.completed = completed
  }

  static func makeBootstrap(activityID: UUID) throws -> NearbyTransferProtocol.Bootstrap {
    var key = Data(count: 32)
    let status = key.withUnsafeMutableBytes { bytes in
      SecRandomCopyBytes(kSecRandomDefault, bytes.count, bytes.baseAddress!)
    }
    guard status == errSecSuccess else { throw NearbyTransferProtocol.Invalid.message }
    let id = UUID()
    return .init(version: 1, activityID: activityID, transferID: id,
                 serviceName: id.uuidString, key: key,
                 expiresAt: Date().addingTimeInterval(NearbyTransferProtocol.lifetime - 1))
  }

  private func parameters() -> NWParameters {
    let tls = NWProtocolTLS.Options()
    let options = tls.securityProtocolOptions
    sec_protocol_options_set_min_tls_protocol_version(options, .TLSv12)
    sec_protocol_options_set_max_tls_protocol_version(options, .TLSv12)
    // TLS_PSK_WITH_AES_128_GCM_SHA256, assigned by RFC 5487.
    sec_protocol_options_append_tls_ciphersuite(options, tls_ciphersuite_t(rawValue: 0x00A8)!)
    let key = bootstrap.key.withUnsafeBytes { DispatchData(bytes: $0) }
    let identity = Data(bootstrap.transferID.uuidString.utf8).withUnsafeBytes { DispatchData(bytes: $0) }
    sec_protocol_options_add_pre_shared_key(options, key as __DispatchData, identity as __DispatchData)
    let parameters = NWParameters(tls: tls, tcp: NWProtocolTCP.Options())
    parameters.includePeerToPeer = true
    // Only local Bonjour endpoints are dialled; no public host or relay path.
    parameters.prohibitedInterfaceTypes = [.cellular]
    return parameters
  }

  func listen(advertise: Bool = true, ready: @escaping (NWEndpoint.Port) -> Void) throws {
    try bootstrap.validate(activityID: bootstrap.activityID)
    armTimeout()
    let listener = try NWListener(using: parameters())
    self.listener = listener
    if advertise {
      listener.service = .init(name: bootstrap.serviceName, type: NearbyTransferProtocol.serviceType)
    }
    listener.stateUpdateHandler = { [weak self, weak listener] state in
      guard let self, let listener, !self.finished else { return }
      switch state {
      case .ready:
        if let port = listener.port { ready(port) }
      case .failed(let error): self.finish(.failure(error))
      default: break
      }
    }
    listener.newConnectionHandler = { [weak self] candidate in
      guard let self, self.valid, self.connection == nil, self.candidates.count < 4 else {
        candidate.cancel(); return
      }
      let id = ObjectIdentifier(candidate)
      self.candidates[id] = candidate
      candidate.stateUpdateHandler = { [weak self, weak candidate] state in
        guard let self, let candidate else { return }
        switch state {
        case .ready:
          guard self.valid, self.connection == nil else { candidate.cancel(); return }
          self.candidates.removeValue(forKey: id)
          self.connection = candidate
          for other in self.candidates.values { other.cancel() }
          self.candidates.removeAll()
          self.listener?.cancel(); self.listener = nil
          self.exchange(candidate)
        case .failed, .cancelled:
          self.candidates.removeValue(forKey: id)
        default: break
        }
      }
      candidate.start(queue: .main)
    }
    listener.start(queue: .main)
  }

  func browse() throws {
    try bootstrap.validate(activityID: bootstrap.activityID)
    armTimeout()
    let browser = NWBrowser(for: .bonjour(type: NearbyTransferProtocol.serviceType, domain: nil),
                            using: parameters())
    self.browser = browser
    browser.stateUpdateHandler = { [weak self] state in
      if case .failed(let error) = state { self?.finish(.failure(error)) }
    }
    browser.browseResultsChangedHandler = { [weak self] results, _ in
      guard let self, self.valid, self.connection == nil else { return }
      for result in results {
        // The browser already filters by service type; DNS may normalize its
        // spelling with a trailing dot. Authenticate the endpoint with the PSK.
        guard case .service(let name, _, _, _) = result.endpoint,
              name.caseInsensitiveCompare(self.bootstrap.serviceName) == .orderedSame else { continue }
        // Stop discovery before connecting; P2P browsing competes for radio time.
        self.browser?.cancel(); self.browser = nil
        self.connect(to: result.endpoint)
        return
      }
    }
    browser.start(queue: .main)
  }

  /// Connect to a discovered endpoint. Keeping this separate also permits
  /// loopback transport tests without advertising a Bonjour service.
  func connect(to endpoint: NWEndpoint) {
    guard valid, connection == nil else { return }
    if timeout == nil { armTimeout() }
    let connection = NWConnection(to: endpoint, using: parameters())
    self.connection = connection
    connection.stateUpdateHandler = { [weak self, weak connection] state in
      guard let self, let connection else { return }
      switch state {
      case .ready: self.exchange(connection)
      case .failed(let error): self.finish(.failure(error))
      default: break
      }
    }
    connection.start(queue: .main)
  }

  private var valid: Bool {
    !finished && isCurrent() && bootstrap.expiresAt > Date()
  }

  private func armTimeout() {
    let work = DispatchWorkItem { [weak self] in
      self?.finish(.failure(NearbyTransferProtocol.Invalid.message))
    }
    timeout = work
    DispatchQueue.main.asyncAfter(deadline: .now() + max(0, bootstrap.expiresAt.timeIntervalSinceNow), execute: work)
  }

  private func exchange(_ connection: NWConnection) {
    guard valid else { finish(.failure(NearbyTransferProtocol.Invalid.message)); return }
    if let outgoingURI {
      let request = NearbyTransferProtocol.Message(version: 1, transferID: bootstrap.transferID,
                                                   kind: .request, uri: outgoingURI)
      send(request, on: connection) { [weak self] in
        self?.receive(on: connection, kind: .acknowledgement) { [weak self] _ in
          self?.finish(.success(nil))
        }
      }
    } else {
      receive(on: connection, kind: .request) { [weak self] message in
        guard let self, self.valid, let uri = message.uri else { return }
        let ack = NearbyTransferProtocol.Message(version: 1, transferID: self.bootstrap.transferID,
                                                 kind: .acknowledgement, uri: nil)
        self.send(ack, on: connection) { [weak self] in self?.finish(.success(uri)) }
      }
    }
  }

  private func send(_ message: NearbyTransferProtocol.Message, on connection: NWConnection,
                    then: @escaping () -> Void) {
    guard valid else { finish(.failure(NearbyTransferProtocol.Invalid.message)); return }
    do {
      let frame = try NearbyTransferProtocol.frame(message)
      connection.send(content: frame, completion: .contentProcessed { [weak self] error in
        guard let self, self.valid else { return }
        if let error { self.finish(.failure(error)) } else { then() }
      })
    } catch { finish(.failure(error)) }
  }

  private func receive(on connection: NWConnection, kind: NearbyTransferProtocol.Message.Kind,
                       then: @escaping (NearbyTransferProtocol.Message) -> Void) {
    readExactly(4, on: connection) { [weak self] header in
      guard let self else { return }
      do {
        let length = try NearbyTransferProtocol.bodyLength(header)
        self.readExactly(length, on: connection) { [weak self] body in
          guard let self, self.valid else { return }
          do {
            then(try NearbyTransferProtocol.decode(body, transferID: self.bootstrap.transferID, expected: kind))
          } catch { self.finish(.failure(error)) }
        }
      } catch { self.finish(.failure(error)) }
    }
  }

  private func readExactly(_ count: Int, on connection: NWConnection,
                           then: @escaping (Data) -> Void) {
    guard valid else { finish(.failure(NearbyTransferProtocol.Invalid.message)); return }
    connection.receive(minimumIncompleteLength: count, maximumLength: count) { [weak self] data, _, _, error in
      guard let self, self.valid else { return }
      guard error == nil, let data, data.count == count else {
        self.finish(.failure(error ?? NearbyTransferProtocol.Invalid.message)); return
      }
      then(data)
    }
  }

  private func finish(_ result: Result<String?, Error>) {
    guard !finished else { return }
    let deliver = isCurrent()
    cancel()
    if deliver {
      completed(bootstrap.expiresAt > Date() ? result : .failure(NearbyTransferProtocol.Invalid.message))
    }
  }

  func cancel() {
    finished = true
    timeout?.cancel(); timeout = nil
    browser?.cancel(); browser = nil
    listener?.cancel(); listener = nil
    connection?.cancel(); connection = nil
    for candidate in candidates.values { candidate.cancel() }
    candidates.removeAll()
  }

  deinit { cancel() }
}
