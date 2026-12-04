import SwiftUI

struct MouseView: View {
    @ObservedObject var mouse: MouseControls
    let requestAccess: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Мышь").font(.system(size: 20, weight: .semibold))

            VStack(alignment: .leading, spacing: 8) {
                Toggle("Инвертировать колесо", isOn: $mouse.reverseWheel)
                Toggle("Переключать столы боковыми кнопками", isOn: $mouse.switchSpaces)
                if mouse.switchSpaces {
                    Text("Верхняя кнопка — влево, нижняя — вправо.")
                        .font(.system(size: 10)).foregroundStyle(.secondary)
                }

                if mouse.status == .needsAccess {
                    Button("Открыть «Универсальный доступ»", action: requestAccess)
                } else if mouse.status == .unavailable {
                    Button("Повторить подключение мыши") { mouse.refresh() }
                }
            }
            .toggleStyle(.switch)
            .controlSize(.small)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear { mouse.refresh() }
    }
}
