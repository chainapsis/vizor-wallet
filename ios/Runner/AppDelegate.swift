import AVFoundation
import BackgroundTasks
import CoreHaptics
import CoreMotion
import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private var mobileNavigationGeometryHandler: MobileNavigationGeometryHandler?
  private var nearbySharingHandler: NearbySharingHandler?
  private var nearbySharingChannel: FlutterMethodChannel?
  private var keyboardToolbarHandler: KeyboardToolbarHandler?
  private var nativeTabBarPlugin: NativeTabBarPlugin?
  private var customHapticEngine: CHHapticEngine?
  private var ledgerMobileHandler: LedgerMobileHandler?
  /// True while a seed-entry screen is showing (`keyboard_policy` channel).
  private(set) var rejectsCustomKeyboards = false

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    FreshInstallKeychainCleaner.runIfNeeded()
    BackgroundMigrationManager.shared.registerBackgroundTask()

    if #available(iOS 26.0, *) {
      // One-release tombstone for requests submitted by the removed general
      // background-sync feature. Do not register a handler for this identifier.
      BGTaskScheduler.shared.cancel(
        taskRequestWithIdentifier: "com.keplr.vizor.sync"
      )
      // A BGTask cold-launches the app with a background application state.
      // Cancelling here unconditionally removes the very request iOS is
      // launching us to service. Only a user-driven foreground launch should
      // discard a stale pending preparation request.
      if application.applicationState != .background {
        BackgroundMigrationPreparationManager.shared
          .handoffPendingRequestForForegroundLaunch()
      }
      BackgroundMigrationPreparationManager.shared.registerBackgroundTask()
      BGTaskScheduler.shared.cancel(
        taskRequestWithIdentifier: "com.keplr.vizor.txtrack"
      )
    }
    if application.applicationState != .background {
      IronwoodMigrationNotificationGate.shared.enforceOnForeground()
    }
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  // A keyboard extension receives every key typed into a non-secure field.
  // Returning `false` for all keyboards would apply this app-wide instead.
  override func application(
    _ application: UIApplication,
    shouldAllowExtensionPointIdentifier extensionPointIdentifier: UIApplication
      .ExtensionPointIdentifier
  ) -> Bool {
    !(extensionPointIdentifier == .keyboard && rejectsCustomKeyboards)
  }

  override func applicationWillEnterForeground(_ application: UIApplication) {
    IronwoodMigrationNotificationGate.shared.enforceOnForeground()
    if #available(iOS 26.0, *) {
      BackgroundMigrationManager.shared.handoffToForeground()
    }
    super.applicationWillEnterForeground(application)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)

    let messenger = engineBridge.applicationRegistrar.messenger()
    if let tabBarRegistrar = engineBridge.pluginRegistry.registrar(forPlugin: "VizorNativeTabBar") {
      nativeTabBarPlugin = NativeTabBarPlugin(registrar: tabBarRegistrar)
    }
    let navigationRegistrar = engineBridge.pluginRegistry.registrar(forPlugin: "VizorMobileNavigation")
    mobileNavigationGeometryHandler = MobileNavigationGeometryHandler(
      messenger: messenger,
      viewControllerProvider: { navigationRegistrar?.viewController }
    )
    let reviewRegistrar = engineBridge.pluginRegistry.registrar(forPlugin: "VizorAppReview")
    let appReviewHandler = AppReviewHandler {
      reviewRegistrar?.viewController
    }
    FlutterMethodChannel(name: "com.zcash.wallet/app_review", binaryMessenger: messenger)
      .setMethodCallHandler { call, result in appReviewHandler.handle(call, result: result) }
    let nearbyRegistrar = engineBridge.pluginRegistry.registrar(forPlugin: "VizorNearbySharing")
    nearbySharingHandler?.clear()
    let nearbySharing = NearbySharingHandler { nearbyRegistrar?.viewController }
    nearbySharingHandler = nearbySharing
    let nearbyChannel = FlutterMethodChannel(name: "com.zcash.wallet/nearby_sharing", binaryMessenger: messenger)
    nearbySharingChannel = nearbyChannel
    nearbySharing.onEvent = { [weak nearbyChannel] event in
      nearbyChannel?.invokeMethod("onTransfer", arguments: event)
    }
    nearbyChannel.setMethodCallHandler { call, result in
        switch call.method {
        case "isSupported": result(nearbySharing.isSupported)
        case "setOffer":
          let args = call.arguments as? [String: Any]
          do {
            try nearbySharing.setOffer(uri: args?["uri"] as? String, title: args?["title"] as? String ?? "", token: args?["token"] as? String)
            result(nil)
          } catch {
            result(FlutterError(code: "invalid_request", message: "Invalid payment request.", details: nil))
          }
        default: result(FlutterMethodNotImplemented)
        }
      }
    keyboardToolbarHandler = KeyboardToolbarHandler(messenger: messenger)

    let modalCorners = ModalCornerHandler()
    FlutterMethodChannel(name: "com.zcash.wallet/modal_corners", binaryMessenger: messenger)
      .setMethodCallHandler { call, result in modalCorners.handle(call, result: result) }

    // Background work posts notifications after Dart is gone, so the app
    // language is stored for it rather than passed per call.
    FlutterMethodChannel(name: "com.zcash.wallet/native_strings", binaryMessenger: messenger)
      .setMethodCallHandler { call, result in
        guard call.method == "setLanguage" else {
          result(FlutterMethodNotImplemented)
          return
        }
        guard let arguments = call.arguments as? [String: Any],
          let tag = arguments["tag"] as? String, !tag.isEmpty
        else {
          result(FlutterError(code: "invalid_arguments", message: "Expected tag argument.", details: nil))
          return
        }
        NativeStrings.setLanguage(tag)
        result(nil)
      }

    ledgerMobileHandler?.close()
    let ledgerMobileHandler = LedgerMobileHandler()
    self.ledgerMobileHandler = ledgerMobileHandler
    let ledgerMobileChannel = FlutterMethodChannel(
      name: LedgerMobileHandler.methodChannelName,
      binaryMessenger: messenger
    )
    let signingProgressChannel = FlutterMethodChannel(
      name: "com.zcash.wallet/ledger_mobile/signing_progress",
      binaryMessenger: messenger
    )
    ledgerMobileHandler.onSigningProgress = { requestId, phase in
      signingProgressChannel.invokeMethod("progress", arguments: ["requestId": requestId, "phase": phase])
    }
    ledgerMobileChannel.setMethodCallHandler { call, result in
      ledgerMobileHandler.handle(call, result: result)
    }
    let ledgerMobileDiscoveryChannel = FlutterEventChannel(
      name: LedgerMobileHandler.eventChannelName,
      binaryMessenger: messenger
    )
    ledgerMobileDiscoveryChannel.setStreamHandler(ledgerMobileHandler)

    let keychainAccessibilityMigrationHandler =
      KeychainAccessibilityMigrationChannel()
    let keychainAccessibilityMigrationChannel = FlutterMethodChannel(
      name: keychainAccessibilityMigrationChannelName,
      binaryMessenger: messenger
    )
    keychainAccessibilityMigrationChannel.setMethodCallHandler { call, result in
      keychainAccessibilityMigrationHandler.handle(call, result: result)
    }

    let backgroundMigrationChannel = FlutterMethodChannel(
      name: "com.zcash.wallet/background_migration",
      binaryMessenger: messenger
    )
    backgroundMigrationChannel.setMethodCallHandler { call, result in
      switch call.method {
      case "getNotificationAuthorizationStatus":
        IronwoodMigrationNotificationGate.shared.status { status in
          DispatchQueue.main.async { result(status.rawValue) }
        }
      case "requestNotificationAuthorization":
        IronwoodMigrationNotificationGate.shared.requestAuthorization {
          status in
          if !status.allowsBackgroundMigration {
            IronwoodMigrationNotificationGate.shared.hardDisable()
          }
          DispatchQueue.main.async { result(status.rawValue) }
        }
      case "openNotificationSettings":
        IronwoodMigrationNotificationGate.shared.openSettings {
          opened in result(opened)
        }
      case "schedule":
        BackgroundMigrationManager.shared.schedule { scheduled in
          DispatchQueue.main.async { result(scheduled) }
        }
      case "setPrivateRecovery":
        guard let arguments = call.arguments as? [String: Any],
          let enabled = arguments["enabled"] as? Bool
        else {
          result(FlutterError(code: "invalid_arguments", message: "Missing private recovery value.", details: nil))
          return
        }
        BackgroundMigrationPrivateRecovery.set(enabled)
        result(true)
      case "startPreparation":
        if #available(iOS 26.0, *) {
          BackgroundMigrationPreparationManager.shared.start {
            success in DispatchQueue.main.async { result(success) }
          }
        } else {
          result(false)
        }
      case "supportsPreparationTracking":
        // Denomination-preparation confirmation tracking is a
        // BGContinuedProcessingTask, an iOS 26 API, while the Runner target
        // deploys to iOS 15. On an older build there is no task to submit and
        // no runtime state to report, so `getPreparationRuntimeState` answers
        // `idle` — indistinguishable from "supported but nothing armed yet".
        // Dart therefore asks for the capability separately instead of
        // inferring it from an idle state.
        //
        // This reports the availability of the code path, not a guarantee that
        // a submission will succeed. A submission can still be refused at
        // runtime; that shows up as `startPreparation` returning false, which
        // already leaves the run in its foreground-only presentation.
        if #available(iOS 26.0, *) {
          result(true)
        } else {
          result(false)
        }
      case "getPreparationRuntimeState":
        guard
          let arguments = call.arguments as? [String: Any],
          let network = arguments["network"] as? String,
          let accountUuid = arguments["accountUuid"] as? String,
          let runId = arguments["runId"] as? String
        else {
          result(
            FlutterError(
              code: "invalid_arguments",
              message: "Missing Ironwood preparation scope.",
              details: nil
            )
          )
          return
        }
        if #available(iOS 26.0, *) {
          BackgroundMigrationPreparationManager.shared.runtimeState(
            network: network,
            accountUuid: accountUuid,
            runId: runId
          ) { state in
            DispatchQueue.main.async { result(state.rawValue) }
          }
        } else {
          // No continued-processing task exists below iOS 26, so there is
          // genuinely nothing running. Dart must not read this `idle` as
          // "background tracking is possible but not armed" — see
          // `supportsPreparationTracking`.
          result(BackgroundMigrationPreparationRuntimeState.idle.rawValue)
        }
      case "ackPreparationForegroundContinuation":
        guard
          let arguments = call.arguments as? [String: Any],
          let network = arguments["network"] as? String,
          let accountUuid = arguments["accountUuid"] as? String,
          let runId = arguments["runId"] as? String
        else {
          result(
            FlutterError(
              code: "invalid_arguments",
              message: "Missing Ironwood preparation scope.",
              details: nil
            )
          )
          return
        }
        if #available(iOS 26.0, *) {
          BackgroundMigrationPreparationManager.shared
            .acknowledgeForegroundContinuation(
              network: network,
              accountUuid: accountUuid,
              runId: runId
            )
        }
        result(true)
      case "stageOutboxBatch":
        do {
          result(try BackgroundMigrationOutboxChannel.stageBatch(arguments: call.arguments))
        } catch {
          result(self.backgroundMigrationFlutterError(error))
        }
      case "armOutboxBatch":
        do {
          try BackgroundMigrationOutboxChannel.armBatch(arguments: call.arguments)
          self.completeOutboxArmWithBackgroundSchedule(result: result)
        } catch {
          result(self.backgroundMigrationFlutterError(error))
        }
      case "recoverOutboxBatch":
        do {
          let recovered = try BackgroundMigrationOutboxChannel.recoverBatch(
            arguments: call.arguments
          )
          if recovered {
            self.completeOutboxArmWithBackgroundSchedule(result: result)
          } else {
            result(false)
          }
        } catch {
          result(self.backgroundMigrationFlutterError(error))
        }
      case "discardOutboxBatch":
        do {
          // Re-staging follows immediately and arms its own schedule, and
          // discarding can only remove work, so no scheduling change is needed
          // here. The batch id is reused, so notification bookkeeping stays
          // keyed to the same record.
          result(
            try BackgroundMigrationOutboxChannel.discardBatch(
              arguments: call.arguments
            )
          )
        } catch {
          result(self.backgroundMigrationFlutterError(error))
        }
      case "hasOutboxBatch":
        do {
          result(try BackgroundMigrationOutboxChannel.hasBatch(arguments: call.arguments))
        } catch {
          result(self.backgroundMigrationFlutterError(error))
        }
      case "recordVerifiedProofReadiness":
        do {
          let shouldSchedule =
            try BackgroundMigrationOutboxChannel.recordVerifiedProofReadiness(
              arguments: call.arguments
            )
          guard shouldSchedule else {
            result(false)
            return
          }
          // Persist first, then request a wake. If submission fails, the
          // pending marker survives and the next foreground status check
          // retries scheduling without announcing readiness twice.
          BackgroundMigrationManager.shared.schedule { _ in
            DispatchQueue.main.async { result(true) }
          }
        } catch {
          result(self.backgroundMigrationFlutterError(error))
        }
      case "listOutboxReceipts":
        do {
          result(try BackgroundMigrationOutboxChannel.listReceipts())
        } catch {
          result(self.backgroundMigrationFlutterError(error))
        }
      case "listOutboxAttemptedTxids":
        do {
          result(
            try BackgroundMigrationOutboxChannel.listAttemptedTxids(
              arguments: call.arguments
            )
          )
        } catch {
          result(self.backgroundMigrationFlutterError(error))
        }
      case "ackOutboxReceipts":
        do {
          try BackgroundMigrationOutboxChannel.acknowledgeReceipts(arguments: call.arguments)
          result(true)
        } catch {
          result(self.backgroundMigrationFlutterError(error))
        }
      case "runOutboxOnceNow":
        DispatchQueue.global(qos: .utility).async {
          let outcome = BackgroundMigrationOutboxChannel.runOnceNow()
          DispatchQueue.main.async { result(self.backgroundOutboxResult(outcome)) }
        }
      case "cancel":
        BackgroundMigrationManager.shared.cancelIfNoRunnableWork()
        if #available(iOS 26.0, *) {
          BackgroundMigrationPreparationManager.shared
            .cancelIfNoActivePreparation()
        }
        result(true)
      case "quiesce":
        guard let arguments = call.arguments as? [String: Any],
          let leaseId = arguments["leaseId"] as? String, !leaseId.isEmpty
        else {
          result(FlutterError(code: "invalid_arguments", message: "Missing migration mutation lease.", details: nil))
          return
        }
        let gate = BackgroundMigrationOutboxExecutionGate.shared
        gate.pause(leaseId: leaseId)
        DispatchQueue.global(qos: .utility).async {
          // Includes runOutboxOnceNow, not just BGProcessingTask's queue.
          gate.waitUntilIdle(leaseId: leaseId)
          DispatchQueue.main.async {
            guard gate.contains(leaseId: leaseId) else {
              result(false)
              return
            }
            BackgroundMigrationManager.shared.quiesce { outboxSuccess in
              guard outboxSuccess, gate.contains(leaseId: leaseId) else {
                result(false)
                return
              }
              if #available(iOS 26.0, *) {
                BackgroundMigrationPreparationManager.shared.quiesce {
                  preparationSuccess in result(preparationSuccess)
                }
              } else {
                result(true)
              }
            }
          }
        }
      case "resume":
        guard let arguments = call.arguments as? [String: Any],
          let leaseId = arguments["leaseId"] as? String, !leaseId.isEmpty
        else {
          result(FlutterError(code: "invalid_arguments", message: "Missing migration mutation lease.", details: nil))
          return
        }
        let gate = BackgroundMigrationOutboxExecutionGate.shared
        guard gate.resume(leaseId: leaseId) else {
          result(true)
          return
        }
        BackgroundMigrationManager.shared.resumeAfterFailedMutation {
          resumed in
          if #available(iOS 26.0, *), !gate.isPaused {
            BackgroundMigrationPreparationManager.shared.resumeAfterMutation()
          }
          DispatchQueue.main.async { result(resumed) }
        }
      case "revokeAccount":
        guard let arguments = call.arguments as? [String: Any],
          let network = arguments["network"] as? String,
          let accountUuid = arguments["accountUuid"] as? String
        else {
          result(
            FlutterError(
              code: "invalid_arguments",
              message: "Missing Ironwood migration account scope.",
              details: nil
            )
          )
          return
        }
        BackgroundMigrationManager.shared.revokeAccount(
          network: network,
          accountUuid: accountUuid,
          completion: { success in
            if success {
              if #available(iOS 26.0, *) {
                BackgroundMigrationPreparationManager.shared
                  .cancelIfNoActivePreparation()
              }
            }
            result(success)
          }
        )
      case "revokeAll":
        BackgroundMigrationManager.shared.revokeAll {
          success in
          if success {
            if #available(iOS 26.0, *) {
              BackgroundMigrationPreparationManager.shared
                .cancelIfNoActivePreparation()
            }
          }
          result(success)
        }
      #if DEBUG || targetEnvironment(simulator)
        case "runOnceForTesting":
          DispatchQueue.global(qos: .utility).async {
            let outcome = BackgroundMigrationManager.shared.runOnceForTesting()
            DispatchQueue.main.async {
              result(self.backgroundOutboxResult(outcome))
            }
          }
        case "resumeWithoutSchedulingForTesting":
          result(
            BackgroundMigrationManager.shared
              .resumeWithoutSchedulingForTesting()
          )
      #endif
      default:
        result(FlutterMethodNotImplemented)
      }
    }

    let networkPrivacyChannel = FlutterMethodChannel(
      name: "com.zcash.wallet/network_privacy",
      binaryMessenger: messenger
    )
    networkPrivacyChannel.setMethodCallHandler { (call, result) in
      switch call.method {
      case "excludeFromBackup":
        // Arti's directory records this wallet's guard choice. Restoring it
        // onto another device would carry that choice across, so it is kept
        // out of iCloud and finder backups; a restored install picks fresh
        // guards at the cost of one bootstrap.
        guard
          let arguments = call.arguments as? [String: Any],
          let path = arguments["path"] as? String,
          !path.isEmpty
        else {
          result(
            FlutterError(
              code: "invalid_arguments",
              message: "excludeFromBackup requires a path.",
              details: nil
            )
          )
          return
        }
        var url = URL(fileURLWithPath: path)
        do {
          // Created here when it does not exist yet, so the mark can be set
          // before the bootstrap rather than only after it: from the directory's
          // first moment it holds guard state, and the process can be killed
          // while that is being written.
          try FileManager.default.createDirectory(
            at: url,
            withIntermediateDirectories: true
          )
          var values = URLResourceValues()
          values.isExcludedFromBackup = true
          try url.setResourceValues(values)
          result(true)
        } catch {
          result(
            FlutterError(
              code: "exclude_failed",
              message: error.localizedDescription,
              details: nil
            )
          )
        }
      default:
        result(FlutterMethodNotImplemented)
      }
    }

    let hapticsChannel = FlutterMethodChannel(
      name: "com.zcash.wallet/haptics",
      binaryMessenger: messenger
    )
    hapticsChannel.setMethodCallHandler { (call, result) in
      switch call.method {
      case "success":
        let generator = UINotificationFeedbackGenerator()
        generator.notificationOccurred(.success)
        result(true)
      case "error":
        // The system's error notification haptic — the triple knock
        // users know from failed Face ID / wrong system passcode.
        let generator = UINotificationFeedbackGenerator()
        generator.notificationOccurred(.error)
        result(true)
      case "sendSuccess":
        result(self.performSendSuccessHaptic())
      case "sendFailure":
        result(self.performSendFailureHaptic())
      default:
        result(FlutterMethodNotImplemented)
      }
    }

    let sensitiveClipboardChannel = FlutterMethodChannel(
      name: "com.zcash.wallet/sensitive_clipboard",
      binaryMessenger: messenger
    )
    sensitiveClipboardChannel.setMethodCallHandler { (call, result) in
      SensitiveClipboardHandler.handle(call, result: result)
    }

    let biometricUnlockChannel = FlutterMethodChannel(
      name: "com.zcash.wallet/biometric_unlock",
      binaryMessenger: messenger
    )
    biometricUnlockChannel.setMethodCallHandler { (call, result) in
      BiometricUnlockHandler.shared.handle(call, result: result)
    }

    let deviceOwnerAuthChannel = FlutterMethodChannel(
      name: "com.zcash.wallet/device_owner_auth",
      binaryMessenger: messenger
    )
    deviceOwnerAuthChannel.setMethodCallHandler { (call, result) in
      DeviceOwnerAuthHandler.shared.handle(call, result: result)
    }

    let datePickerChannel = FlutterMethodChannel(
      name: "com.zcash.wallet/date_picker",
      binaryMessenger: messenger
    )
    datePickerChannel.setMethodCallHandler { (call, result) in
      DatePickerHandler.shared.handle(call, result: result)
    }

    let windowAppearanceChannel = FlutterMethodChannel(
      name: "com.zcash.wallet/window_appearance",
      binaryMessenger: messenger
    )
    windowAppearanceChannel.setMethodCallHandler { (call, result) in
      switch call.method {
      case "setBrightness":
        guard
          let args = call.arguments as? [String: Any],
          let brightness = args["brightness"] as? String
        else {
          result(
            FlutterError(
              code: "bad_args",
              message: "Expected brightness argument.",
              details: nil
            )
          )
          return
        }
        WindowAppearanceHandler.setBrightness(brightness)
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }

    let screenAwakeChannel = FlutterMethodChannel(
      name: "com.zcash.wallet/screen_awake",
      binaryMessenger: messenger
    )
    screenAwakeChannel.setMethodCallHandler { (call, result) in
      switch call.method {
      case "setEnabled":
        guard
          let args = call.arguments as? [String: Any],
          let enabled = args["enabled"] as? Bool
        else {
          result(
            FlutterError(
              code: "bad_args",
              message: "Expected enabled argument.",
              details: nil
            )
          )
          return
        }
        UIApplication.shared.isIdleTimerDisabled = enabled
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }

    let cameraPermissionChannel = FlutterMethodChannel(
      name: "com.zcash.wallet/camera_permission",
      binaryMessenger: messenger
    )
    cameraPermissionChannel.setMethodCallHandler { (call, result) in
      switch call.method {
      case "openSettings":
        guard let url = URL(string: UIApplication.openSettingsURLString) else {
          result(false)
          return
        }
        UIApplication.shared.open(url, options: [:]) { success in
          result(success)
        }
      case "authorizationStatus":
        // mobile_scanner reports restricted as denied; Dart needs the
        // difference because Settings cannot lift a Screen Time/MDM block.
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
          result("authorized")
        case .denied:
          result("denied")
        case .restricted:
          result("restricted")
        case .notDetermined:
          result("notDetermined")
        @unknown default:
          result("denied")
        }
      default:
        result(FlutterMethodNotImplemented)
      }
    }

    // MethodChannel for the native screenshot/recording privacy shield —
    // mirrors the macOS `PrivacyExposureChannel` contract on the shared
    // `privacy_shield` channel. iOS only needs the window-blanking half.
    let privacyShieldChannel = FlutterMethodChannel(
      name: "com.zcash.wallet/privacy_shield",
      binaryMessenger: messenger
    )
    SecureScreenshotShield.shared.onStatusChanged = { status in
      privacyShieldChannel.invokeMethod("protectionStatusChanged", arguments: status)
    }
    privacyShieldChannel.setMethodCallHandler { (call, result) in
      switch call.method {
      case "setSensitiveContentVisible":
        guard
          let args = call.arguments as? [String: Any],
          let visible = args["visible"] as? Bool
        else {
          result(
            FlutterError(
              code: "bad_args",
              message: "Expected visible argument.",
              details: nil
            )
          )
          return
        }
        SecureScreenshotShield.shared.setSensitiveContentVisible(visible)
        result(SecureScreenshotShield.shared.status)
      default:
        result(FlutterMethodNotImplemented)
      }
    }

    // Seed entry asks for the system keyboard only; see
    // `application(_:shouldAllowExtensionPointIdentifier:)`.
    FlutterMethodChannel(name: "com.zcash.wallet/keyboard_policy", binaryMessenger: messenger)
      .setMethodCallHandler { [weak self] (call, result) in
        guard
          call.method == "setCustomKeyboardsRejected",
          let args = call.arguments as? [String: Any],
          let rejected = args["rejected"] as? Bool
        else {
          result(FlutterMethodNotImplemented)
          return
        }
        self?.rejectsCustomKeyboards = rejected
        result(nil)
      }

    // EventChannel for screenshot detection — sensitive screens (secret
    // passphrase) warn when the user captures them.
    let screenshotChannel = FlutterEventChannel(
      name: "com.zcash.wallet/screenshots",
      binaryMessenger: messenger
    )
    screenshotChannel.setStreamHandler(ScreenshotStreamHandler())

    // EventChannel for the thermal state and Low Power Mode: sync scans with
    // less of the CPU as the device warms.
    let devicePowerChannel = FlutterEventChannel(
      name: "com.zcash.wallet/device_power",
      binaryMessenger: messenger
    )
    devicePowerChannel.setStreamHandler(DevicePowerStreamHandler())

    // EventChannel for which way the screen faces: flip to hide hides
    // amounts when the phone is turned screen-down.
    let screenFacingChannel = FlutterEventChannel(
      name: "com.zcash.wallet/screen_facing",
      binaryMessenger: messenger
    )
    screenFacingChannel.setStreamHandler(ScreenFacingStreamHandler())

    let incomingUriChannel = FlutterMethodChannel(
      name: "com.zcash.wallet/payment_uri",
      binaryMessenger: messenger
    )
    IncomingUriChannelBridge.shared.attach(channel: incomingUriChannel)
    incomingUriChannel.setMethodCallHandler { call, result in
      switch call.method {
      case "takePendingUris":
        result(IncomingUriChannelBridge.shared.takePendingEvents())
      case "ready":
        IncomingUriChannelBridge.shared.markReady()
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  private func completeOutboxArmWithBackgroundSchedule(
    result: @escaping FlutterResult
  ) {
    IronwoodMigrationNotificationGate.shared.status { status in
      guard status.allowsBackgroundMigration else {
        // The durable outbox remains intentionally usable from the foreground
        // when the user declines notifications. Only the background lane is
        // disabled in this mode.
        IronwoodMigrationNotificationGate.shared.hardDisable()
        let success = IronwoodMigrationOutboxArmSchedulePolicy.reportsSuccess(
          authorization: status,
          submitted: false
        )
        DispatchQueue.main.async { result(success) }
        return
      }
      BackgroundMigrationManager.shared.schedule { submitted in
        // With authorization granted, a scheduler submission failure must be
        // surfaced so Dart does not mistake an unscheduled outbox for a
        // background-tracked one.
        let success = IronwoodMigrationOutboxArmSchedulePolicy.reportsSuccess(
          authorization: status,
          submitted: submitted
        )
        DispatchQueue.main.async { result(success) }
      }
    }
  }

  private func backgroundMigrationFlutterError(_ error: Error) -> FlutterError {
    // A conflicting batch is a repairable state, not a generic failure: a batch
    // record exists for this run but cannot deliver its scheduled
    // transactions. Dart distinguishes it by code so recovery can restage the
    // missing items instead of aborting on the inspection call.
    if let outboxError = error as? BackgroundMigrationOutboxError,
      outboxError == .conflictingBatch
    {
      return FlutterError(
        code: "ironwood_outbox_conflicting_batch",
        message: String(describing: error),
        details: nil
      )
    }
    return FlutterError(
      code: "ironwood_outbox_error",
      message: String(describing: error),
      details: nil
    )
  }

  private func backgroundOutboxResult(
    _ runResult: BackgroundMigrationOutboxRunResult
  ) -> [String: Any?] {
    let transport = backgroundTransportResult(runResult.transport)
    var result = transport
    result["transport"] = transport
    result["accountUuid"] = runResult.transportAccountUuid
    result["heldForUpgradeTxids"] = runResult.heldForUpgradeTxids
    if let proofReady = runResult.proofReady {
      result["proofReady"] = [
        "batchId": proofReady.batchId,
        "observedHeight": proofReady.observedHeight,
      ]
    } else {
      result["proofReady"] = NSNull()
    }
    return result
  }

  private func backgroundTransportResult(
    _ outcome: BackgroundMigrationTransportOutcome
  ) -> [String: Any?] {
    switch outcome {
    case .noWork:
      return ["outcome": "noWork"]
    case .waiting(let nextHeight, let observedHeight, let delay):
      return [
        "outcome": "waiting",
        "nextHeight": nextHeight,
        "observedHeight": observedHeight,
        "delaySeconds": delay,
      ]
    case .accepted(let nextHeight, let observedHeight, let delay):
      return [
        "outcome": "accepted",
        "nextHeight": nextHeight,
        "observedHeight": observedHeight,
        "delaySeconds": delay,
      ]
    case .needsUserAction:
      return ["outcome": "needsUserAction"]
    case .temporarilyUnavailable:
      return ["outcome": "temporarilyUnavailable"]
    case .cancelled:
      return ["outcome": "cancelled"]
    }
  }

  private func performSendSuccessHaptic() -> Bool {
    #if targetEnvironment(simulator)
      return false
    #else
      guard #available(iOS 13.0, *) else {
        return false
      }
      guard CHHapticEngine.capabilitiesForHardware().supportsHaptics else {
        return false
      }

      do {
        let engine: CHHapticEngine
        if let existingEngine = customHapticEngine {
          engine = existingEngine
        } else {
          engine = try CHHapticEngine()
          customHapticEngine = engine
          engine.stoppedHandler = { [weak self] _ in
            self?.customHapticEngine = nil
          }
          engine.resetHandler = { [weak self] in
            try? self?.customHapticEngine?.start()
          }
        }

        try engine.start()
        let pattern = try CHHapticPattern(
          events: [
            CHHapticEvent(
              eventType: .hapticContinuous,
              parameters: [],
              relativeTime: 0,
              duration: 0.03
            ),
            CHHapticEvent(
              eventType: .hapticContinuous,
              parameters: [
                CHHapticEventParameter(parameterID: .hapticIntensity, value: 1.00)
              ],
              relativeTime: 0.06,
              duration: 0.04
            ),
          ],
          parameters: []
        )
        let player = try engine.makePlayer(with: pattern)
        try player.start(atTime: 0)
        return true
      } catch {
        return false
      }
    #endif
  }

  private func performSendFailureHaptic() -> Bool {
    #if targetEnvironment(simulator)
      return false
    #else
      guard #available(iOS 13.0, *) else {
        return false
      }
      guard CHHapticEngine.capabilitiesForHardware().supportsHaptics else {
        return false
      }

      do {
        let engine: CHHapticEngine
        if let existingEngine = customHapticEngine {
          engine = existingEngine
        } else {
          engine = try CHHapticEngine()
          customHapticEngine = engine
          engine.stoppedHandler = { [weak self] _ in
            self?.customHapticEngine = nil
          }
          engine.resetHandler = { [weak self] in
            try? self?.customHapticEngine?.start()
          }
        }

        try engine.start()
        let pattern = try CHHapticPattern(
          events: [
            CHHapticEvent(
              eventType: .hapticContinuous,
              parameters: [
                CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.70)
              ],
              relativeTime: 0,
              duration: 0.04
            ),
            CHHapticEvent(
              eventType: .hapticContinuous,
              parameters: [
                CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.70)
              ],
              relativeTime: 0.08,
              duration: 0.04
            ),
            CHHapticEvent(
              eventType: .hapticContinuous,
              parameters: [
                CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.90)
              ],
              relativeTime: 0.16,
              duration: 0.04
            ),
            CHHapticEvent(
              eventType: .hapticContinuous,
              parameters: [
                CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.60)
              ],
              relativeTime: 0.24,
              duration: 0.05
            ),
          ],
          parameters: []
        )
        let player = try engine.makePlayer(with: pattern)
        try player.start(atTime: 0)
        return true
      } catch {
        return false
      }
    #endif
  }
}

