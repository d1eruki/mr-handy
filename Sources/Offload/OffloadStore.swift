import AppKit
import CryptoKit

struct OffloadEntry: Codable, Identifiable, Sendable {
    let id: UUID
    let name: String
    let version: String
    let icon: Data?
    let bytes: Int64
    let digest: Data
    let contents: Data
    var pendingUpload: Bool?

    var original: URL { AppArchive.apps.appendingPathComponent(name) }
    var archive: URL { AppArchive.cloud.appendingPathComponent(id.uuidString + ".tar.gz") }
    var record: URL { AppArchive.catalog.appendingPathComponent(id.uuidString + ".json") }
}

struct OffloadError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

enum AppArchive {
    static let fm = FileManager.default
    static let apps = URL(fileURLWithPath: "/Applications", isDirectory: true)
    static let drive = fm.homeDirectoryForCurrentUser.appendingPathComponent(
        "Library/Mobile Documents/com~apple~CloudDocs")
    static let cloud = drive.appendingPathComponent("Mr Handy/Applications")
    static let catalog = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Mr Handy/Offload")

    static func application(in source: URL) throws -> URL {
        guard source.deletingLastPathComponent().path == apps.path,
            source.resolvingSymlinksInPath().path == source.path,
            source.lastPathComponent != "Utilities", !source.lastPathComponent.hasPrefix("."),
            !Bundle.main.bundleURL.path.hasPrefix(source.path + "/"),
            source.path != Bundle.main.bundleURL.path
        else {
            throw OffloadError("Выбери приложение или его папку в /Applications.")
        }
        let items =
            source.pathExtension == "app"
            ? [source] : try fm.contentsOfDirectory(at: source, includingPropertiesForKeys: nil)
        guard
            let app = items.filter({
                $0.pathExtension == "app" && $0.resolvingSymlinksInPath().path == $0.path
                    && Bundle(url: $0)?.executableURL != nil
            })
            .sorted(by: { $0.lastPathComponent < $1.lastPathComponent }).first,
            !items.contains(where: {
                $0.pathExtension == "app" && Bundle(url: $0)?.bundleIdentifier == "local.mrhandy"
            })
        else {
            throw OffloadError(
                "Нужно выбрать приложение или папку с приложением. Сам Mr Handy сгрузить нельзя.")
        }
        return app
    }

    static func checkClosed(_ source: URL) throws {
        if NSWorkspace.shared.runningApplications.contains(where: {
            guard let path = $0.bundleURL?.path else { return false }
            return path == source.path || path.hasPrefix(source.path + "/")
        }) {
            throw OffloadError("Сначала закрой приложения из выбранной папки.")
        }
    }

    static func tar(_ args: [String]) async throws {
        try Task.checkCancellation()
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        task.arguments = args
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        try task.run()
        do {
            while task.isRunning {
                try await Task.sleep(for: .milliseconds(300))
                if args.first != "-tzf" {
                    let free = try URL(fileURLWithPath: apps.path).resourceValues(forKeys: [
                        .volumeAvailableCapacityKey
                    ]).volumeAvailableCapacity
                    if let free, free < 512 * 1024 * 1024 {
                        throw OffloadError("Слишком мало свободного места. Операция остановлена.")
                    }
                }
            }
        } catch {
            if task.isRunning { task.terminate() }
            task.waitUntilExit()
            throw error
        }
        guard task.terminationStatus == 0 else {
            throw OffloadError("Ошибка архива. Проверь доступ и свободное место.")
        }
    }

    static func hash(_ url: URL) throws -> Data {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var digest = SHA256()
        while let data = try file.read(upToCount: 1024 * 1024), !data.isEmpty {
            try Task.checkCancellation()
            digest.update(data: data)
        }
        return Data(digest.finalize())
    }

