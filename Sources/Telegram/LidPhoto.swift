import AppKit
import AVFoundation
import CoreImage
import IOKit
import Security
import Combine

@MainActor
final class LidPhoto: NSObject, ObservableObject {
    private struct Destination: Codable {
        let token: String
        let chatID: Int64
    }

    private static let enabledKey = "LidPhotoEnabled"
    private let keychainQuery: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "local.mrhandy",
        kSecAttrAccount as String: "telegram-lid-photo"
    ]
    private var destination: Destination?
    private var port: IONotificationPortRef?
    private var root: io_service_t = 0
    private var interest: io_object_t = 0
    private var wasClosed: Bool?
    private var pending: Task<Void, Never>?
    @Published private(set) var status = "Съёмка выключена"
    @Published private(set) var enabled = false
    @Published private(set) var isChanging = false
    private let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.waitsForConnectivity = true
        configuration.timeoutIntervalForResource = 30
        return URLSession(configuration: configuration)
    }()

    func restore() {
        if UserDefaults.standard.bool(forKey: Self.enabledKey) {
            do { try start() } catch { status = error.localizedDescription }
        }
    }

    var configuredChatID: String {
        do { return String(try loadDestination().chatID) } catch { status = error.localizedDescription; return "" }
    }

    func configure(token: String, chatID: String) {
        let value = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.range(of: #"^[0-9]+:[A-Za-z0-9_-]+$"#, options: .regularExpression) != nil,
              let identifier = Int64(chatID.trimmingCharacters(in: .whitespacesAndNewlines)), identifier > 0 else {
            status = "Проверь токен бота и числовой ID личного чата."
            return
        }
        do {
            try saveDestination(Destination(token: value, chatID: identifier))
            stop()
            UserDefaults.standard.set(false, forKey: Self.enabledKey)
            status = "Настройки сохранены. Включи «Снимок при открытии крышки»."
        } catch { status = error.localizedDescription }
    }

    func toggle(completion: @escaping () -> Void) {
        guard !isChanging else { completion(); return }
        if port != nil {
            stop()
            UserDefaults.standard.set(false, forKey: Self.enabledKey)
            completion()
            return
        }
        isChanging = true
        Task {
            defer { isChanging = false; completion() }
            do { _ = try loadDestination() } catch {
                status = error.localizedDescription
                return
            }
            if AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined {
                _ = await AVCaptureDevice.requestAccess(for: .video)
            }
            do {
                try start()
                UserDefaults.standard.set(true, forKey: Self.enabledKey)
            } catch { status = error.localizedDescription }
        }
    }

    private func loadDestination() throws -> Destination {
        var query = keychainQuery
        query[kSecReturnData as String] = true
        var result: CFTypeRef?
        let code = SecItemCopyMatching(query as CFDictionary, &result)
        if code == errSecItemNotFound { throw Failure.message("Сначала настрой Telegram во вкладке «Настройки».") }
        guard code == errSecSuccess else {
            let reason = SecCopyErrorMessageString(code, nil) as String? ?? "Неизвестная ошибка"
            throw Failure.message(
                "Нет доступа к настройкам Telegram в Связке ключей (\(code)): \(reason). Разблокируй Связку ключей и разреши доступ Mr Handy, если macOS его запросит."
            )
        }
        guard let data = result as? Data,
            let saved = try? JSONDecoder().decode(Destination.self, from: data)
        else {
            throw Failure.message("Сохранённые настройки Telegram повреждены. Сохрани токен и ID чата заново.")
        }
        return saved
    }

    private func saveDestination(_ value: Destination) throws {
        let data = try JSONEncoder().encode(value)
        let attributes = [kSecValueData as String: data]
        var code = SecItemUpdate(keychainQuery as CFDictionary, attributes as CFDictionary)
        if code == errSecItemNotFound {
            code = SecItemAdd(keychainQuery.merging(attributes) { _, new in new } as CFDictionary, nil)
        }
        guard code == errSecSuccess else {
            throw Failure.message("Не удалось сохранить настройки Telegram в Связке ключей.")
        }
    }

    private func start() throws {
        guard port == nil else { return }
        let saved = try loadDestination()
        guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized else {
            throw Failure.message("Разреши Mr Handy доступ к камере в настройках конфиденциальности macOS.")
        }

        root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard root != 0, let initialState = readLid(),
              let notificationPort = IONotificationPortCreate(kIOMainPortDefault) else {
            stop()
            throw Failure.message("Не удалось определить состояние крышки.")
        }
        port = notificationPort
        wasClosed = initialState
        destination = saved
        IONotificationPortSetDispatchQueue(notificationPort, .main)
        let result = IOServiceAddInterestNotification(
            notificationPort, root, kIOGeneralInterest, { context, _, message, argument in
                // kIOPMMessageClamshellStateChange is a function-like macro in the SDK.
                guard message == 0xe0034100, let context else { return }
                let closed = (UInt(bitPattern: argument) & 1) != 0
                MainActor.assumeIsolated {
                    Unmanaged<LidPhoto>.fromOpaque(context).takeUnretainedValue().observe(closed)
                }
            }, Unmanaged.passUnretained(self).toOpaque(), &interest
        )
        guard result == KERN_SUCCESS else {
            stop()
            throw Failure.message("Не удалось подписаться на события крышки.")
        }
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(self, selector: #selector(refreshLid),
                              name: NSWorkspace.didWakeNotification, object: nil)
        workspace.addObserver(self, selector: #selector(refreshLid),
                              name: NSWorkspace.willSleepNotification, object: nil)
        enabled = true
        status = "Съёмка включена. Ожидаю открытия крышки."
    }

    private func stop() {
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        pending?.cancel()
        if interest != 0 { IOObjectRelease(interest); interest = 0 }
        if let port { IONotificationPortDestroy(port); self.port = nil }
        if root != 0 { IOObjectRelease(root); root = 0 }
        destination = nil
        wasClosed = nil
        enabled = false
        status = "Съёмка выключена"
    }

    private func readLid() -> Bool? {
        guard root != 0 else { return nil }
        return IORegistryEntryCreateCFProperty(root, "AppleClamshellState" as CFString,
                                              kCFAllocatorDefault, 0)?.takeRetainedValue() as? Bool
    }

    @objc private func refreshLid() {
        if let closed = readLid() { observe(closed) }
    }

    private func observe(_ closed: Bool) {
        guard port != nil else { return }
        let opened = wasClosed == true && !closed
        wasClosed = closed
        if closed { pending?.cancel() }
        guard opened, let destination else { return }

        // Serialize camera sessions if the lid closes and reopens during a capture.
        let previous = pending
        pending = Task {
            await previous?.value
            guard !Task.isCancelled else { return }
            status = "Снимаю и отправляю фото…"
            do {
                let data = try await PhotoCapture.take()
                try Task.checkCancellation()
                guard readLid() == false else { return }
                try await send(data, to: destination)
                try Task.checkCancellation()
                status = "Фото отправлено · " + Date().formatted(date: .abbreviated, time: .shortened)
            } catch {
                if !Task.isCancelled {
                    status = (error as? Failure)?.localizedDescription ?? "Не удалось отправить фото. Проверь соединение с Telegram."
                }
            }
        }
    }

    private func send(_ photo: Data, to destination: Destination) async throws {
        let url = URL(string: "https://api.telegram.org/bot\(destination.token)/sendPhoto")!
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        let boundary = UUID().uuidString
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        var body = Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"chat_id\"\r\n\r\n\(destination.chatID)\r\n".utf8)
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"photo\"; filename=\"lid.jpg\"\r\nContent-Type: image/jpeg\r\n\r\n".utf8))
        body.append(photo)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        let (data, response) = try await session.upload(for: request, from: body)
        struct Reply: Decodable { let ok: Bool }
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              (try? JSONDecoder().decode(Reply.self, from: data).ok) == true else {
            throw Failure.message("Telegram отклонил фото. Проверь токен, ID чата и нажми Start у бота.")
        }
    }
}