/// Buffers trusted Vizor HTTPS links until the Dart isolate has installed its
/// handler. Never logs the URL because a route may contain bearer material.
final class IncomingUriChannelBridge {
  static let shared = IncomingUriChannelBridge()
  static let deeplinkHost =
    (Bundle.main.object(forInfoDictionaryKey: "VizorDeeplinkHost") as? String)?
    .lowercased() ?? "link.vizor.cash"
  private static let paymentLinkPath = "/payment-links/open"
  /// Sanity ceiling, set far above every link this app actually accepts.
  ///
  /// Dart owns the real size limits -- `VizorPaymentLink.maxEncodedLength` and
  /// `kMaxPaymentUriLength`, both 16 KB -- and rejects an oversize link with a
  /// message the user can read. Capping here at those same 16 KB dropped
  /// exactly the links Dart had copy for, in silence, so the rejection never
  /// rendered. Forward anything up to this bound and let Dart explain; the
  /// bound exists only so a pathological multi-megabyte URL still cannot sit
  /// in the queue.
  private static let maxIncomingUriBytes = 64 * 1024
  private static let maxPendingUris = 16
  // Independent instances keep native queue tests isolated from Flutter startup.
  init() {}

  private final class InputSlot {
    var payload: Any?
    init(_ payload: Any? = nil) { self.payload = payload }
  }
  private var inputSlots: [InputSlot] = []
  private var documentReads = 0

