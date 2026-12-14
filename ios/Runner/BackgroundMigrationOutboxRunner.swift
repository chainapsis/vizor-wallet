import Foundation

struct BackgroundMigrationOutboxRunnerDependencies {
  var latestBlockHeight:
    (
      String,
      BackgroundMigrationCancellation
    ) -> Result<UInt64, NativeLightwalletdError>
  var sendTransaction:
    (
      String,
      String,
      Data,
      BackgroundMigrationCancellation,
      @escaping () -> Bool
    ) -> Result<NativeLightwalletdSendResponse, NativeLightwalletdError>

  static let live = BackgroundMigrationOutboxRunnerDependencies(
    latestBlockHeight: { endpoint, cancellation in
      NativeLightwalletdClient.latestBlockHeight(
        endpoint: endpoint,
        cancellation: cancellation
      )
    },
    sendTransaction: { endpoint, network, rawTransaction, cancellation, begin in
      NativeLightwalletdClient.sendTransaction(
        endpoint: endpoint,
        network: network,
        rawTransaction: rawTransaction,
        cancellation: cancellation,
        beginSubmission: begin
      )
    }
  )
}

enum BackgroundMigrationOutboxRunner {

  static func runOnce(
    store: BackgroundMigrationOutboxStore = .shared,
    cancellation: BackgroundMigrationCancellation,
    now: Date = Date(),
    requiresPreparationProofVerification: Bool = false,
    dependencies: BackgroundMigrationOutboxRunnerDependencies = .live
  ) -> BackgroundMigrationOutboxRunResult {
    let gate = BackgroundMigrationOutboxExecutionGate.shared
    guard gate.tryBeginRun() else {
      return BackgroundMigrationOutboxRunResult(
        transport: .temporarilyUnavailable,
        proofReady: nil
      )
    }
    defer { gate.finishRun() }

    if cancellation.isCancelled {
      return BackgroundMigrationOutboxRunResult(
        transport: .cancelled,
        proofReady: nil
      )
    }

    var broadcastComplete: BackgroundMigrationBroadcastCompleteMetadata?
    let endpoint: String
    do {
      var selectedEndpoint: String?
      _ = try store.update { snapshot in
        snapshot.recoverInterruptedSubmissions(at: now)
        broadcastComplete = snapshot.pendingBroadcastCompleteNotification()
        selectedEndpoint = snapshot.nextEndpointForInspection()
      }
      guard let selectedEndpoint else {
        return BackgroundMigrationOutboxRunResult(
          transport: .noWork,
          proofReady: nil,
          broadcastComplete: broadcastComplete
        )
      }
      endpoint = selectedEndpoint
    } catch BackgroundMigrationOutboxStoreError.temporarilyUnavailable {
      return BackgroundMigrationOutboxRunResult(
        transport: .temporarilyUnavailable,
        proofReady: nil,
        broadcastComplete: broadcastComplete
      )
    } catch {
      return BackgroundMigrationOutboxRunResult(
        transport: .needsUserAction,
        proofReady: nil,
        broadcastComplete: broadcastComplete
      )
    }

    let remoteHeight: UInt64
    switch dependencies.latestBlockHeight(endpoint, cancellation) {
    case .success(let height):
      remoteHeight = height
    case .failure(.cancelled):
      return BackgroundMigrationOutboxRunResult(
        transport: .cancelled,
        proofReady: nil,
        broadcastComplete: broadcastComplete
      )
    case .failure:
      return BackgroundMigrationOutboxRunResult(
        transport: .temporarilyUnavailable,
        proofReady: nil,
        broadcastComplete: broadcastComplete
      )
    }
    if cancellation.isCancelled {
      return BackgroundMigrationOutboxRunResult(
        transport: .cancelled,
        proofReady: nil,
        broadcastComplete: broadcastComplete
      )
    }

    var proofReady: BackgroundMigrationProofReadyMetadata?
    var attemptedAccountUuid: String?
    let selection: BackgroundMigrationOutboxSelection
    do {
      var selected: BackgroundMigrationOutboxSelection?
      let snapshot = try store.update { snapshot in
        snapshot.expireItems(remoteHeight: remoteHeight, endpoint: endpoint, at: now)
        snapshot.markDueItemsNeedingResign(
          remoteHeight: remoteHeight,
          endpoint: endpoint,
          at: now
        )
        proofReady =
          requiresPreparationProofVerification
          ? snapshot.pendingProofReadyNotification()
            ?? snapshot.pendingUnverifiedProofReadyNotice()
            ?? snapshot.proofReadinessCandidate(
              remoteHeight: remoteHeight,
              endpoint: endpoint
            )
          : snapshot.markProofReadyIfNeeded(
            remoteHeight: remoteHeight,
            endpoint: endpoint,
            at: now
          )
        selected = snapshot.selectDue(
          remoteHeight: remoteHeight,
          endpoint: endpoint,
          at: now
        )
        if let selected {
          attemptedAccountUuid = selected.accountUuid
          try snapshot.validateReschedulingAfterAcceptance(
            itemId: selected.item.itemId,
            remoteHeight: remoteHeight
          )
        }
      }
      guard let selected else {
        let upgradeStopKey = snapshot.upgradeStopKey(
          remoteHeight: remoteHeight,
          endpoint: endpoint
        )
        if snapshot.receipts.contains(where: {
          ($0.outcome == .expired || $0.outcome == .needsResign)
            && $0.remoteHeight == remoteHeight
        }) {
          let accountUuid = snapshot.receipts.first(where: {
            ($0.outcome == .expired || $0.outcome == .needsResign)
              && $0.remoteHeight == remoteHeight
          })?.accountUuid
          var result = BackgroundMigrationOutboxRunResult(
            transport: .needsUserAction,
            proofReady: proofReady,
            broadcastComplete: broadcastComplete,
            transportAccountUuid: accountUuid
          )
          // From NU7 an old-branch part crosses the ZIP 318 expiry bucket.
          result.upgradeStopKey = upgradeStopKey
          return result
        }
        let nextHeight = snapshot.nextActionHeight(endpoint: endpoint)
        let transport: BackgroundMigrationTransportOutcome
        if let nextHeight {
          transport = .waiting(
            nextHeight: nextHeight,
            observedHeight: remoteHeight,
            delay: BackgroundMigrationOutboxCadence.nextCheckDelay(
              remoteHeight: remoteHeight,
              nextScheduledHeight: nextHeight,
              nu7ActivationHeight: snapshot.network(endpoint: endpoint).flatMap(
                BackgroundMigrationOutboxCadence.nu7ActivationHeight(network:)
              )
            )
          )
        } else {
          transport = .noWork
        }
        var result = BackgroundMigrationOutboxRunResult(
          transport: transport,
          proofReady: proofReady,
          broadcastComplete: broadcastComplete,
          transportAccountUuid: nextHeight.flatMap {
            snapshot.nextActionAccountUuid(endpoint: endpoint, height: $0)
          }
        )
        result.heldForUpgradeTxids = snapshot.dueTxidsHeldForUpgrade(
          remoteHeight: remoteHeight,
          endpoint: endpoint
        )
        result.upgradeStopKey = upgradeStopKey
        return result
      }
      selection = selected
    } catch BackgroundMigrationOutboxError.invalidSchedule {
      return BackgroundMigrationOutboxRunResult(
        transport: .needsUserAction,
        proofReady: nil,
        broadcastComplete: broadcastComplete,
        transportAccountUuid: attemptedAccountUuid
      )
    } catch BackgroundMigrationOutboxStoreError.temporarilyUnavailable {
      return BackgroundMigrationOutboxRunResult(
        transport: .temporarilyUnavailable,
        proofReady: proofReady,
        broadcastComplete: broadcastComplete
      )
    } catch {
      return BackgroundMigrationOutboxRunResult(
        transport: .needsUserAction,
        proofReady: proofReady,
        broadcastComplete: broadcastComplete,
        transportAccountUuid: attemptedAccountUuid
      )
    }

    if cancellation.isCancelled {
      return BackgroundMigrationOutboxRunResult(
        transport: .cancelled,
        proofReady: proofReady,
        broadcastComplete: broadcastComplete,
        transportAccountUuid: selection.accountUuid
      )
    }

    var beganSubmission = false
    let response = dependencies.sendTransaction(
      selection.lightwalletdUrl,
      selection.network,
      selection.item.rawTransaction,
      cancellation
    ) {
      guard !cancellation.isCancelled else { return false }
      do {
        _ = try store.update { snapshot in
          guard snapshot.batches.contains(where: {
            $0.batchId == selection.batchId && $0.armedAt != nil
              && $0.network == selection.network && $0.lightwalletdUrl == selection.lightwalletdUrl
              && $0.items.contains(selection.item)
          }) else {
            throw BackgroundMigrationOutboxError.invalidTransition
          }
          try snapshot.beginSubmission(
            itemId: selection.item.itemId,
            attemptId: UUID().uuidString,
            at: now
          )
        }
        beganSubmission = true
        return true
      } catch {
        return false
      }
    }
    switch response {
    case .failure(let error):
      if beganSubmission {
        recordUncertain(
          store: store,
          itemId: selection.item.itemId,
          error: String(describing: error),
          at: now
        )
      }
      return BackgroundMigrationOutboxRunResult(
        transport: error == .cancelled ? .cancelled : .temporarilyUnavailable,
        proofReady: proofReady,
        broadcastComplete: broadcastComplete,
        transportAccountUuid: selection.accountUuid
      )
    case .success(let response):
      do {
        if response.errorCode == 0 || isAcceptedEquivalent(response.errorMessage) {
          var random = SystemRandomNumberGenerator()
          let snapshot = try store.update { snapshot in
            try snapshot.recordAccepted(
              itemId: selection.item.itemId,
              equivalent: response.errorCode != 0,
              remoteHeight: remoteHeight,
              responseCode: response.errorCode,
              responseMessage: response.errorMessage,
              at: now,
              random: &random
            )
            broadcastComplete =
              snapshot.markBroadcastCompleteIfNeeded(
                batchId: selection.batchId,
                at: now
              ) ?? broadcastComplete
          }
          let nextHeight = snapshot.nextActionHeight(endpoint: endpoint)
          return BackgroundMigrationOutboxRunResult(
            transport: .accepted(
              nextHeight: nextHeight,
              observedHeight: remoteHeight,
              delay: BackgroundMigrationOutboxCadence.nextCheckDelay(
                remoteHeight: remoteHeight,
                nextScheduledHeight: nextHeight,
                nu7ActivationHeight: snapshot.network(endpoint: endpoint).flatMap(
                  BackgroundMigrationOutboxCadence.nu7ActivationHeight(network:)
                )
              )
            ),
            proofReady: proofReady,
            broadcastComplete: broadcastComplete,
            transportAccountUuid: selection.accountUuid
          )
        }
        _ = try store.update { snapshot in
          try snapshot.recordRejected(
            itemId: selection.item.itemId,
            remoteHeight: remoteHeight,
            responseCode: response.errorCode,
            responseMessage: response.errorMessage,
            at: now
          )
        }
        return BackgroundMigrationOutboxRunResult(
          transport: .needsUserAction,
          proofReady: nil,
          broadcastComplete: broadcastComplete,
          transportAccountUuid: selection.accountUuid
        )
      } catch BackgroundMigrationOutboxStoreError.temporarilyUnavailable {
        return BackgroundMigrationOutboxRunResult(
          transport: .temporarilyUnavailable,
          proofReady: proofReady,
          broadcastComplete: broadcastComplete,
          transportAccountUuid: selection.accountUuid
        )
      } catch {
        return BackgroundMigrationOutboxRunResult(
          transport: .needsUserAction,
          proofReady: proofReady,
          broadcastComplete: broadcastComplete,
          transportAccountUuid: selection.accountUuid
        )
      }
    }
  }

  static func isAcceptedEquivalent(_ message: String) -> Bool {
    let message = message.lowercased()
    return message.contains("transaction was committed to the best chain")
      || message.contains("already in mempool")
      || message.contains("already have transaction")
      || message.contains("transaction already in block chain")
      || message.contains("transaction is already in state")
      || message.contains("transaction already exists")
      || message.contains("txn-already-known")
      || message.contains("txn-already-in-mempool")
      || message.contains("already known")
  }

  private static func recordUncertain(
    store: BackgroundMigrationOutboxStore,
    itemId: String,
    error: String,
    at date: Date
  ) {
    _ = try? store.update { snapshot in
      try snapshot.recordUncertain(itemId: itemId, error: error, at: date)
    }
  }

}