    static func snapshot(_ root: URL) throws -> (bytes: Int64, contents: Data) {
        var bytes: Int64 = 0
        var digest = SHA256()
        func visit(_ directory: URL) throws {
            let keys: Set<URLResourceKey> = [
                .isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .isExecutableKey,
            ]
            let items = try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys))
            for item in items.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                try Task.checkCancellation()
                let values = try item.resourceValues(forKeys: keys)
                digest.update(data: Data(item.lastPathComponent.utf8))
                if values.isSymbolicLink == true {
                    digest.update(data: Data([0, 1]))
                    digest.update(data: Data(try fm.destinationOfSymbolicLink(atPath: item.path).utf8))
                } else if values.isDirectory == true {
                    digest.update(data: Data([0, 2]))
                    try visit(item)
                } else if values.isRegularFile == true, let size = values.fileSize {
                    digest.update(data: Data([0, 3, values.isExecutable == true ? 1 : 0]))
                    bytes += Int64(size)
                    digest.update(data: try hash(item))
                } else {
                    throw OffloadError("В папке есть неподдерживаемый файл.")
                }
                digest.update(data: Data([0]))
            }
        }
        try visit(root)
        return (bytes, Data(digest.finalize()))
    }

    static func space(_ bytes: Int64) throws {
        let free = try apps.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage
        if let free, free < bytes {
            throw OffloadError(
                "Недостаточно места. Для операции нужно около \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))."
            )
        }
    }

    static func waitForCloud(_ url: URL, uploading: Bool) async throws {
        while true {
            try Task.checkCancellation()
            let values = try URL(fileURLWithPath: url.path).resourceValues(forKeys: [
                .ubiquitousItemIsUploadedKey, .ubiquitousItemUploadingErrorKey,
                .ubiquitousItemDownloadingStatusKey, .ubiquitousItemDownloadingErrorKey,
                .ubiquitousItemHasUnresolvedConflictsKey,
            ])
            if values.ubiquitousItemHasUnresolvedConflicts == true {
                throw OffloadError("Конфликт версий в iCloud Drive.")
            }
            if let error = uploading
                ? values.ubiquitousItemUploadingError : values.ubiquitousItemDownloadingError
            {
                throw error
            }
            if uploading
                ? values.ubiquitousItemIsUploaded == true : values.ubiquitousItemDownloadingStatus == .current
            {
                return
            }
            try await Task.sleep(for: .seconds(1))
        }
    }

    static func isPermissionError(_ error: NSError) -> Bool {
        if error.domain == NSCocoaErrorDomain {
            if [NSFileWriteNoPermissionError, NSFileReadNoPermissionError].contains(error.code) {
                return true
            }
            if let cause = error.userInfo[NSUnderlyingErrorKey] as? NSError {
                return isPermissionError(cause)
            }
        }
        return error.domain == NSPOSIXErrorDomain && [Int(EACCES), Int(EPERM)].contains(error.code)
    }

    private static func identity(_ url: URL) throws -> String {
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else {
            throw OffloadError("Не удалось проверить папку перед переносом в Корзину.")
        }
        return "\(info.st_dev):\(info.st_ino)"
    }

    static func moveToTrash(_ source: URL, requestingAccess: @Sendable () async -> Void) async throws {
        let original = try identity(source)
        do {
            try fm.trashItem(at: source, resultingItemURL: nil)
            return
        } catch {
            guard isPermissionError(error as NSError) else { throw error }
        }

        _ = try application(in: source)
        let trash = try fm.url(
            for: .trashDirectory, in: .userDomainMask, appropriateFor: source, create: false)
        let trashID = try identity(trash)
        guard original.split(separator: ":").first == trashID.split(separator: ":").first,
            try identity(source) == original
        else {
            throw OffloadError("Папка изменилась или Корзина находится на другом диске.")
        }
        let destination = trash.appendingPathComponent(source.lastPathComponent)
        guard !fm.fileExists(atPath: destination.path) else {
            throw OffloadError("В Корзине уже есть объект с таким именем. Оригинал остался на месте.")
        }
        // Pass paths as data and recheck both directories after authorization.
        let script = """
            on run argv
                set src to quoted form of (item 1 of argv)
                set binDir to quoted form of (item 2 of argv)
                set dst to quoted form of (item 3 of argv)
                set checkSource to "test \\"$(/usr/bin/stat -f '%d:%i' " & src & ")\\" = " & quoted form of (item 4 of argv)
                set checkTrash to "test \\"$(/usr/bin/stat -f '%d:%i' .)\\" = " & quoted form of (item 5 of argv)
                set cmd to "cd -P " & binDir & " && " & checkTrash & " && " & checkSource & " && test ! -e " & dst & " && test ! -L " & dst & " && /bin/mv -hn " & src & " " & dst
                try
                    do shell script cmd with prompt (item 6 of argv) with administrator privileges
                on error number -128
                    return "cancelled"
                end try
            end run
            """
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = [
            "-e", script, source.path, trash.path, "./" + source.lastPathComponent,
            original, trashID, "Mr Handy просит разрешить перенос «\(source.lastPathComponent)» в Корзину.",
        ]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        await requestingAccess()
        try Task.checkCancellation()
        try checkClosed(source)
        try process.run()
        process.waitUntilExit()
        let result = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        if result.trimmingCharacters(in: .whitespacesAndNewlines) == "cancelled" { throw CancellationError() }
        guard process.terminationStatus == 0, !fm.fileExists(atPath: source.path),
            try identity(destination) == original
        else {
            throw OffloadError("Не удалось подтвердить перенос в Корзину. Проверь права и наличие оригинала.")
        }
    }

    static func pack(
        _ source: URL, version: String, icon: Data?, requestingAccess: @Sendable () async -> Void = {},
        report: @Sendable (String) async -> Void
    )
        async throws
    {
        _ = try application(in: source)
        try checkClosed(source)
        guard fm.isUbiquitousItem(at: drive) else {
            throw OffloadError("Включи iCloud Drive и проверь доступ к нему.")
        }
        let (bytes, contents) = try snapshot(source)
        try fm.createDirectory(at: catalog, withIntermediateDirectories: true)
        try fm.createDirectory(at: cloud, withIntermediateDirectories: true)
        let id = UUID()
        let temp = catalog.appendingPathComponent(id.uuidString + ".tar.gz")
        defer { try? fm.removeItem(at: temp) }
        await report("Создаю архив…")
        try await tar(["-czf", temp.path, "-C", apps.path, "--", source.lastPathComponent])
        await report("Проверяю архив…")
        try await tar(["-tzf", temp.path])
        let entry = OffloadEntry(
            id: id, name: source.lastPathComponent, version: version, icon: icon, bytes: bytes,
            digest: try hash(temp), contents: contents, pendingUpload: true)
        try fm.moveItem(at: temp, to: entry.archive)
        var saved = false
        defer { if !saved { try? fm.removeItem(at: entry.archive) } }
        await report("Проверяю копию в папке iCloud Drive…")
        guard try hash(entry.archive) == entry.digest else {
            throw OffloadError("Архив изменился. Оригинал сохранён.")
        }
        try Task.checkCancellation()
        try checkClosed(source)
        await report("Сверяю оригинал…")
        guard try snapshot(source).contents == contents else {
            throw OffloadError("Содержимое изменилось. Повтори сгрузку.")
        }
        try JSONEncoder().encode(entry).write(to: entry.record, options: .atomic)
        do {
            try Task.checkCancellation()
            try checkClosed(source)
            try await moveToTrash(source, requestingAccess: requestingAccess)
            saved = true
        } catch {
            if fm.fileExists(atPath: source.path) {
                try? fm.removeItem(at: entry.record)
            } else {
                saved = true
            }
            throw error
        }
    }

    static func finishUpload(_ entry: OffloadEntry) async throws {
        try await waitForCloud(entry.archive, uploading: true)
        let values = try entry.archive.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey])
        if values.ubiquitousItemDownloadingStatus != .notDownloaded {
            guard try hash(entry.archive) == entry.digest else {
                throw OffloadError("Архив изменился. Сохрани оригинал в Корзине.")
            }
            try Task.checkCancellation()
            try fm.evictUbiquitousItem(at: entry.archive)
        }
        var complete = entry
        complete.pendingUpload = nil
        try JSONEncoder().encode(complete).write(to: entry.record, options: .atomic)
    }

    static func restore(_ entry: OffloadEntry, report: @Sendable (String) async -> Void) async throws {
        guard entry.name == entry.original.lastPathComponent, ![".", ".."].contains(entry.name),
            !fm.fileExists(atPath: entry.original.path)
        else { throw OffloadError("Путь занят или недоступен. Файлы не заменены.") }
        guard fm.isUbiquitousItem(at: drive) else { throw OffloadError("Проверь доступ к iCloud Drive.") }
        let archive = entry.archive
        let values = try archive.resourceValues(forKeys: [.fileSizeKey, .ubiquitousItemDownloadingStatusKey])
        try space(
            entry.bytes
                + (values.ubiquitousItemDownloadingStatus == .current ? 0 : Int64(values.fileSize ?? 0)))
        if values.ubiquitousItemDownloadingStatus != .current {
            await report("Скачиваю из iCloud Drive…")
            try fm.startDownloadingUbiquitousItem(at: archive)
            try await waitForCloud(archive, uploading: false)
        }
        try Task.checkCancellation()
        await report("Проверяю архив…")
        let stage = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(
            at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: stage) }
        let local = stage.appendingPathComponent("backup.tar.gz")
        try fm.copyItem(at: archive, to: local)
        guard try hash(local) == entry.digest else {
            throw OffloadError("Архив повреждён. Восстановление остановлено.")
        }
        await report("Распаковываю приложение…")
        let output = stage.appendingPathComponent("output")
        try fm.createDirectory(at: output, withIntermediateDirectories: false)
        try await tar(["-xzf", local.path, "-C", output.path])
        try Task.checkCancellation()
        let restored = output.appendingPathComponent(entry.name)
        await report("Сверяю файлы…")
        guard try snapshot(restored).contents == entry.contents else {
            throw OffloadError("Содержимое не совпало. Архив сохранён.")
        }
        try Task.checkCancellation()
        try fm.moveItem(at: restored, to: entry.original)
        do {
            try fm.removeItem(at: entry.record)
            try fm.removeItem(at: archive)
        } catch { throw OffloadError("Приложение восстановлено. Не удалось удалить архив или запись о нём.") }
    }
}