  private var channel: FlutterMethodChannel?
  private var pendingUris: [Any] = []
  private let intakeQueue = DispatchQueue(label: "com.keplr.vizor.request-intake")
  private var dartReady = false

  func attach(channel: FlutterMethodChannel) {
    self.channel = channel
    dartReady = false
  }

  func markReady() {
    dartReady = true
    flush()
  }

  func takePending() -> [String] {
    takePendingEvents().compactMap { $0 as? String }
  }

  func takePendingEvents() -> [Any] {
    let uris = pendingUris
    pendingUris.removeAll()
    return uris
  }

  func handle(urlContexts: Set<UIOpenURLContext>) {
    handle(urls: urlContexts.map(\.url))
  }

  @discardableResult
  func handle(userActivity: NSUserActivity) -> Bool {
    guard
      userActivity.activityType == NSUserActivityTypeBrowsingWeb,
      let url = userActivity.webpageURL
    else {
      return false
    }
    return handle(urls: [url])
  }

  func handles(_ url: URL) -> Bool {
    // A ZIP-321 payment link is an opaque `zcash:` URL: no host to check, and
    // the Dart side owns its parsing. Everything else must be one of the
    // verified HTTPS routes on the deeplink host.
    if PaymentRequestDocument.claims(url) { return true }
    if url.scheme?.lowercased() == "zcash" {
      return true
    }
    guard
      url.scheme?.lowercased() == "https",
      url.host?.lowercased() == Self.deeplinkHost,
      url.user == nil,
      url.port == nil
    else {
      return false
    }
    let isHome = (url.path.isEmpty || url.path == "/")
      && url.query == nil
      && url.fragment == nil
    return isHome || url.path == Self.paymentLinkPath
  }

