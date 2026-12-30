import Foundation

/// Which subtitle tracks are worth keeping off the server (downloads, the car): the user's own
/// languages, not the dozens a remux can carry. The languages come from the device's language list
/// and the subtitle language in the user's Jellyfin profile, so there is nothing to set.
public enum SubtitleLanguages {
    /// Every code a track in one of these languages may carry: ISO 639-1 ("vi"), 639-2/T ("vie",
    /// "fra") and, where it differs, 639-2/B ("fre"), which Jellyfin often uses.
    public static func codes(preferredLanguages: [String], jellyfinPreference: String?) -> Set<String> {
        var codes: Set<String> = []
        for identifier in preferredLanguages {
            let language = Locale(identifier: identifier).language
            guard let code = language.languageCode else { continue }
            codes.insert(code.identifier.lowercased())
            if let alpha3 = code.identifier(.alpha3) {
                codes.insert(alpha3.lowercased())
                if let bibliographic = bibliographic[alpha3.lowercased()] { codes.insert(bibliographic) }
            }
        }
        if let preference = jellyfinPreference?.lowercased(), !preference.isEmpty {
            codes.insert(preference)
            // Jellyfin has a few regional ones ("pt-br"): the language's own codes count too.
            if preference.contains("-") { codes.formUnion(Self.codes(preferredLanguages: [preference], jellyfinPreference: nil)) }
            if let terminology = bibliographic.first(where: { $0.value == preference })?.key { codes.insert(terminology) }
            if let bibliographic = bibliographic[preference] { codes.insert(bibliographic) }
        }
        return codes
    }

    /// Kept: a track in one of `languages`, and any track the file marks forced or default (forced
    /// ones carry the foreign-language lines a film needs). Every track when `languages` is empty.
    public static func keep(_ stream: MediaStream, languages: Set<String>) -> Bool {
        guard !languages.isEmpty else { return true }
        if stream.isForced == true || stream.isDefault == true { return true }
        guard let language = stream.language?.lowercased() else { return false }
        return languages.contains(language)
    }

    /// ISO 639-2/T → 639-2/B where they differ.
    static let bibliographic: [String: String] = [
        "sqi": "alb", "hye": "arm", "eus": "baq", "mya": "bur", "zho": "chi", "ces": "cze", "nld": "dut",
        "fra": "fre", "kat": "geo", "deu": "ger", "ell": "gre", "isl": "ice", "mkd": "mac", "mri": "mao",
        "msa": "may", "fas": "per", "ron": "rum", "slk": "slo", "bod": "tib", "cym": "wel",
    ]
}
