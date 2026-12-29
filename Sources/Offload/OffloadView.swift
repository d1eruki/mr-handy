import AppKit
import SwiftUI

struct OffloadView: View {
    let model: HandyModel
    @ObservedObject var store: OffloadStore

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("iCloud Drive", systemImage: "icloud").font(.headline)
                Spacer()
                if let task = store.task {
                    ProgressView().controlSize(.small)
                    if store.requestingAccess {
                        Label("Ожидаю подтверждения", systemImage: "lock")
                    } else {
                        Button("Отменить") { task.cancel() }.disabled(task.isCancelled)
                    }
                } else {
                    Button("Сгрузить…", action: choose)
                }
            }
            Divider()
            if store.entries.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "cloud.and.arrow.up").font(.title)
                    Text("Нет сгруженных приложений").font(.headline)
                    Text("Выбери приложение или его папку в /Applications.")
                        .foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 12) {
                        ForEach(store.entries) { entry in
                            HStack(spacing: 10) {
                                if let data = entry.icon, let icon = NSImage(data: data) {
                                    Image(nsImage: icon).resizable().frame(width: 32, height: 32)
                                        .accessibilityHidden(true)
                                }
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(entry.name).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                                    Text(
                                        [
                                            entry.version,
                                            ByteCountFormatter.string(
                                                fromByteCount: entry.bytes, countStyle: .file),
                                        ].filter { !$0.isEmpty }.joined(separator: " · ")
                                    )
                                    .font(.caption).foregroundStyle(.secondary)
                                    if let error = store.uploadErrors[entry.id] {
                                        Text("Ошибка iCloud · повтор автоматически")
                                            .font(.caption).foregroundStyle(.orange).help(error)
                                            .accessibilityHint(error)
                                    } else if entry.pendingUpload == true {
                                        Label("Синхронизация с iCloud…", systemImage: "icloud.and.arrow.up")
                                            .font(.caption).foregroundStyle(.secondary)
                                    } else {
                                        Label("В iCloud", systemImage: "checkmark.icloud")
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                Button("Восстановить") { store.run(entry: entry) }
                                    .disabled(store.task != nil)
                                    .accessibilityLabel("Восстановить \(entry.name)")
                            }
                        }
                    }.padding(.vertical, 3)
                }
            }
            if !store.status.isEmpty {
                Text(store.status).font(.callout).lineLimit(3).help(store.status).fixedSize(
                    horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 4)
    }

    private func choose() {
        model.withFileDialog { selectApplication() }
    }

    private func selectApplication() {
        let panel = NSOpenPanel()
        panel.directoryURL = AppArchive.apps
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.resolvesAliases = false
        panel.message = "Выбери приложение или всю его папку в /Applications."
        panel.prompt = "Выбрать"
        guard panel.runModal() == .OK, let source = panel.url else { return }
        do {
            _ = try AppArchive.application(in: source)
            try AppArchive.checkClosed(source)
        } catch {
            store.status = error.localizedDescription
            return
        }
        let alert = NSAlert()
        alert.messageText = "Сгрузить «\(source.lastPathComponent)»?"
        alert.informativeText =
            "\(source.path) будет целиком упакован в архив в папке iCloud Drive/Mr Handy/Applications. После локальной проверки оригинал переместится в Корзину. Синхронизация продолжится в фоне. Сохрани оригинал в Корзине до появления статуса «В iCloud». После восстановления архив будет удалён из iCloud."
        alert.addButton(withTitle: "Сгрузить")
        alert.addButton(withTitle: "Отмена")
        if alert.runModal() == .alertFirstButtonReturn { store.run(source: source) }
    }
}