  @discardableResult
  func handle(urls: [URL]) -> Bool {
    var handledDeeplink = false
    for url in urls {
      guard handles(url) else { continue }
      handledDeeplink = true
      guard inputSlots.count + pendingUris.count < Self.maxPendingUris else { continue }
      if PaymentRequestDocument.claims(url) {
        // A document reserves its arrival position, while ordinary links
        // keep their existing synchronous intake when no file precedes them.
        let slot = InputSlot()
        inputSlots.append(slot)
        guard documentReads < 4 else {
          slot.payload = ["invalidRequestFile": true]
          continue
        }
        documentReads += 1
        // A stalled external file provider must not strand later tapped links.
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
          guard slot.payload == nil else { return }
          slot.payload = ["invalidRequestFile": true]
          self.drainReadyInputs()
        }
        intakeQueue.async {
          let payload: Any
          do { payload = ["requestFileUri": try PaymentRequestDocument.read(url)] }
          catch { payload = ["invalidRequestFile": true] }
          DispatchQueue.main.async {
            self.documentReads -= 1
            guard slot.payload == nil else { return }
            slot.payload = payload
            self.drainReadyInputs()
          }
        }
      } else {
        let uri = url.absoluteString
        guard uri.utf8.count <= Self.maxIncomingUriBytes else { continue }
        inputSlots.append(InputSlot(uri))
      }
    }
    drainReadyInputs()
    return handledDeeplink
  }

  private func drainReadyInputs() {
    while let slot = inputSlots.first, let payload = slot.payload {
      inputSlots.removeFirst()
      if let uri = payload as? String,
         pendingUris.contains(where: { ($0 as? String) == uri }) { continue }
      pendingUris.append(payload)
    }
    flush()
  }

  private func flush() {
    guard dartReady, let channel, !pendingUris.isEmpty else { return }
    let uris = pendingUris
    pendingUris.removeAll()
    channel.invokeMethod("onUris", arguments: uris)
  }
}

