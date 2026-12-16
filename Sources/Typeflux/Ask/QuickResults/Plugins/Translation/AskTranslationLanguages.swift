import Foundation
import NaturalLanguage

/// The automatic pair is English and the user's preferred language, regardless of UI locale.
enum AskTranslationLanguages {
    static let english = "en"
    static let common = ["en", "zh-Hans", "ja", "ko", "fr", "de", "es", "zh-Hant", "ru", "pt", "it"]

    static func code(for language: AppLanguage) -> String {
        switch language {
        case .english: "en"
        case .simplifiedChinese: "zh-Hans"
        case .traditionalChinese: "zh-Hant"
        case .japanese: "ja"
        case .korean: "ko"
        }
    }

    static func defaultSecond(for _: AppLanguage) -> String {
        "zh-Hans"
    }

    /// Older installations could save English as the second language.
    static func preferred(_ code: String?) -> String {
        guard let code, !code.isEmpty, !sameLanguage(code, english) else { return "zh-Hans" }
        return code
    }

    static func direction(text: String, source: String?, preset: String?, second: String?,
                          detector: any AskLanguageDetecting) -> (source: String?, target: String) {
        let partner = preferred(second)
        let detected = source.flatMap { $0.isEmpty ? nil : $0 }
            ?? (text.isEmpty ? nil : detector.detect(text, hints: [english, partner]))
        return (detected, target(source: detected, primary: english, second: partner, preset: preset))
    }

    /// "English", "日语": the language's name in the interface language.
    static func name(_ code: String, in interface: AppLanguage) -> String {
        let locale = Locale(identifier: interface.localeIdentifier)
        return locale.localizedString(forIdentifier: code) ?? code
    }

    /// Unknown or unrelated input goes to the preferred language. Explicit targets always win.
    static func target(source: String?, primary: String, second: String, preset: String?) -> String {
        if let preset, !preset.isEmpty {
            return preset
        }
        guard let source, sameLanguage(source, second) else { return second }
        return primary
    }

    /// Simplified and Traditional Chinese are different targets; "en-US" and "en" are the same.
    static func sameLanguage(_ first: String, _ second: String) -> Bool {
        base(first) == base(second)
    }

    /// What `sameLanguage` compares: "en" for "en-US", "zh-hans" or "zh-hant" for Chinese.
    static func base(_ code: String) -> String {
        let lowered = code.lowercased()
        if lowered
            .hasPrefix("zh") {
            return lowered.contains("hant") || lowered.contains("tw") || lowered.contains("hk") ? "zh-hant" : "zh-hans"
        }
        return String(lowered.split(separator: "-").first ?? "")
    }

    /// Every target ⇥ can reach, in order, without repeats.
    static func cycle(primary: String, second: String) -> [String] {
        var seen = Set<String>()
        return ([primary, second] + common).filter { code in
            !seen.contains(where: { sameLanguage($0, code) }) && seen.insert(code).inserted
        }
    }

    /// The target `step` places from `current` in the cycle (⇥ is +1, ⇧⇥ is −1).
    static func step(from current: String, by step: Int, primary: String, second: String,
                     skipping source: String?) -> String {
        let options = cycle(primary: primary, second: second)
            .filter { code in source.map { !sameLanguage($0, code) } ?? true }
        guard !options.isEmpty else { return current }
        let index = options.firstIndex { sameLanguage($0, current) } ?? -1
        let next = ((index + step) % options.count + options.count) % options.count
        return options[next]
    }
}

/// Which language a piece of text is in. A protocol, so tests choose the answer.
protocol AskLanguageDetecting: Sendable {
    /// A BCP 47 code, or nil when the text is too short or mixed to tell.
    func detect(_ text: String, hints: [String]) -> String?
}

struct AskLanguageDetector: AskLanguageDetecting {
    static let minimumConfidence = 0.6

    func detect(_ text: String, hints: [String]) -> String? {
        let recognizer = NLLanguageRecognizer()
        // Strong pair hints can force even full sentences into the wrong language.
        recognizer.processString(text)
        guard let initial = recognizer.languageHypotheses(withMaximum: 1).first else { return nil }
        if initial.value >= Self.minimumConfidence {
            // Shared characters such as 你好 give little evidence of which Chinese script is intended.
            if initial.key.rawValue.hasPrefix("zh"), let chinese = hints.first(where: { $0.hasPrefix("zh") }) {
                return chinese
            }
            return initial.key.rawValue
        }
        guard !hints.isEmpty else { return nil }
        recognizer.reset()
        // Only ambiguous input needs the user's language pair.
        var weights: [NLLanguage: Double] = [:]
        // NaturalLanguage names languages like BCP 47, Chinese included ("zh-Hans").
        for hint in hints {
            weights[NLLanguage(rawValue: hint)] = 0.3
        }
        recognizer.languageHints = weights
        recognizer.processString(text)
        guard let best = recognizer.languageHypotheses(withMaximum: 1).first,
              best.value >= Self.minimumConfidence else {
            return nil
        }
        return best.key.rawValue
    }
}