private enum Failure: LocalizedError {
    case message(String)
    var errorDescription: String? {
        switch self { case .message(let text): return text }
    }
}

private final class PhotoCapture: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    // Session operations and continuation state stay on this queue.
    private static let queue = DispatchQueue(label: "local.mrhandy.camera")
    private let session = AVCaptureSession()
    private let output = AVCaptureVideoDataOutput()
    private static let imageContext = CIContext()
    private static let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    private var firstFrameTime: DispatchTime?
    private var acceptedFrame = false
    private var continuation: CheckedContinuation<Data, Error>?

    static func take() async throws -> Data {
        let capture = PhotoCapture()
        return try await withCheckedThrowingContinuation { continuation in
            queue.async {
                capture.continuation = continuation
                capture.start()
                queue.asyncAfter(deadline: .now() + 8) {
                    let message = capture.firstFrameTime == nil
                        ? "Камера не вернула кадр за 8 секунд."
                        : "За 8 секунд не удалось получить изображение с камеры."
                    capture.finish(.failure(Failure.message(message)))
                }
            }
        }
    }

    private func start() {
        guard let camera = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .unspecified),
              let input = try? AVCaptureDeviceInput(device: camera),
              session.canAddInput(input), session.canAddOutput(output) else {
            finish(.failure(Failure.message("Встроенная камера недоступна.")))
            return
        }
        session.sessionPreset = .high
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: Self.queue)
        session.addInput(input)
        session.addOutput(output)
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        session.startRunning()
        if !session.isRunning {
            finish(.failure(Failure.message("Не удалось запустить встроенную камеру.")))
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        guard continuation != nil, !acceptedFrame, CMSampleBufferDataIsReady(sampleBuffer),
              let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let now = DispatchTime.now()
        if firstFrameTime == nil { firstFrameTime = now }
        guard let firstFrameTime, now >= firstFrameTime + .seconds(1) else { return }

        guard Self.hasVisiblePixels(buffer) else { return }
        let image = CIImage(cvPixelBuffer: buffer)
        let data = Self.imageContext.jpegRepresentation(of: image, colorSpace: Self.colorSpace)
        guard let data else { return }
        acceptedFrame = true
        Self.queue.async { self.finish(.success(data)) }
    }

    private static func hasVisiblePixels(_ buffer: CVPixelBuffer) -> Bool {
        guard CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA,
              CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return false }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return false }
        let pixels = base.assumingMemoryBound(to: UInt8.self)
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
        for y in stride(from: 0, to: height, by: max(1, height / 36)) {
            for x in stride(from: 0, to: width, by: max(1, width / 64)) {
                let offset = y * rowBytes + x * 4
                if max(pixels[offset], pixels[offset + 1], pixels[offset + 2]) > 8 { return true }
            }
        }
        return false
    }

    private func finish(_ result: Result<Data, Error>) {
        guard let continuation else { return }
        self.continuation = nil
        output.setSampleBufferDelegate(nil, queue: nil)
        if session.isRunning { session.stopRunning() }
        continuation.resume(with: result)
    }
}