private enum SensitiveClipboardHandler {
  private static let plainTextType = "public.utf8-plain-text"

  static func handle(_ call: FlutterMethodCall, result: FlutterResult) {
    switch call.method {
    case "copyText":
      guard
        let args = call.arguments as? [String: Any],
        let text = args["text"] as? String
      else {
        result(
          FlutterError(
            code: "bad_args",
            message: "Expected text argument.",
            details: nil
          )
        )
        return
      }

      let expirationSeconds = max(1, seconds(from: args["expirationSeconds"]) ?? 60)
      var options: [UIPasteboard.OptionsKey: Any] = [.localOnly: true]
      if (args["autoClear"] as? Bool) != false {
        options[.expirationDate] = Date().addingTimeInterval(expirationSeconds)
      }
      UIPasteboard.general.setItems(
        [[plainTextType: text]],
        options: options
      )
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private static func seconds(from value: Any?) -> TimeInterval? {
    if let number = value as? NSNumber {
      return number.doubleValue
    }
    if let int = value as? Int {
      return TimeInterval(int)
    }
    if let double = value as? Double {
      return double
    }
    return nil
  }
}

/// Attempts to exclude the app window from screenshots and screen recordings
/// while a sensitive screen (secret passphrase / import) is showing.
///
/// Uses the private `isSecureTextEntry` layer technique: the key window's layer
/// is re-parented into a hidden secure `UITextField`'s canvas layer, which
/// is normally excluded from capture. This is not a documented whole-window
/// protection API: an applied graft still needs device/OS capture validation.
///
/// Missing windows/hosts report pending; an unknown canvas reports failure
/// without grafting a guessed layer. The post-capture warning is retained,
/// but is not a substitute for capture exclusion, especially during recording.
///
/// Lives in this file so it needs no `project.pbxproj` entry, matching
/// `ScreenshotStreamHandler`.
final class SecureScreenshotShield {
  static let shared = SecureScreenshotShield()

  // Ported from no_screenshot's open-source iOS-26 technique. The secure-canvas
  // capture exclusion already worked (stills came out black); only geometry was
  // broken on iOS 26.5. Two fixes vs the old code: (1) find the canvas by the
  // secure field's private CANVAS SUBVIEW class name instead of sublayer index
  // (index `.last` grabbed a small offset aux layer on iOS 26.5), and (2) re-pin
  // the reparented window layer to full window bounds so it no longer collapses
  // into a corner. The flag stays as the single kill switch, and the screenshot
  // warning sheet remains the permanent fallback if a future iOS breaks the
  // private-layer layout this relies on.
  private static let isNativeBlankingEnabled = true

  private let secureField = UITextField()
  private var isLayerAttached = false
  private weak var shieldedWindow: UIWindow?
  private weak var shieldedWindowLayer: CALayer?
  private weak var canvasLayer: CALayer?
  private var geometryObservers: [NSObjectProtocol] = []
  private let windowProvider: () -> UIWindow?
  private let canvasProvider: (UITextField) -> CALayer?
  private let notificationCenter: NotificationCenter
  private(set) var status: [String: Any] = ["state": "disabled", "visible": false]
  var onStatusChanged: (([String: Any]) -> Void)?

  // Injectable UIKit boundaries allow lifecycle tests without capturing secrets
  // or depending on the simulator's private secure-text renderer.
  init(
    windowProvider: @escaping () -> UIWindow? = SecureScreenshotShield.keyWindow,
    canvasProvider: @escaping (UITextField) -> CALayer? = SecureScreenshotShield.secureCanvasLayer,
    notificationCenter: NotificationCenter = .default
  ) {
    self.windowProvider = windowProvider
    self.canvasProvider = canvasProvider
    self.notificationCenter = notificationCenter
  }

  deinit {
    geometryObservers.forEach { notificationCenter.removeObserver($0) }
    if isLayerAttached {
      Self.restoreLayerHierarchy(windowLayer: shieldedWindowLayer, secureLayer: secureField.layer)
    }
  }

  private func report(_ state: String, reason: String = "") {
    let next: [String: Any] = [
      "state": state, "reason": reason, "visible": secureField.isSecureTextEntry,
    ]
    guard !NSDictionary(dictionary: status).isEqual(to: next) else { return }
    status = next
    if state == "failed" { NSLog("Screenshot shield unavailable: %@", reason) }
    onStatusChanged?(next)
  }

  /// Idempotent: repeated calls with the same value only toggle the flag, and
  /// the one-time layer setup runs at most once even across Dart hot restarts.
  func setSensitiveContentVisible(_ visible: Bool) {
    guard Self.isNativeBlankingEnabled else {
      report("failed", reason: "native_blanking_disabled")
      return
    }
    Self.performOnMain { [weak self] in
      guard let self else { return }
      // Retain the desired protection even before UIKit has a key window.
      // Dart deduplicates visibility updates, so activation must be able to
      // retry the attachment without another MethodChannel call.
      self.secureField.isSecureTextEntry = visible
      if !visible {
        self.report("disabled")
        return
      }
      self.installGeometryObservers()
      self.attachLayerIfNeeded()
      guard self.isLayerAttached else { return }
      self.reassertWindowGeometry()
    }
  }

  /// MethodChannel handlers use the main thread by default. Apply inline there
  /// so capture exclusion is enabled before the handler returns; retain a safe
  /// fallback for any future caller that reaches this API off-main.
  static func performOnMain(_ operation: @escaping () -> Void) {
    if Thread.isMainThread {
      operation()
    } else {
      DispatchQueue.main.async(execute: operation)
    }
  }

  private func attachLayerIfNeeded() {
    // Keep the existing graft intact while UIKit temporarily has no key window.
    // If the same window becomes key again, the identity check below reuses it
    // instead of trying to insert the secure field beneath its own descendant.
    guard secureField.isSecureTextEntry else { return }
    guard let window = windowProvider() else {
      report("pending", reason: "no_key_window")
      return
    }

    // Re-graft if not attached, or if the window we grafted into is gone or is
    // no longer the key window — a UIScene can reconnect and hand us a fresh
    // UIWindow. Without this, `isLayerAttached` would latch to a dead window and
    // silently stop blanking: a screenshot would then capture the secret in
    // plaintext with no error and no fallback.
    if isLayerAttached {
      if let attached = shieldedWindow, attached === window {
        report("applied")
        return
      }
      Self.restoreLayerHierarchy(
        windowLayer: shieldedWindowLayer,
        secureLayer: secureField.layer
      )
      isLayerAttached = false
      shieldedWindow = nil
      shieldedWindowLayer = nil
      canvasLayer = nil
    }

    secureField.isUserInteractionEnabled = false
    secureField.translatesAutoresizingMaskIntoConstraints = false
    // Stop a rightward shift under RTL device languages.
    secureField.semanticContentAttribute = .forceLeftToRight
    secureField.textAlignment = .left

    // Build the field's internal (canvas) layer tree, then detach the field as a
    // SUBVIEW so we never create a circular view hierarchy (an iOS 26 crash
    // trap); only the LAYERS are grafted below.
    window.addSubview(secureField)
    secureField.layoutIfNeeded()
    secureField.removeFromSuperview()

    // Only re-parent once every dependency is present, so a partial failure
    // leaves the window untouched.
    guard let superlayer = window.layer.superlayer else {
      report("pending", reason: "no_window_host")
      return
    }
    guard let canvas = canvasProvider(secureField) else {
      report("failed", reason: "secure_canvas_unavailable")
      return
    }

    // Zero the container so the reparented window layer inherits no offset.
    secureField.layer.frame = .zero
    secureField.layer.masksToBounds = false
    canvas.masksToBounds = false

    superlayer.addSublayer(secureField.layer)
    canvas.addSublayer(window.layer)

    shieldedWindow = window
    shieldedWindowLayer = window.layer
    canvasLayer = canvas
    isLayerAttached = true
    report("applied")

    reassertWindowGeometry()
    installGeometryObservers()
  }

  /// Reverses the secure-canvas graft before moving the field to a different
  /// window. The field layer occupies the window layer's former host position,
  /// so restore the window there before attempting another UIKit attachment.
  static func restoreLayerHierarchy(
    windowLayer: CALayer?,
    secureLayer: CALayer
  ) {
    let originalSuperlayer = secureLayer.superlayer
    windowLayer?.removeFromSuperlayer()
    secureLayer.removeFromSuperlayer()
    if let originalSuperlayer, let windowLayer {
      originalSuperlayer.addSublayer(windowLayer)
    }
  }

  /// Do not guess by layer size/index: an arbitrary layer does not establish
  /// capture exclusion. This private canvas still needs real-device validation.
  static func secureCanvasLayer(of field: UITextField) -> CALayer? {
    if let byName = field.subviews.first(where: {
      String(describing: type(of: $0)).contains("CanvasView")
    }) {
      return byName.layer
    }
    return nil
  }

  /// Force the reparented window layer (and the canvas above it) back to full
  /// window bounds at origin zero. UIKit re-lays the window layer on
  /// rotation/scene changes, so this is re-run from the observers and before
  /// each visibility toggle.
  private func reassertWindowGeometry() {
    guard let window = shieldedWindow, let canvas = canvasLayer else { return }
    let full = CGRect(origin: .zero, size: window.bounds.size)
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    canvas.frame = full
    canvas.masksToBounds = false
    window.layer.frame = full
    CATransaction.commit()
  }

  private func installGeometryObservers() {
    guard geometryObservers.isEmpty else { return }
    let nc = notificationCenter
    let reassert: (Notification) -> Void = { [weak self] _ in
      guard let self else { return }
      // These observers deliver on the main queue. Re-graft synchronously so a
      // newly active window is protected before UIKit presents its first frame.
      self.attachLayerIfNeeded()
      self.reassertWindowGeometry()

      // Rotation can settle the final window bounds after its notification.
      // Re-pin geometry once more without delaying the security attachment.
      DispatchQueue.main.async { [weak self] in
        self?.reassertWindowGeometry()
      }
    }
    geometryObservers = [
      nc.addObserver(
        forName: UIDevice.orientationDidChangeNotification,
        object: nil, queue: .main, using: reassert
      ),
      nc.addObserver(
        forName: UIScene.didActivateNotification,
        object: nil, queue: .main, using: reassert
      ),
      nc.addObserver(
        forName: UIApplication.didBecomeActiveNotification,
        object: nil, queue: .main, using: reassert
      ),
    ]
  }

  static func keyWindow() -> UIWindow? {
    return UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }
      .flatMap { $0.windows }
      .first { $0.isKeyWindow }
  }
}

private enum WindowAppearanceHandler {
  static func setBrightness(_ brightness: String) {
    let style: UIUserInterfaceStyle
    switch brightness {
    case "dark":
      style = .dark
    case "system":
      style = .unspecified
    default:
      style = .light
    }

    let windows = UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }
      .flatMap { $0.windows }
    for window in windows {
      window.overrideUserInterfaceStyle = style
      window.rootViewController?.overrideUserInterfaceStyle = style
    }
  }
}

