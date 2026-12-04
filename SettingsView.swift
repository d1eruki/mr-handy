import SwiftUI

struct SettingsView: View {
    @ObservedObject var model: HandyModel
    @ObservedObject var photo: LidPhoto
    @State private var token = ""
    @State private var chatID = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Настройки").font(.system(size: 20, weight: .semibold))
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Снимки в Telegram").font(.system(size: 13, weight: .semibold))
                    Text("Токен хранится в Связке ключей. Открой своего бота и нажми Start.")
                        .font(.system(size: 10)).foregroundStyle(.secondary)
                    HStack(spacing: 8) {
                        SecureField("Токен бота", text: $token).accessibilityLabel("Токен Telegram-бота")
                        TextField("ID личного чата", text: $chatID).frame(width: 150)
                            .accessibilityLabel("ID личного чата Telegram")
                    }.textFieldStyle(.roundedBorder)
                    HStack {
                        Button("Сохранить") {
                            photo.configure(token: token, chatID: chatID)
                            token = ""
                        }.disabled(token.isEmpty || chatID.isEmpty)
                        Spacer()
                        Toggle("Снимок при открытии крышки", isOn: Binding(
                            get: { photo.enabled },
                            set: { _ in
                                model.modalDepth += 1
                                photo.toggle { model.modalDepth -= 1 }
                            }
                        ))
                        .toggleStyle(.switch).controlSize(.small).disabled(photo.isChanging)
                    }
                    Text(photo.status).font(.system(size: 10)).foregroundStyle(.secondary)
                        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    Divider().overlay(.white.opacity(0.08))
                    HStack {
                        Text("Mr Handy").font(.system(size: 12, weight: .medium))
                        Spacer()
                        Button("Выйти из приложения") { NSApp.terminate(nil) }
                            .disabled(model.audioBusy || model.keyboard.isLocked)
                    }
                }.padding(.trailing, 8).padding(.bottom, 6)
            }
        }
        .onAppear { chatID = photo.configuredChatID }
        .simultaneousGesture(TapGesture().onEnded { model.takeKeyboard?() })
        .onDisappear { token = "" }
    }
}
