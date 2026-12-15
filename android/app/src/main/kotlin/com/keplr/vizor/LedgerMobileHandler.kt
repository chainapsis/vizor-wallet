package com.keplr.vizor

import android.Manifest
import android.bluetooth.BluetoothManager
import android.location.LocationManager
import androidx.core.location.LocationManagerCompat
import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.provider.Settings
import android.content.pm.PackageManager
import android.os.Build
import androidx.core.app.ActivityCompat
import com.ledger.devicemanagement.DeviceManagementKitApi
import com.ledger.devicemanagement.api.DeviceOperationFailureReason
import com.ledger.devicemanagement.api.DeviceOperationResult
import com.ledger.devicemanagement.api.apdu.apdu
import com.ledger.devicemanagement.api.apdu.chunkApduPayload
import com.ledger.devicemanagement.api.apdu.uniqueApduPayload
import com.ledger.devicemanagement.api.command.openapp.OpenApplicationCommandFailureReason
import com.ledger.devicemanagement.api.command.getappandversion.AppAndVersion
import com.ledger.devicemanagement.api.command.getappandversion.GetAppAndVersionCommand
import com.ledger.devicemanagement.api.connection.ConnectedDevice
import com.ledger.devicemanagement.api.connection.ConnectionResult
import com.ledger.devicemanagement.api.deviceaction.DeviceActionResult
import com.ledger.devicemanagement.api.deviceaction.openapp.OpenApplicationDeviceAction
import com.ledger.devicemanagement.api.discovery.ConnectivityType
import com.ledger.devicemanagement.api.discovery.DiscoveryDevice
import com.ledger.devicemanagement.api.discovery.DiscoveryResult
import com.ledger.devicemanagement.deviceManagementKit
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.withContext
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.mapNotNull
import kotlinx.coroutines.withTimeout
import kotlinx.coroutines.TimeoutCancellationException
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.coroutines.launch
import kotlinx.coroutines.delay

