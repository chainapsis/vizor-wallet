import Combine
import GroupActivities
import UIKit

/// The activity contains no payment terms or network secrets. The system owns
/// proximity discovery and consent; a fresh app-owned connection carries ZIP-321.
struct VizorNearbyActivity: GroupActivity {
  static let activityIdentifier = "com.keplr.vizor.nearby-payment"
  enum Mode: String, Codable { case offer, receive }
  let id: UUID
  let mode: Mode
  let title: String
  var metadata: GroupActivityMetadata {
    var metadata = GroupActivityMetadata()
    metadata.type = .generic
    metadata.title = title
    return metadata
  }
}

final class NearbySharingHandler {
  private struct Offer {
    let token: String
    let uri: String?
    let activity: VizorNearbyActivity
  }
  private let viewController: () -> UIViewController?
  var onEvent: ([String: Any]) -> Void = { _ in }
  private var installed: UIActivityItemsConfiguration?
  private weak var installedController: UIViewController?
  private var observers: [NSObjectProtocol] = []
  private var offer: Offer?
  private var revision = 0
  private var sessionsTask: Task<Void, Never>?
  private var messageTasks: [Task<Void, Never>] = []
  private var subscriptions: Set<AnyCancellable> = []
  private var pendingSession: GroupSession<VizorNearbyActivity>?
  private var session: GroupSession<VizorNearbyActivity>?
  private var messenger: GroupSessionMessenger?
  private var peer: Participant?
  private var transport: NearbyPeerConnection?
  private var sessionTimeout: DispatchWorkItem?
  private var pendingTimeout: DispatchWorkItem?
  private var completed = false
  private var host = false

