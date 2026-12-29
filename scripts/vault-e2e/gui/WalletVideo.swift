// Test input for Vault's existing CameraBridge. All frames stay in memory.
// Binary account, request and response frames use the Simulator's Vision
// byte-mode reader. Only the receive screen contains an ordinary text QR.
final class VideoSource {
    enum Failure { case cancelled, unavailable }
    static func permission(_ input: CameraInput, reply: (Bool) -> Void) { reply(input == .screen) }

    private static var channel: FlutterMethodChannel?
    private static weak var active: VideoSource?
    private let frame: (CVPixelBuffer, Data?) -> Void

    init(_ input: CameraInput, frame: @escaping (CVPixelBuffer, Data?) -> Void,
         failure: @escaping (Failure) -> Void) {
        precondition(input == .screen)
        self.frame = frame
    }

    func start() { Self.active = self }

    func stop(_ completion: @escaping (Bool) -> Void) {
        if Self.active === self { Self.active = nil }
        completion(true)
    }

    static func connect(_ controller: FlutterViewController) {
        channel = FlutterMethodChannel(name: "vault.wallet/optical",
                                       binaryMessenger: controller.engine.binaryMessenger)
        channel?.setMethodCallHandler { call, reply in
            if call.method == "ready" { return reply(active != nil) }
            guard let encoded = call.arguments as? FlutterStandardTypedData,
                  encoded.data.count < 4 * 1024 * 1024,
                  let image = CIImage(data: encoded.data), image.extent.width <= 1024,
                  image.extent.height <= 2048,
                  let pixels = try? SyntheticFrames.pixels(image) else {
                return reply(nil)
            }
            if call.method == "address" {
                let request = VNDetectBarcodesRequest()
                request.symbologies = [.qr]
                let handler = VNImageRequestHandler(cvPixelBuffer: pixels, options: [:])
                guard (try? handler.perform([request])) != nil,
                      let results = request.results, results.count == 1 else {
                    return reply(nil)
                }
                return reply(results[0].payloadStringValue)
            }
            guard let decoded = try? BinaryQR.read(pixels) else { return reply(nil) }
            switch call.method {
            case "capture":
                reply(FlutterStandardTypedData(bytes: decoded))
            case "present":
                guard let camera = active else { return reply(false) }
                camera.frame(pixels, decoded)
                reply(true)
            default:
                reply(FlutterMethodNotImplemented)
            }
        }
    }
}