class LedgerMobileHandler(
    private val activity: Activity,
    private val dmk: DeviceManagementKitApi = LedgerDmkHolder.get(activity),
) : EventChannel.StreamHandler {
    var onPairingInvalid: ((String) -> Unit)? = null
    private val keyMissingObserver = LedgerKeyMissingObserver(activity)
    private var pairingInvalid = false

    var onSigningProgress: ((String, String) -> Unit)? = null
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private var operation: DeviceRequest? = null
    private var closed = false
    private var discoveryGeneration = 0L
    private var discoveryJob: Job? = null
    private var eventSink: EventChannel.EventSink? = null
    private var discoveryRequested = false
    private val discoveredDevices = mutableMapOf<String, DiscoveryDevice>()
    private var connectedDevice: ConnectedDevice? = null
    private var cleanupDevice: ConnectedDevice? = null
    private var cleanupRequestedFor: String? = null
    private var permissionNeedsSettings = false
    private var permissionResult: MethodChannel.Result? = null

    /** Messages Dart shows as is follow the app language, not the device's. */
    private fun nativeText(key: NativeString, vararg args: Pair<String, String>): String =
        NativeStrings.text(activity, key, *args)

    fun handle(call: MethodCall, result: MethodChannel.Result) {
        if (closed) {
            result.error("cancelled", "Ledger connection was closed.", null)
            return
        }
        if (permissionResult != null && call.method in setOf("startDiscovery", "connect", "currentApp", "openZcashApp", "exchangeUfvk", "exchangeApdus")) {
            result.error("busy", "A Ledger permission request is already active.", null)
            return
        }
        when (call.method) {
            "bluetoothAccessStatus" -> result.success(bluetoothAccessStatus())
            "openBluetoothPairingSettings" -> {
                result.success(runCatching {
                    activity.startActivity(Intent(Settings.ACTION_BLUETOOTH_SETTINGS))
                    true
                }.getOrDefault(false))
            }
            "openBluetoothSettings" -> {
                val opened = runCatching {
                    activity.startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                        Uri.parse("package:${activity.packageName}")))
                    true
                }.getOrDefault(false)
                result.success(opened)
            }
            "requestPermissions" -> requestPermissions(result)
            "startDiscovery" -> startDiscovery(result)
            "stopDiscovery" -> {
                stopDiscovery()
                result.success(null)
            }
            "connect" -> connect(call, result)
            "disconnect" -> disconnect(result)
            "currentApp" -> currentApp(result)
            "openZcashApp" -> openZcashApp(result, call.argument<Boolean>("testnet") == true)
            "exchangeUfvk" -> exchangeUfvk(call, result)
            "exchangeApdus" -> exchangeApdus(call, result)
            "cancelSigning" -> cancelSigning(result)
            else -> result.notImplemented()
        }
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
        if (closed) return
        eventSink = events
        if (discoveryRequested && discoveryJob == null) beginDiscovery()
    }

    override fun onCancel(arguments: Any?) {
        eventSink = null
        stopDiscovery()
    }

    fun onRequestPermissionsResult(requestCode: Int, grantResults: IntArray): Boolean {
        if (requestCode != PERMISSION_REQUEST) return false
        val granted = grantResults.isNotEmpty() && grantResults.all { it == PackageManager.PERMISSION_GRANTED }
        permissionNeedsSettings = !granted && grantResults.isNotEmpty() && requiredPermissions().any {
            ActivityCompat.checkSelfPermission(activity, it) != PackageManager.PERMISSION_GRANTED &&
                !ActivityCompat.shouldShowRequestPermissionRationale(activity, it)
        }
        permissionResult?.success(granted)
        permissionResult = null
        return true
    }

    fun close() {
        if (closed) return
        closed = true
        keyMissingObserver.stop()
        onPairingInvalid = null
        stopDiscovery()
        eventSink = null
        permissionResult?.error("cancelled", "Ledger connection was closed.", null)
        permissionResult = null
        // Cleanup outlives this Activity, but no channel result does.
        disconnect(null)
        operation?.cancelResult()
        scope.cancel()
    }

    private fun bluetoothAccessStatus(): Map<String, Any> {
        val missing = requiredPermissions().filter {
            ActivityCompat.checkSelfPermission(activity, it) != PackageManager.PERMISSION_GRANTED
        }
        // A denied permission with no rationale is also the initial state and
        // can result from auto-reset. Do not label it permanently denied.
        val restricted = missing.any {
            activity.packageManager.isPermissionRevokedByPolicy(it, activity.packageName)
        }
        val status = mutableMapOf<String, Any>(
            "permission" to if (missing.isEmpty()) "granted" else if (restricted) "restricted" else if (permissionNeedsSettings) "settings" else "requestable",
            "permissionKind" to if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) "bluetooth" else "location",
        )
        if (missing.isEmpty()) {
            runCatching {
                activity.getSystemService(BluetoothManager::class.java)?.adapter?.isEnabled
            }.getOrNull()?.let { status["bluetoothEnabled"] = it }
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) {
                activity.getSystemService(LocationManager::class.java)?.let {
                    status["locationEnabled"] = LocationManagerCompat.isLocationEnabled(it)
                }
            }
            permissionNeedsSettings = false
        }
        return status
    }

    private fun requestPermissions(result: MethodChannel.Result) {
        if (sdkJobs[dmk] != null) {
            result.error("busy", "A Ledger operation is already active.", null)
            return
        }
        val missing = requiredPermissions().filter {
            ActivityCompat.checkSelfPermission(activity, it) != PackageManager.PERMISSION_GRANTED
        }
        if (missing.isEmpty()) {
            result.success(true)
            return
        }
        if (permissionResult != null) {
            result.error("unavailable", nativeText(NativeString.nativeLedgerPermissionRequestActive), null)
            return
        }
        permissionResult = result
        ActivityCompat.requestPermissions(activity, missing.toTypedArray(), PERMISSION_REQUEST)
    }

    private fun startDiscovery(result: MethodChannel.Result) {
        if (sdkJobs[dmk] != null) {
            result.error("busy", "A Ledger operation is already active.", null)
            return
        }
        if (requiredPermissions().any {
                ActivityCompat.checkSelfPermission(activity, it) != PackageManager.PERMISSION_GRANTED
            }
        ) {
            result.error("permission_denied", "Bluetooth permission is required to find Ledger devices.", null)
            return
        }
        if (!dmk.isBluetoothBleSupported()) {
            result.error("unavailable", nativeText(NativeString.nativeLedgerBleUnsupportedAndroid), null)
            return
        }
        keyMissingObserver.stop()
        pairingInvalid = false
        discoveredDevices.clear()
        discoveryRequested = true
        if (eventSink != null) beginDiscovery()
        result.success(null)
    }

    private fun beginDiscovery() {
        if (sdkJobs[dmk] != null) {
            discoveryRequested = false
            emitError("busy", "A Ledger operation is already active.")
            return
        }
        val generation = ++discoveryGeneration
        val job = scope.launch(start = CoroutineStart.LAZY) {
            try {
                dmk.startDiscoveringDevices().collect { update ->
                    currentCoroutineContext().ensureActive()
                    if (generation != discoveryGeneration || closed) return@collect
                    when (update) {
                        is DiscoveryResult.DevicesDiscovered -> {
                            update.devices
                                .filter { it.connectivityType is ConnectivityType.Bluetooth }
                                .filter { it.ledgerDevice.bleInformation != null }
                                .forEach { discoveredDevices[it.uid] = it }
                            emit(
                                mapOf(
                                    "type" to "devices",
                                    "devices" to discoveredDevices.values.map {
                                        mapOf("id" to it.uid, "name" to it.name, "model" to it.ledgerDevice.name)
                                    },
                                ),
                            )
                        }
                        DiscoveryResult.Ended -> emit(mapOf("type" to "ended"))
                        DiscoveryResult.Failure.BluetoothDisabled -> emitError(
                            "bluetooth_off",
                            "Turn on Bluetooth to find Ledger devices.",
                        )
                        DiscoveryResult.Failure.BluetoothPermissionNotGranted -> emitError(
                            "permission_denied",
                            "Bluetooth permission is required to find Ledger devices.",
                        )
                        DiscoveryResult.Failure.LocationDisabled -> emitError(
                            "location_disabled",
                            "Location must be enabled for Bluetooth discovery on this Android version.",
                        )
                        DiscoveryResult.Failure.BluetoothBleNotSupported -> emitError(
                            "unavailable",
                            nativeText(NativeString.nativeLedgerBleUnsupportedAndroid),
                        )
                        is DiscoveryResult.Failure.Unknown -> emitError("unavailable", update.message)
                    }
                }
            } catch (_: CancellationException) {
                // stopDiscovery owns invalidation and SDK shutdown.
            } catch (_: Exception) {
                if (generation == discoveryGeneration && !closed) {
                    emitError("unavailable", nativeText(NativeString.nativeLedgerDiscoveryFailed))
                }
            }
        }
        discoveryJob = job
        sdkJobs[dmk] = job
        job.invokeOnCompletion {
            if (discoveryJob === job) discoveryJob = null
            if (sdkJobs[dmk] === job) sdkJobs.remove(dmk)
        }
        job.start()
    }

    private fun stopDiscovery() {
        discoveryGeneration++
        val wasDiscovering = discoveryJob != null || discoveryRequested
        discoveryJob?.cancel()
        discoveryRequested = false
        if (wasDiscovering) dmk.stopDiscoveringDevices()
    }

    private fun connect(call: MethodCall, result: MethodChannel.Result) {
        val deviceId = call.argument<String>("deviceId")
        if (deviceId.isNullOrBlank()) {
            result.error("disconnected", "The selected Ledger is no longer available.", null)
            return
        }
        launchOperation(result, newConnection = true) { request ->
            val device = discoveredDevices[deviceId] ?: rediscoverDevice(deviceId)
            currentCoroutineContext().ensureActive()
            // A failed cleanup must not be bypassed by a new connection.
            cleanupDevice?.let { stale ->
                dmk.disconnectDevice(stale)
                cleanupRequestedFor = stale.uid
                cleanupDevice = null
            }
            val connectionId = call.argument<String>("connectionId")
            keyMissingObserver.start(device.uid) {
                if (!pairingInvalid && !closed) {
                    pairingInvalid = true
                    connectionId?.let { onPairingInvalid?.invoke(it) }
                    operation?.takeIf { !it.cleanup && it.pending }?.let { active ->
                        active.keyMissing = true
                        active.error("pairing_invalid", PAIRING_INVALID_MESSAGE, null)
                        active.job.cancel()
                    }
                    if (operation == null && connectedDevice != null) disconnect(null)
                }
            }
            when (val connection = connectAfterCleanup(device)) {
                is ConnectionResult.Connected -> {
                    if (!request.pending) {
                        withContext(NonCancellable) {
                            cleanupDevice = connection.device
                            dmk.disconnectDevice(connection.device)
                            cleanupRequestedFor = connection.device.uid
                            cleanupDevice = null
                        }
                    } else {
                        currentCoroutineContext().ensureActive()
                        connectedDevice = connection.device
                        request.success(null)
                    }
                }
                is ConnectionResult.Disconnected -> connectionFailure(request, connection.failure)
            }
        }
    }

    private suspend fun connectAfterCleanup(device: DiscoveryDevice): ConnectionResult {
        // DMK releases its public session before asynchronous GATT teardown
        // removes the transport map. Only that precise post-cleanup condition
        // is safe to wait through; never replay APDUs or general connect errors.
        for (attempt in 0..50) {
            currentCoroutineContext().ensureActive()
            val result = dmk.connectDevice(device)
            val failure = (result as? ConnectionResult.Disconnected)?.failure
            if (cleanupRequestedFor != device.uid ||
                failure !is ConnectionResult.Failure.Unknown ||
                failure.msg != "Device already connected" || attempt == 50
            ) {
                if (result is ConnectionResult.Connected) cleanupRequestedFor = null
                return result
            }
            delay(100)
        }
        error("bounded connect retry must return")
    }

    private suspend fun rediscoverDevice(deviceId: String): DiscoveryDevice {
        try {
            return withTimeoutOrNull(15_000L) {
                dmk.startDiscoveringDevices().mapNotNull { update ->
                    when (update) {
                        is DiscoveryResult.DevicesDiscovered -> update.devices.firstOrNull {
                            it.uid == deviceId && it.connectivityType is ConnectivityType.Bluetooth &&
                                it.ledgerDevice.bleInformation != null
                        }
                        DiscoveryResult.Ended -> throw LedgerDiscoveryException(
                            "disconnected", "The selected Ledger is no longer available.",
                        )
                        DiscoveryResult.Failure.BluetoothDisabled -> throw LedgerDiscoveryException(
                            "bluetooth_off", "Turn on Bluetooth to connect to Ledger.",
                        )
                        DiscoveryResult.Failure.BluetoothPermissionNotGranted -> throw LedgerDiscoveryException(
                            "permission_denied", "Bluetooth permission is required to connect to Ledger.",
                        )
                        DiscoveryResult.Failure.LocationDisabled -> throw LedgerDiscoveryException(
                            "location_disabled", "Location must be enabled for Bluetooth discovery on this Android version.",
                        )
                        DiscoveryResult.Failure.BluetoothBleNotSupported -> throw LedgerDiscoveryException(
                            "unavailable", nativeText(NativeString.nativeLedgerBleUnsupportedAndroid),
                        )
                        is DiscoveryResult.Failure.Unknown -> throw LedgerDiscoveryException(
                            "unavailable", update.message,
                        )
                    }
                }.first().also { discoveredDevices[it.uid] = it }
            } ?: throw LedgerDiscoveryException(
                "disconnected", "Could not find the saved Ledger. Turn it on and try again.",
            )
        } finally {
            dmk.stopDiscoveringDevices()
        }
    }

    private class LedgerDiscoveryException(val code: String, message: String) : Exception(message)

    private fun disconnect(result: MethodChannel.Result?) {
        val previous = operation
        if (previous?.cleanup == true) {
            result?.error("busy", "A Ledger operation is already active.", null)
            return
        }
        previous?.cancel()
        stopDiscovery()
        val scan = discoveryJob
        val device = cleanupDevice ?: connectedDevice
        cleanupDevice = device
        connectedDevice = null
        // Reserve the slot synchronously, including while the cancelled SDK
        // request drains. Cleanup itself cannot be cancelled by UI navigation.
        launchOperation(result, cleanup = true) { request ->
            previous?.job?.join()
            scan?.join()
            // Cancellation can finish connecting after this cleanup was queued.
            // Recover that target (or a session inherited from an old handler)
            // only after the previous SDK job has drained.
            val target = cleanupDevice ?: device ?: dmk.getConnectedDevices().singleOrNull()
            if (target != null && !(previous?.retiredSession == true && previous.device?.uid == target.uid)) {
                cleanupDevice = target
                dmk.disconnectDevice(target)
                cleanupRequestedFor = target.uid
                cleanupDevice = null
            }
            request.success(null)
        }
    }

    private fun currentApp(result: MethodChannel.Result) {
        launchOperation(result) { request ->
            val device = requireConnected(request) ?: return@launchOperation
            queryApp(device, request)
        }
    }

    private suspend fun queryApp(device: ConnectedDevice, request: DeviceRequest) {
        currentCoroutineContext().ensureActive()
        request.device = device
        val app = withTimeout(APP_QUERY_TIMEOUT_MS) {
            dmk.executeCommand(device.uid, GetAppAndVersionCommand())
        }
        currentCoroutineContext().ensureActive()
        when (app) {
            is DeviceOperationResult.Success -> request.success(app.value.asFlutterMap())
            is DeviceOperationResult.Failure -> operationFailure(request, app.reason)
        }
    }

    private fun openZcashApp(result: MethodChannel.Result, testnet: Boolean) {
        launchOperation(result) { request ->
            val device = requireConnected(request) ?: return@launchOperation
            request.device = device
            val terminal = dmk.executeDeviceAction(device.uid, OpenApplicationDeviceAction(if (testnet) "Zcash Test" else "Zcash"))
                .first { it is DeviceActionResult.Success || it is DeviceActionResult.Failure }
            currentCoroutineContext().ensureActive()
            when (terminal) {
                is DeviceActionResult.Failure -> operationFailure(request, terminal.reason)
                is DeviceActionResult.Success -> queryApp(device, request)
                is DeviceActionResult.IntermediateValue -> error("terminal flow predicate")
            }
        }
    }

    private fun exchangeUfvk(call: MethodCall, result: MethodChannel.Result) {
        val first = parseCommand(call.argument("first"), result) ?: return
        val continuation = parseCommand(call.argument("continuation"), result) ?: return
        launchOperation(result) { request ->
            val device = requireConnected(request) ?: return@launchOperation
            val responses = mutableListOf<ByteArray>()
            val firstResponse = exchange(device.uid, first, request) ?: return@launchOperation
            responses += firstResponse
            if (!firstResponse.hasSuccessStatus()) {
                request.success(responses.map { it.asUnsignedList() })
                return@launchOperation
            }
            if (firstResponse.size < 4) {
                request.success(responses.map { it.asUnsignedList() })
                return@launchOperation
            }
            val expectedPayloadLength = 2 + ((firstResponse[0].toInt() and 0xff) shl 8) +
                (firstResponse[1].toInt() and 0xff)
            if (expectedPayloadLength > MAX_UFVK_RESPONSE) {
                request.success(responses.map { it.asUnsignedList() })
                return@launchOperation
            }
            var payloadLength = firstResponse.size - 2
            while (payloadLength < expectedPayloadLength) {
                val response = exchange(device.uid, continuation, request) ?: return@launchOperation
                responses += response
                if (!response.hasSuccessStatus()) {
                    request.success(responses.map { it.asUnsignedList() })
                    return@launchOperation
                }
                if (response.size == APDU_STATUS_SIZE) {
                    request.success(responses.map { it.asUnsignedList() })
                    return@launchOperation
                }
                payloadLength += response.size - 2
            }
            request.success(responses.map { it.asUnsignedList() })
        }
    }

    private fun exchangeApdus(call: MethodCall, result: MethodChannel.Result) {
        val values = call.argument<List<*>>("commands")
        if (values.isNullOrEmpty()) {
            result.error("unavailable", nativeText(NativeString.nativeLedgerApduListInvalid), null)
            return
        }
        val commands = mutableListOf<ApduCommand>()
        for (value in values) {
            val command = parseCommand(value as? Map<*, *>, result) ?: return
            commands += command
        }
        val progressId = call.argument<String>("progressId")
        launchOperation(result) { request ->
            val device = requireConnected(request) ?: return@launchOperation
            fun report(phase: String) { progressId?.let { onSigningProgress?.invoke(it, phase) } }
            report("sending")
            val responses = mutableListOf<ByteArray>()
            for (command in commands) {
                currentCoroutineContext().ensureActive()
                val startsReview = (command.ins == 0x56 || command.ins == 0x58) && command.p2 == 1
                if (startsReview) report("reviewing")
                val response = exchange(device.uid, command, request) ?: return@launchOperation
                if (startsReview && response.hasSuccessStatus()) report("finishing")
                responses += response
                if (!response.hasSuccessStatus()) break
            }
            request.success(responses.map { it.asUnsignedList() })
        }
    }

    // Every device command uses this owner, not just signing APDUs. Completion
    // of a cancelled SDK job (not delivery of its cancellation result) releases
    // the slot. Main-thread confinement makes result delivery exactly-once.
    private fun launchOperation(
        result: MethodChannel.Result?,
        cleanup: Boolean = false,
        newConnection: Boolean = false,
        block: suspend (DeviceRequest) -> Unit,
    ) {
        val sdkJob = sdkJobs[dmk]
        if (!cleanup && (operation != null || (sdkJob != null && sdkJob !== discoveryJob))) {
            result?.error("busy", "A Ledger operation is already active.", null)
            return
        }
        if (newConnection) {
            keyMissingObserver.stop()
            pairingInvalid = false
        }
        stopDiscovery()
        val scan = discoveryJob
        val request = DeviceRequest(result, cleanup)
        val job = scope.launch(
            context = if (cleanup) NonCancellable else kotlin.coroutines.EmptyCoroutineContext,
            start = CoroutineStart.LAZY,
        ) {
            try {
                if (cleanup) sdkJob?.join()
                scan?.join()
                currentCoroutineContext().ensureActive()
                invalidSessions[dmk]?.let { retireSession(it) }
                if (invalidSessions[dmk] != null) {
                    request.error("disconnected", "Could not reset the Ledger connection. Try again.", null)
                    return@launch
                }
                currentCoroutineContext().ensureActive()
                block(request)
            } catch (_: TimeoutCancellationException) {
                request.error("disconnected", "Ledger did not respond. Reconnect and try again.", null)
                retireSession(request.device)
                request.retiredSession = request.device != null && invalidSessions[dmk] == null
            } catch (_: CancellationException) {
                request.cancelResult()
                if (request.keyMissing && request.device == null) {
                    request.device = connectedDevice ?: dmk.getConnectedDevices().singleOrNull()
                }
                retireSession(request.device)
                request.retiredSession = request.device != null && invalidSessions[dmk] == null
            } catch (error: LedgerDiscoveryException) {
                request.error(error.code, error.message, null)
            } catch (_: SecurityException) {
                request.error("permission_denied", "Bluetooth permission is required to connect to Ledger.", null)
            } catch (_: Exception) {
                request.error("unavailable", nativeText(NativeString.nativeLedgerCommunicationFailed), null)
            }
        }
        request.job = job
        operation = request
        sdkJobs[dmk] = job
        job.invokeOnCompletion {
            request.cancelResult() // Includes cancellation before dispatch.
            if (operation === request) operation = null
            if (sdkJobs[dmk] === job) sdkJobs.remove(dmk)
        }
        job.start()
    }

    // DMK queues APDUs in its own session scope. Cancelling our await does not
    // cancel that queue. Keep sdkJobs owned until disconnect releases the SDK
    // session, including across Activity recreation. Failed teardown remains
    // quarantined and is retried before any new device work.
    private suspend fun retireSession(device: ConnectedDevice?) {
        if (device == null) return
        connectedDevice = null
        invalidSessions[dmk] = device
        withContext(NonCancellable) {
            try {
                dmk.disconnectDevice(device)
                invalidSessions.remove(dmk)
                cleanupRequestedFor = device.uid
                if (cleanupDevice?.uid == device.uid) cleanupDevice = null
            } catch (_: Exception) {
                // Keep the session quarantined until a later cleanup succeeds.
            }
        }
    }

    private fun cancelSigning(result: MethodChannel.Result) {
        keyMissingObserver.stop()
        pairingInvalid = false
        operation?.let { if (!it.cleanup) it.cancel() }
        result.success(null)
    }

    private class DeviceRequest(
        private var result: MethodChannel.Result?,
        val cleanup: Boolean,
    ) : MethodChannel.Result {
        lateinit var job: Job
        var device: ConnectedDevice? = null
        var retiredSession = false
        var keyMissing = false
        val pending: Boolean get() = result != null

        private fun takeResult(): MethodChannel.Result? = result.also { result = null }
        override fun success(value: Any?) { takeResult()?.success(value) }
        override fun error(code: String, message: String?, details: Any?) {
            takeResult()?.error(code, message, details)
        }
        override fun notImplemented() { takeResult()?.notImplemented() }
        fun cancelResult() { error("cancelled", "Ledger operation was cancelled.", null) }
        fun cancel() {
            cancelResult()
            job.cancel()
        }
    }

    private suspend fun exchange(
        uid: String,
        command: ApduCommand,
        request: DeviceRequest,
    ): ByteArray? {
        currentCoroutineContext().ensureActive()
        request.device = connectedDevice
        val operation = sendApdu(uid, command)
        currentCoroutineContext().ensureActive()
        return when (operation) {
            is DeviceOperationResult.Success -> operation.value
            is DeviceOperationResult.Failure -> {
                operationFailure(request, operation.reason)
                null
            }
        }
    }

    private suspend fun sendApdu(uid: String, command: ApduCommand): DeviceOperationResult<ByteArray> {
        val packet = apdu {
            classInstruction = command.cla.toByte()
            instructionMethod = command.ins.toByte()
            parameter1 = command.p1.toByte()
            parameter2 = command.p2.toByte()
            data = command.data
        }
        // DMK 0.0.4's UniqueApduPayload requires fewer than 255 data bytes.
        // Its chunk payload emits exactly one APDU for 255 bytes. Keep the
        // Rust plan's headers intact: P1/P2 describe the whole Zcash stream,
        // not the SDK's first/last chunk. parseCommand rejects larger inputs.
        val payload = if (command.data.size == 255) {
            chunkApduPayload { _, _ -> packet }
        } else {
            uniqueApduPayload(packet)
        }
        return dmk.sendApdu(uid, payload)
    }

    private fun ByteArray.hasSuccessStatus(): Boolean =
        size >= 2 && this[size - 2] == 0x90.toByte() && last() == 0.toByte()

    private fun ByteArray.asUnsignedList(): List<Int> = map { it.toInt() and 0xff }

    private fun requireConnected(result: MethodChannel.Result): ConnectedDevice? {
        if (pairingInvalid) {
            result.error("pairing_invalid", PAIRING_INVALID_MESSAGE, null)
            return null
        }
        if (cleanupDevice != null) {
            result.error("disconnected", "Reconnect the Ledger to finish connection cleanup.", null)
            return null
        }
        if (connectedDevice == null) {
            connectedDevice = dmk.getConnectedDevices().singleOrNull()
        }
        return connectedDevice ?: run {
            result.error("disconnected", "Select and connect a Ledger first.", null)
            null
        }
    }

    private fun connectionFailure(result: MethodChannel.Result, failure: ConnectionResult.Failure) {
        when (failure) {
            ConnectionResult.Failure.PairingFailed -> result.error(
                "pairing_rejected",
                "Ledger Bluetooth pairing was rejected or failed.",
                null,
            )
            ConnectionResult.Failure.PermissionNotGranted -> result.error(
                "permission_denied",
                "Bluetooth permission is required to connect to Ledger.",
                null,
            )
            ConnectionResult.Failure.DeviceConnectivityBluetoothDisabled -> result.error(
                "bluetooth_off",
                "Turn on Bluetooth to connect to Ledger.",
                null,
            )
            else -> result.error("disconnected", "Could not connect to the selected Ledger: $failure", null)
        }
    }

    private fun operationFailure(result: MethodChannel.Result, reason: DeviceOperationFailureReason) {
        when (reason) {
            OpenApplicationCommandFailureReason.UserConsentRejected -> result.error(
                "rejected", "The Ledger request was rejected on the device.", null,
            )
            DeviceOperationFailureReason.DeviceBusy -> result.error(
                "busy", "Another Ledger operation is still active.", null,
            )
            DeviceOperationFailureReason.DeviceLocked -> result.error(
                "locked",
                "Unlock your Ledger and reopen the Zcash app.",
                null,
            )
            DeviceOperationFailureReason.DeviceDisconnected,
            DeviceOperationFailureReason.DeviceNotFound,
            DeviceOperationFailureReason.NoResponse,
            -> result.error("disconnected", "The Ledger disconnected. Reconnect and try again.", null)
            else -> result.error(
                "unavailable",
                nativeText(NativeString.nativeLedgerOperationFailed, "reason" to reason.toString()),
                null,
            )
        }
    }

    private fun parseCommand(value: Map<*, *>?, result: MethodChannel.Result): ApduCommand? {
        val cla = value?.get("cla") as? Int
        val ins = value?.get("ins") as? Int
        val p1 = value?.get("p1") as? Int
        val p2 = value?.get("p2") as? Int
        val data = when (val raw = value?.get("data")) {
            is ByteArray -> raw
            is List<*> -> if (raw.all { it is Number }) {
                raw.map { (it as Number).toByte() }.toByteArray()
            } else {
                null
            }
            else -> null
        }
        if (
            cla == null || cla !in 0..255 ||
            ins == null || ins !in 0..255 ||
            p1 == null || p1 !in 0..255 ||
            p2 == null || p2 !in 0..255 ||
            data == null || data.size > 255
        ) {
            result.error("unavailable", nativeText(NativeString.nativeLedgerApduArgumentsInvalid), null)
            return null
        }
        return ApduCommand(cla, ins, p1, p2, data)
    }

    private fun emit(value: Map<String, Any?>) {
        eventSink?.success(value)
    }

    private fun emitError(code: String, message: String) {
        emit(mapOf("type" to "error", "code" to code, "message" to message))
    }

    private fun requiredPermissions(): List<String> = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
        listOf(Manifest.permission.BLUETOOTH_SCAN, Manifest.permission.BLUETOOTH_CONNECT)
    } else {
        listOf(Manifest.permission.ACCESS_FINE_LOCATION)
    }

    private fun AppAndVersion.asFlutterMap(): Map<String, String> =
        mapOf("name" to appName, "version" to appVersion)

    private data class ApduCommand(
        val cla: Int,
        val ins: Int,
        val p1: Int,
        val p2: Int,
        val data: ByteArray,
    )

    companion object {
        private const val PAIRING_INVALID_MESSAGE = "Your Bluetooth pairing is no longer valid. Forget this Ledger in Bluetooth settings, then reconnect."
        // DMK survives Activity recreation. A new handler must also wait for
        // the previous handler's non-cooperative command/cleanup to finish.
        // Accessed only on Main; entries are removed on actual job completion.
        private val sdkJobs = mutableMapOf<DeviceManagementKitApi, Job>()
        private val invalidSessions = mutableMapOf<DeviceManagementKitApi, ConnectedDevice>()
        internal const val APP_QUERY_TIMEOUT_MS = 10_000L
        const val METHOD_CHANNEL = "com.zcash.wallet/ledger_mobile"
        const val EVENT_CHANNEL = "com.zcash.wallet/ledger_mobile/discovery"
        private const val PERMISSION_REQUEST = 0x4c45
        private const val APDU_STATUS_SIZE = 2
        private const val MAX_UFVK_RESPONSE = 8 * 1024
    }
}

private object LedgerDmkHolder {
    private var instance: DeviceManagementKitApi? = null

    @Synchronized
    fun get(activity: Activity): DeviceManagementKitApi {
        return instance ?: deviceManagementKit {
            context = activity.applicationContext
            // SDK debug logs include raw APDUs and responses; keep them disabled.
            enableLog = false
        }.also { instance = it }
    }
}
