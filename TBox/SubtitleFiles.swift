import Foundation

/// Rules shared by the player and unit tests. Sidecars are text files, not arbitrary media.
enum SubtitleFiles {
    static let extensions = ["srt", "vtt", "ass", "ssa"]
    static let maximumBytes = 4 * 1024 * 1024

    static func fileExtension(_ name: String) -> String {
        let ext = (name as NSString).pathExtension.lowercased()
        return ext == "webvtt" ? "vtt" : ext
    }

    static func supported(_ name: String) -> Bool {
        extensions.contains(fileExtension(name))
    }

    static func allowedSize(_ size: Int64) -> Bool {
        size > 0 && size <= Int64(maximumBytes)
    }

    static let languageCodes = [
        "en", "te", "hi", "ta", "ml", "kn", "bn", "mr", "gu", "pa", "ur", "or",
        "es", "pt", "fr", "de", "it", "ar", "zh", "ja", "ko", "ru", "tr", "id",
        "vi", "th", "nl", "pl", "sv", "uk", "he", "fa", "el", "cs", "ro"
    ]

    private static let aliases: [String: String] = [
        "eng": "en", "tel": "te", "hin": "hi", "tam": "ta", "mal": "ml",
        "kan": "kn", "ben": "bn", "mar": "mr", "guj": "gu", "pan": "pa",
        "urd": "ur", "ori": "or", "spa": "es", "por": "pt", "fra": "fr",
        "fre": "fr", "deu": "de", "ger": "de", "ita": "it", "ara": "ar",
        "zho": "zh", "chi": "zh", "jpn": "ja", "kor": "ko", "rus": "ru",
        "tur": "tr", "ind": "id", "vie": "vi", "tha": "th", "nld": "nl",
        "dut": "nl", "pol": "pl", "swe": "sv", "ukr": "uk", "heb": "he",
        "fas": "fa", "per": "fa", "ell": "el", "gre": "el", "ces": "cs",
        "cze": "cs", "ron": "ro", "rum": "ro"
    ]
    private static let descriptors: Set<String> = ["forced", "sdh", "cc", "hi", "default", "signs", "songs"]

    static func languageName(_ code: String, locale: Locale = .current) -> String {
        locale.localizedString(forIdentifier: code)?.capitalized(with: locale) ?? code
    }

    private static func stem(_ name: String) -> String {
        (((name as NSString).lastPathComponent as NSString).deletingPathExtension)
            .precomposedStringWithCanonicalMapping.lowercased()
    }

    private static func suffix(_ subtitle: String, video: String) -> [String]? {
        let s = stem(subtitle), v = stem(video)
        if s == v { return [] }
        guard !v.isEmpty, s.hasPrefix(v + ".") || s.hasPrefix(v + "_") || s.hasPrefix(v + "-") else { return nil }
        return String(s.dropFirst(v.count + 1)).split(whereSeparator: { ".-_ ".contains($0) }).map(String.init)
    }

    private static func language(_ token: String) -> String? {
        if languageCodes.contains(token) { return token }
        return aliases[token]
    }

    /// Match exact stems or a language/descriptor suffix, never another episode's name.
    static func matches(_ subtitle: String, video: String) -> Bool {
        guard supported(subtitle), let parts = suffix(subtitle, video: video) else { return false }
        return parts.allSatisfy { language($0) != nil || descriptors.contains($0) || ["br", "us", "gb", "tw", "cn"].contains($0) }
    }

    static func languageHint(_ subtitle: String, video: String) -> String? {
        guard let parts = suffix(subtitle, video: video) else { return nil }
        // Hindi ("hi") is a language when the suffix starts with that tag, not an SDH flag.
        guard let first = parts.first, let code = language(first) else { return nil }
        if parts.count > 1, code == "pt", parts[1] == "br" { return "pt-BR" }
        if parts.count > 1, code == "zh", ["tw", "cn"].contains(parts[1]) {
            return parts[1] == "tw" ? "zh-Hant" : "zh-Hans"
        }
        return code
    }

    static func cueTime(source: Double, delay: Double) -> Double {
        source - delay
    }

    static func searchTitle(_ fileName: String) -> String {
        let name = ((fileName as NSString).lastPathComponent as NSString).deletingPathExtension
        return name.replacingOccurrences(of: ".", with: " ")
            .replacingOccurrences(of: "_", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
