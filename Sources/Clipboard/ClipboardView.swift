import SwiftUI

struct ClipboardView: View {
    @ObservedObject var store: ClipboardStore
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Буфер обмена").font(.system(size: 20, weight: .semibold))
                Text("\(store.items.count)").font(.caption).foregroundStyle(.secondary)
                Spacer()
                if !store.items.isEmpty {
                    Button("Очистить", action: store.clear).buttonStyle(.borderless).font(.caption)
                }
            }
            if store.items.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "clipboard").font(.system(size: 28, weight: .light))
                    Text("Здесь будут текст и скриншоты").font(.system(size: 14, weight: .medium))
                    Text("Скопируй текст или сделай снимок в буфер:\n⌃⇧⌘4 — область экрана.")
                        .font(.system(size: 11)).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: 10) {
                        ForEach(store.items) { item in
                            VStack(alignment: .leading, spacing: 6) {
                                Button { store.copy(item) } label: {
                                    VStack(alignment: .leading, spacing: 8) {
                                        if let thumbnail = item.thumbnail {
                                            Image(nsImage: thumbnail).resizable().scaledToFit()
                                                .frame(width: 136, height: 100)
                                        } else {
                                            Text(item.text ?? "").font(.system(size: 11))
                                                .lineLimit(6).frame(width: 136, height: 100, alignment: .topLeading)
                                        }
                                        Label(item.thumbnail == nil ? "Текст" : "Скриншот / картинка",
                                              systemImage: item.thumbnail == nil ? "text.alignleft" : "photo")
                                            .font(.system(size: 10)).foregroundStyle(.secondary)
                                    }
                                    .padding(10).background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
                                }
                                .buttonStyle(.plain)
                                .help("Скопировать")
                                .accessibilityLabel(item.text.map { "Скопировать: \($0.prefix(80))" } ?? "Скопировать изображение")
                                HStack {
                                    Text(item.date, style: .time).font(.system(size: 9)).foregroundStyle(.secondary)
                                    Spacer()
                                    Button { store.remove(item) } label: { Image(systemName: "xmark") }
                                        .buttonStyle(.plain).font(.system(size: 10)).help("Удалить из истории")
                                        .accessibilityLabel("Удалить из истории")
                                }.padding(.horizontal, 4)
                            }.frame(width: 156)
                        }
                    }.padding(.bottom, 4)
                }
            }
            Text(store.notice ?? "Нажми на карточку, чтобы скопировать. История хранится до выхода из приложения.")
                .font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(2)
        }
    }
}