/// Emits `{thermal, lowPower}` on listen and whenever either changes.
/// `thermal` is the `ProcessInfo.ThermalState` raw value (0 nominal through
/// 3 critical).
class DevicePowerStreamHandler: NSObject, FlutterStreamHandler {
  private var observers: [NSObjectProtocol] = []

  func onListen(
    withArguments arguments: Any?,
    eventSink events: @escaping FlutterEventSink
  ) -> FlutterError? {
    let send = {
      let info = ProcessInfo.processInfo
      events([
        "thermal": info.thermalState.rawValue,
        "lowPower": info.isLowPowerModeEnabled,
      ])
    }
    send()
    for name in [
      ProcessInfo.thermalStateDidChangeNotification,
      Notification.Name.NSProcessInfoPowerStateDidChange,
    ] {
      observers.append(
        NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
          send()
        }
      )
    }
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    observers.forEach { NotificationCenter.default.removeObserver($0) }
    observers = []
    return nil
  }
}

/// Streams how far the screen faces the floor, about 20 times a second:
/// gravity along the screen's normal, -1 with the screen straight up and 1
/// straight down. Dart turns a quick flip screen-down into hiding amounts
/// (flip to hide). The sensor runs only while Dart listens, which it does
/// only while the app is visible and unlocked. Needs no permission prompt.
/// Lives in this file so it doesn't need a project.pbxproj entry.
class ScreenFacingStreamHandler: NSObject, FlutterStreamHandler {
  private let motion = CMMotionManager()