  init(viewController: @escaping () -> UIViewController?) {
    self.viewController = viewController
    for name in [UIApplication.didEnterBackgroundNotification,
                 UIApplication.protectedDataWillBecomeUnavailableNotification] {
      observers.append(NotificationCenter.default.addObserver(
        forName: name, object: nil, queue: .main
      ) { [weak self] _ in self?.clear() })
    }
    if #available(iOS 17, *) {
      sessionsTask = Task { @MainActor [weak self] in
        for await session in VizorNearbyActivity.sessions() {
          guard !Task.isCancelled else { return }
          self?.received(session)
        }
      }
    }
  }

  deinit {
    sessionsTask?.cancel()
    for task in messageTasks { task.cancel() }
    sessionTimeout?.cancel()
    pendingTimeout?.cancel()
    transport?.cancel()
    session?.leave()
    pendingSession?.leave()
    for observer in observers { NotificationCenter.default.removeObserver(observer) }
  }

  var isSupported: Bool {
    if #available(iOS 17, *) { return true }
    return false
  }

  func clear() {
    revoke(preservePending: false)
  }

  private func revoke(preservePending: Bool) {
    revision += 1
    if let controller = installedController, let configuration = installed,
       controller.activityItemsConfiguration === configuration {
      controller.activityItemsConfiguration = nil
    }
    installed = nil
    installedController = nil
    offer = nil
    stopSession()
    if !preservePending {
      pendingTimeout?.cancel(); pendingTimeout = nil
      pendingSession?.leave(); pendingSession = nil
    }
  }

  func setOffer(uri: String?, title: String, token: String?) throws {
    guard let token, !token.isEmpty, token.utf8.count <= 128 else { clear(); return }
    revoke(preservePending: true)
    guard #available(iOS 17, *) else { return }
    if let uri { _ = try PaymentRequestDocument.encode(uri: uri) }
    guard let controller = viewController(), controller.activityItemsConfiguration == nil,
          UIApplication.shared.applicationState != .background,
          UIApplication.shared.isProtectedDataAvailable else { return }
    let activity = VizorNearbyActivity(id: UUID(), mode: uri == nil ? .receive : .offer, title: title)
    offer = Offer(token: token, uri: uri, activity: activity)
    let generation = revision
    let provider = NSItemProvider()
    provider.registerGroupActivity { [weak self] in
      guard let self else { throw NearbyTransferProtocol.Invalid.message }
      return try await MainActor.run {
        guard self.current(generation), self.offer?.activity.id == activity.id else {
          throw NearbyTransferProtocol.Invalid.message
        }
        return activity
      }
    }
    let configuration = UIActivityItemsConfiguration(itemProviders: [provider])
    configuration.supportedInteractions = [.share]
    configuration.metadataProvider = { key in key == .title ? title : nil }
    installed = configuration
    installedController = controller
    controller.activityItemsConfiguration = configuration
    if let pending = pendingSession {
      pendingTimeout?.cancel(); pendingTimeout = nil
      pendingSession = nil
      attach(pending)
    }
  }

  private func current(_ generation: Int) -> Bool {
    generation == revision && offer != nil &&
      UIApplication.shared.applicationState != .background &&
      UIApplication.shared.isProtectedDataAvailable &&
      installedController?.viewIfLoaded?.window != nil
  }

  private func received(_ incoming: GroupSession<VizorNearbyActivity>) {
    guard session == nil, pendingSession == nil else { incoming.leave(); return }
    if offer != nil {
      attach(incoming)
    } else {
      // Cold launch can deliver the session before Dart has bootstrapped. No
      // join, key exchange or payment data is allowed until a visible offer exists.
      pendingSession = incoming
      let work = DispatchWorkItem { [weak self, weak incoming] in
        guard let self, let incoming, self.pendingSession === incoming else { return }
        incoming.leave(); self.pendingSession = nil
      }
      pendingTimeout = work
      DispatchQueue.main.asyncAfter(deadline: .now() + 15, execute: work)
    }
  }

  private func attach(_ incoming: GroupSession<VizorNearbyActivity>) {
    let generation = revision
    guard current(generation), let offer else { incoming.leave(); return }
    host = incoming.activity.id == offer.activity.id
    let sends = host ? incoming.activity.mode == .offer : incoming.activity.mode == .receive
    guard !sends || offer.uri != nil else { incoming.leave(); emit("failed"); return }
    session = incoming
    completed = false
    let messenger = GroupSessionMessenger(session: incoming)
    self.messenger = messenger
    messageTasks = [
      Task { @MainActor [weak self, weak incoming] in
        for await (ready, context) in messenger.messages(of: NearbyTransferProtocol.Ready.self) {
          guard let self, let incoming, self.current(generation), self.session === incoming else { return }
          if self.host, ready.activityID == incoming.activity.id {
            self.startHost(peer: context.source, generation: generation)
          }
        }
      },
      Task { @MainActor [weak self, weak incoming] in
        for await (bootstrap, context) in messenger.messages(of: NearbyTransferProtocol.Bootstrap.self) {
          guard let self, let incoming, self.current(generation), self.session === incoming else { return }
          guard !self.host, self.transport == nil, self.peer == context.source,
                incoming.activeParticipants == [incoming.localParticipant, context.source] else { continue }
          do {
            try bootstrap.validate(activityID: incoming.activity.id)
            let connection = self.makeTransport(bootstrap, sends: sends, generation: generation)
            self.transport = connection
            try connection.browse()
          } catch { self.fail() }
        }
      },
    ]
    incoming.$activeParticipants.receive(on: DispatchQueue.main).sink { [weak self, weak incoming] participants in
      guard let self, let incoming, self.session === incoming, !self.completed else { return }
      let others = participants.subtracting([incoming.localParticipant])
      guard others.count <= 1 else { self.fail(); return }
      if let pinned = self.peer {
        guard others == [pinned] else { self.fail(); return }
      }
      guard let remote = others.first else { return }
      self.peer = remote
      if !self.host {
        self.messageTasks.append(Task { @MainActor [weak self] in
          guard let self, self.current(generation), self.session === incoming else { return }
          do {
            try await messenger.send(NearbyTransferProtocol.Ready(activityID: incoming.activity.id), to: .only([remote]))
          } catch {
            if !Task.isCancelled, self.current(generation), self.session === incoming { self.fail() }
          }
        })
      }
    }.store(in: &subscriptions)
    incoming.$state.receive(on: DispatchQueue.main).sink { [weak self, weak incoming] state in
      guard let self, self.session === incoming, !self.completed else { return }
      if case .invalidated = state { self.fail() }
    }.store(in: &subscriptions)
    let timeout = DispatchWorkItem { [weak self, weak incoming] in
      guard let self, let incoming, self.session === incoming,
            self.current(generation), !self.completed else { return }
      self.fail()
    }
    sessionTimeout = timeout
    DispatchQueue.main.asyncAfter(deadline: .now() + NearbyTransferProtocol.lifetime, execute: timeout)
    incoming.join()
    emit("connecting")
  }

  private func startHost(peer remote: Participant, generation: Int) {
    guard current(generation), host, transport == nil, let session, let messenger,
          session.activeParticipants == [session.localParticipant, remote],
          peer == nil || peer == remote else { return }
    peer = remote
    do {
      let bootstrap = try NearbyPeerConnection.makeBootstrap(activityID: session.activity.id)
      let connection = makeTransport(bootstrap, sends: session.activity.mode == .offer, generation: generation)
      transport = connection
      try connection.listen { [weak self, weak session] _ in
        self?.messageTasks.append(Task { @MainActor in
          guard let self, let session, self.current(generation), self.session === session,
                session.activeParticipants == [session.localParticipant, remote] else { return }
          do { try await messenger.send(bootstrap, to: .only([remote])) }
          catch {
            if !Task.isCancelled, self.current(generation), self.session === session { self.fail() }
          }
        })
      }
    } catch { fail() }
  }

  private func makeTransport(_ bootstrap: NearbyTransferProtocol.Bootstrap, sends: Bool,
                             generation: Int) -> NearbyPeerConnection {
    NearbyPeerConnection(bootstrap: bootstrap, outgoingURI: sends ? offer?.uri : nil,
      isCurrent: { [weak self] in self?.current(generation) == true },
      completed: { [weak self] result in
        guard let self, self.current(generation), !self.completed else { return }
        self.completed = true
        self.sessionTimeout?.cancel()
        switch result {
        case .success(let uri): self.emit(uri == nil ? "sent" : "received", uri: uri, transferID: bootstrap.transferID)
        case .failure: self.emit("failed")
        }
        // Let the peer consume its receipt before leaving the SharePlay group.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
          guard let self, self.revision == generation else { return }
          self.stopSession()
        }
      })
  }

  private func emit(_ state: String, uri: String? = nil, transferID: UUID? = nil) {
    guard let offer else { return }
    var event: [String: Any] = ["token": offer.token, "state": state]
    if let uri { event["uri"] = uri }
    if let transferID { event["transferId"] = transferID.uuidString }
    onEvent(event)
  }

  private func fail() {
    if !completed { emit("failed") }
    stopSession()
  }

  private func stopSession() {
    transport?.cancel(); transport = nil
    sessionTimeout?.cancel(); sessionTimeout = nil
    for task in messageTasks { task.cancel() }
    messageTasks.removeAll()
    subscriptions.removeAll()
    let previous = session
    session = nil
    messenger = nil
    peer = nil
    completed = false
    previous?.leave()
  }
}
