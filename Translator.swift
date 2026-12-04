import AppKit
import Combine
import Translation

@MainActor
final class Translator: ObservableObject {
    struct Request: Equatable {
        let text: String
        let reversed: Bool
        let attempt: Int
    }
    @Published var input = "" { didSet { clearResult() } }
    @Published var reversed = false { didSet { clearResult() } }
    @Published private(set) var output = ""
    @Published private(set) var failure: String?
    @Published private(set) var needsLanguagePack = false
    @Published private(set) var isTranslating = false
    @Published private var attempt = 0
    var request: Request { Request(text: input.trimmingCharacters(in: .whitespacesAndNewlines), reversed: reversed, attempt: attempt) }
    var sourceCode: String {
        let cyrillic = input.unicodeScalars.contains { (0x0400...0x04ff).contains($0.value) }
        return cyrillic != reversed ? "ru" : "en"
    }
    var targetCode: String { sourceCode == "ru" ? "en" : "ru" }
    var sourceName: String { sourceCode == "ru" ? "Русский" : "English" }
    var targetName: String { targetCode == "ru" ? "Русский" : "English" }

    private func clearResult() { output = ""; failure = nil; needsLanguagePack = false; isTranslating = false }
    func retry() { attempt += 1 }
    func reset() { input = ""; reversed = false }
    func copy() {
        guard !output.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(output, forType: .string)
    }
    func openLanguageSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Localization-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    @available(macOS 15.0, *)
    func run(_ session: TranslationSession) async {
        let captured = request
        let source = sourceCode
        let target = targetCode
        guard !captured.text.isEmpty else { clearResult(); return }
        guard session.sourceLanguage?.languageCode?.identifier == source,
              session.targetLanguage?.languageCode?.identifier == target else { return }
        isTranslating = true
        let availability = await LanguageAvailability().status(from: Locale.Language(identifier: source), to: Locale.Language(identifier: target))
        guard captured == request, !Task.isCancelled else { return }
        guard availability == .installed else {
            isTranslating = false
            needsLanguagePack = availability == .supported
            failure = needsLanguagePack
                ? "Скачай русский и английский в настройках macOS → Основные → Язык и регион → Языки перевода."
                : "Эта пара языков недоступна в macOS."
            return
        }
        do {
            let response = try await session.translate(captured.text)
            guard captured == request, !Task.isCancelled else { return }
            output = response.targetText
            failure = nil
            needsLanguagePack = false
            isTranslating = false
        } catch {
            guard captured == request, !Task.isCancelled else { return }
            failure = error.localizedDescription
            isTranslating = false
        }
    }
}
