import Foundation

/// Turns a path template such as `screenshots/{yyyy}/{MM}/{random}.{ext}` into an object key.
enum ImageHostPathTemplate {
    static let variables = ["{yyyy}", "{MM}", "{dd}", "{time}", "{timestamp}", "{random}", "{filename}", "{ext}"]

    /// - Parameters:
    ///   - filename: the local file name without its extension, e.g. "Screenshot 2026-12-08 at 10.21.03".
    ///   - random: six lowercase letters and digits; injectable for tests.
    static func key(_ template: String, date: Date, ext: String, filename: String,
                    random: String = randomToken(), timeZone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        func pad(_ value: Int?, _ width: Int = 2) -> String {
            let text = String(value ?? 0)
            return String(repeating: "0", count: max(0, width - text.count)) + text
        }
        let replacements: [(String, String)] = [
            ("{yyyy}", pad(parts.year, 4)), ("{MM}", pad(parts.month)), ("{dd}", pad(parts.day)),
            ("{time}", pad(parts.hour) + pad(parts.minute) + pad(parts.second)),
            ("{timestamp}", String(Int(date.timeIntervalSince1970))), ("{random}", random),
            ("{filename}", sanitized(filename)), ("{ext}", ext)
        ]
        var key = template.trimmingCharacters(in: .whitespacesAndNewlines)
        if key.isEmpty { key = ImageHost.defaultPathTemplate }
        for (variable, value) in replacements {
            key = key.replacingOccurrences(of: variable, with: value)
        }
        // No empty segments, no leading slash, no "." or ".." segments.
        key = key.split(separator: "/").filter { !$0.isEmpty && $0 != "." && $0 != ".." }.joined(separator: "/")
        if key.isEmpty { key = "\(random).\(ext)" }
        // A template without {ext} still produces a file browsers can open.
        if !key.lowercased().hasSuffix(".\(ext)") { key += ".\(ext)" }
        return key
    }

    static func randomToken(length: Int = 6) -> String {
        let alphabet = Array("abcdefghijklmnopqrstuvwxyz0123456789")
        return String((0 ..< length).map { _ in alphabet.randomElement()! })
    }

    /// Keeps a file name URL friendly: spaces become dashes, anything else unusual is dropped.
    static func sanitized(_ filename: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        let dashed = filename.replacingOccurrences(of: " ", with: "-")
        let kept = String(dashed.unicodeScalars.filter { allowed.contains($0) })
        return kept.isEmpty ? "screenshot" : kept
    }
}