  func onListen(
    withArguments arguments: Any?,
    eventSink events: @escaping FlutterEventSink
  ) -> FlutterError? {
    let interval = 1.0 / 20.0
    if motion.isDeviceMotionAvailable {
      // Device motion separates gravity from the hand's own movement.
      motion.deviceMotionUpdateInterval = interval
      motion.startDeviceMotionUpdates(to: .main) { data, _ in
        guard let gravity = data?.gravity else { return }
        events(max(-1.0, min(1.0, gravity.z)))
      }
    } else if motion.isAccelerometerAvailable {
      motion.accelerometerUpdateInterval = interval
      motion.startAccelerometerUpdates(to: .main) { data, _ in
        guard let acceleration = data?.acceleration else { return }
        events(max(-1.0, min(1.0, acceleration.z)))
      }
    }
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    motion.stopDeviceMotionUpdates()
    motion.stopAccelerometerUpdates()
    return nil
  }
}

/// Streams a tick to Dart whenever iOS reports a user screenshot.
/// Lives in this file so it doesn't need a project.pbxproj entry.
class ScreenshotStreamHandler: NSObject, FlutterStreamHandler {
  private var observer: NSObjectProtocol?

  func onListen(
    withArguments arguments: Any?,
    eventSink events: @escaping FlutterEventSink
  ) -> FlutterError? {
    observer = NotificationCenter.default.addObserver(
      forName: UIApplication.userDidTakeScreenshotNotification,
      object: nil,
      queue: .main
    ) { _ in
      events(true)
    }
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    if let observer = observer {
      NotificationCenter.default.removeObserver(observer)
      self.observer = nil
    }
    return nil
  }
}
