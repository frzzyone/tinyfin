import Foundation

/// What each file is called in the car: a folder per Jellyfin item id, and fixed names inside it,
/// so a title renamed on the server isn't sent again and nothing the car's filesystem rejects
/// (`: ? " * | < >`, case clashes) can reach it.
public enum CarNames {
    public static let poster = "poster.jpg"

    /// `video.<ext>` from the phone's media file (`media.ts`, `media.mkv`, …); nil if the extension
    /// can't be used.
    public static func video(forMediaFile file: String) -> String? {
        let ext = (file as NSString).pathExtension.lowercased()
        guard !ext.isEmpty, ext.count <= 8, ext.allSatisfy(\.isASCIIAlphanumeric) else { return nil }
        return "video." + ext
    }

    /// `sub.<index>.<lang>[.forced][.default].srt|.sup`, `und` when the language is missing or odd.
    public static func subtitle(index: Int, language: String?, forced: Bool, isDefault: Bool, picture: Bool) -> String {
        var name = "sub.\(index).\(self.language(language))"
        if forced { name += ".forced" }
        if isDefault { name += ".default" }
        return name + (picture ? ".sup" : ".srt")
    }

    /// The language as the car is told it: Jellyfin's ISO 639 code, lowercased, or `und`.
    public static func language(_ language: String?) -> String {
        let code = (language ?? "").lowercased()
        guard (2...8).contains(code.count), code.allSatisfy(\.isASCIIAlphanumeric) else { return "und" }
        return code
    }

    /// `<itemId>/<name>`, or nil when it doesn't match the contract's
    /// `^[0-9a-f]{32}/[A-Za-z0-9][A-Za-z0-9._-]{0,63}$` or ends in `.part`.
    public static func path(itemId: String, name: String) -> String? {
        guard isItemId(itemId), isName(name) else { return nil }
        return itemId + "/" + name
    }

    public static func isItemId(_ id: String) -> Bool {
        id.count == 32 && id.allSatisfy { $0.isASCII && ($0.isNumber || ("a"..."f").contains($0)) }
    }

    public static func isName(_ name: String) -> Bool {
        guard let first = name.first, first.isASCIIAlphanumeric, name.count <= 64, !name.hasSuffix(".part") else { return false }
        return name.allSatisfy { $0.isASCIIAlphanumeric || $0 == "." || $0 == "_" || $0 == "-" }
    }
}

extension Character {
    var isASCIIAlphanumeric: Bool { isASCII && (isLetter || isNumber) }
}