@MainActor
final class OffloadStore: ObservableObject {
    @Published var entries: [OffloadEntry] = []
    @Published var status = ""
    @Published private(set) var requestingAccess = false
    @Published var task: Task<Void, Never>?

    @Published private(set) var uploadErrors: [UUID: String] = [:]
    private var uploads: [UUID: Task<Void, Never>] = [:]

    init() { reload() }

    deinit {
        for upload in uploads.values { upload.cancel() }
    }

    private func monitor(_ entry: OffloadEntry) {
        let id = entry.id
        guard entry.pendingUpload == true, uploads[id] == nil else { return }
        uploads[id] = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    try await AppArchive.finishUpload(entry)
                    self?.uploads[id] = nil
                    self?.uploadErrors[id] = nil
                    if let self, let index = self.entries.firstIndex(where: { $0.id == id }) {
                        self.entries[index].pendingUpload = nil
                    }
                    return
                } catch is CancellationError { return } catch {
                    self?.uploadErrors[id] = error.localizedDescription
                    try? await Task.sleep(for: .seconds(30))
                    self?.uploadErrors[id] = nil
                }
            }
        }
    }

    func reload() {
        do {
            guard FileManager.default.fileExists(atPath: AppArchive.catalog.path) else { return }
            entries = try FileManager.default.contentsOfDirectory(
                at: AppArchive.catalog, includingPropertiesForKeys: nil
            )
            .filter { $0.pathExtension == "json" }
            .map { try JSONDecoder().decode(OffloadEntry.self, from: Data(contentsOf: $0)) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            for entry in entries { monitor(entry) }
        } catch { status = error.localizedDescription }
    }

    func run(source: URL? = nil, entry: OffloadEntry? = nil) {
        guard task == nil else { return }
        status = "Проверяю файлы…"
        task = Task {
            defer {
                requestingAccess = false
                task = nil
                reload()
            }
            let report: @Sendable (String) async -> Void = { text in await self.update(text) }
            do {
                if let source {
                    let app = try AppArchive.application(in: source)
                    let icon = NSWorkspace.shared.icon(forFile: app.path)
                    let thumbnail = NSImage(size: NSSize(width: 64, height: 64), flipped: false) { rect in
                        icon.draw(in: rect)
                        return true
                    }
                    let version =
                        Bundle(url: app)?.object(forInfoDictionaryKey: "CFBundleShortVersionString")
                        as? String ?? ""
                    try await AppArchive.pack(
                        source, version: version, icon: thumbnail.tiffRepresentation,
                        requestingAccess: { await self.showAccessRequest() }, report: report)
                    status = "Оригинал в Корзине. Удаляй его только после появления статуса «В iCloud»."
                } else if let entry {
                    if let upload = uploads.removeValue(forKey: entry.id) {
                        upload.cancel()
                        await upload.value
                        uploadErrors[entry.id] = nil
                    }
                    try await AppArchive.restore(entry, report: report)
                    status = "Приложение восстановлено в /Applications."
                }
            } catch is CancellationError { status = "Операция отменена." } catch {
                status = error.localizedDescription
            }
        }
    }

    private func showAccessRequest() {
        requestingAccess = true
        status = "Подтверди перенос в Корзину или отмени его в системном окне macOS."
    }

    private func update(_ text: String) { status = text }
}
