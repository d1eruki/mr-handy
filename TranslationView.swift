import SwiftUI
import Translation

struct TranslationView: View {
    @ObservedObject var translator: Translator
    let takeKeyboard: () -> Void
    var body: some View {
        if #available(macOS 15.0, *) {
            NativeTranslationView(translator: translator, takeKeyboard: takeKeyboard)
        } else {
            VStack(spacing: 12) {
                Image(systemName: "character.bubble").font(.largeTitle)
                Text("Переводчик доступен с macOS 15")
                Text("Остальные инструменты работают на macOS 14.").font(.caption).foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

@available(macOS 15.0, *)
private struct NativeTranslationView: View {
    @ObservedObject var translator: Translator
    let takeKeyboard: () -> Void
    @State private var configuration: TranslationSession.Configuration?
    @FocusState private var inputFocused: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Переводчик").font(.system(size: 20, weight: .semibold))
                Spacer()
                Button { translator.reset() } label: { Image(systemName: "xmark") }
                    .buttonStyle(.plain).help("Очистить").accessibilityLabel("Очистить перевод")
            }
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(translator.sourceName).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                    TextEditor(text: $translator.input)
                        .font(.system(size: 13)).scrollContentBackground(.hidden)
                        .padding(8).frame(maxHeight: .infinity)
                        .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
                        .focused($inputFocused)
                        .accessibilityLabel("Текст для перевода")
                        .simultaneousGesture(TapGesture().onEnded { takeKeyboard(); inputFocused = true })
                }
                Button { translator.reversed.toggle() } label: { Image(systemName: "arrow.left.arrow.right") }
                    .buttonStyle(.plain).padding(.top, 34).help("Поменять направление")
                    .accessibilityLabel("Поменять направление перевода")
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(translator.targetName).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                        Spacer()
                        Button(action: translator.copy) { Image(systemName: "doc.on.doc") }
                            .buttonStyle(.plain).disabled(translator.output.isEmpty)
                            .help("Скопировать перевод").accessibilityLabel("Скопировать перевод")
                    }
                    ScrollView {
                        Text(translator.output.isEmpty ? "Перевод появится здесь" : translator.output)
                            .font(.system(size: 13)).foregroundStyle(translator.output.isEmpty ? .secondary : .primary)
                            .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .topLeading).padding(10)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
                }
            }
            HStack(alignment: .top, spacing: 8) {
                if translator.isTranslating { ProgressView().controlSize(.mini) }
                Text(translator.failure ?? "Русский ↔ English · перевод на устройстве")
                    .font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(3)
                Spacer(minLength: 0)
                if translator.needsLanguagePack {
                    Button("Скачать языки", action: translator.openLanguageSettings).font(.system(size: 10)).buttonStyle(.borderless)
                } else if translator.failure != nil {
                    Button("Повторить", action: translator.retry).font(.system(size: 10)).buttonStyle(.borderless)
                }
            }
        }
        .task(id: translator.request) {
            guard !translator.request.text.isEmpty else { configuration = nil; return }
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            guard !Task.isCancelled else { return }
            let source = Locale.Language(identifier: translator.sourceCode)
            let target = Locale.Language(identifier: translator.targetCode)
            if configuration?.source == source, configuration?.target == target {
                configuration?.invalidate()
            } else {
                configuration = TranslationSession.Configuration(source: source, target: target)
            }
        }
        .translationTask(configuration) { session in
            await translator.run(session)
        }
    }
}
