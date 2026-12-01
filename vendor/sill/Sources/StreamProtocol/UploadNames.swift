import Foundation

// Adapted from Saffsanity/sill #464. See UPSTREAMS.md.
public enum UploadPaths {
    private static let shellMetacharacters = Set(" \t\r\n'\"\\$&;|*?()[]{}<>!#~`^=".unicodeScalars)

    /// Formats one or more saved POSIX paths on the Mac for pasting into an agent prompt or terminal:
    /// plain paths without whitespace or shell metacharacters stay unquoted (`/Users/me/Downloads/AppShare/合同.pdf`);
    /// paths containing spaces, newlines, or special characters are POSIX single-quoted scalar-by-scalar
    /// (so `'` followed by a combining mark such as `U+0301` is still escaped byte-for-byte); NUL-bearing or
    /// non-absolute paths are rejected; multiple paths join with spaces.
    public static func shellFormatPaths(_ rawPaths: [String]) -> String? {
        var formatted: [String] = []
        for path in rawPaths {
            guard !path.isEmpty, path.hasPrefix("/"), !path.unicodeScalars.contains(where: { $0.value == 0 }) else {
                return nil
            }
            let needsQuotes = path.unicodeScalars.contains { shellMetacharacters.contains($0) }
            if needsQuotes {
                var out = String.UnicodeScalarView()
                out.append("'")
                for scalar in path.unicodeScalars {
                    if scalar == "'" {
                        out.append(contentsOf: "'\\''".unicodeScalars)
                    } else {
                        out.append(scalar)
                    }
                }
                out.append("'")
                formatted.append(String(out))
            } else {
                formatted.append(path)
            }
        }
        return formatted.isEmpty ? nil : formatted.joined(separator: " ")
    }
}

public enum UploadNames {
    public static let maxFileSize: UInt64 = 2 << 30
    public static let maxBatchSize: UInt64 = 4 << 30
    public static let maxFiles = 50
    /// The most UTF-8 bytes a cleaned name keeps.
    public static let maxBytes = 255
    /// An extension kept whole when a name is cut is at most this many UTF-8 bytes.
    public static let maxExtensionBytes = 16
    /// What an empty name becomes, and what goes in front of a name that starts with a dot.
    public static let fallback = "File"
    /// How many numbers `unique` tries.
    public static let uniqueTries = 64

    /// `/`, `:` and NUL become `-`; every other control character (C0, DEL, C1), every format character
    /// (the bidi controls U+202A–U+202E, U+2066–U+2069, U+200E, U+200F and U+061C, the zero-width U+200B–
    /// U+200D and U+FEFF, and the rest of Unicode's invisible Cf) and every line and paragraph separator
    /// removed; NFC; white space trimmed at both ends and dots at the end; a name whose first byte is a dot
    /// gets `fallback` in front (never a hidden file); empty becomes `fallback`; cut to `maxBytes` on a
    /// character boundary, the extension (≤ `maxExtensionBytes`) kept whole. Idempotent.
    public static func clean(_ name: String) -> String {
        var scalars = String.UnicodeScalarView()
        for s in name.unicodeScalars {
            if s.value == 0 || s == "/" || s == ":" || s == "\\" { scalars.append("-"); continue }
            switch s.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator: continue
            default: scalars.append(s)
            }
        }
        var out = trimmed(String(scalars).precomposedStringWithCanonicalMapping)
        if out.utf8.first == UInt8(ascii: ".") { out = fallback + out }
        if out.isEmpty { out = fallback }
        out = cut(out)
        return out.isEmpty ? fallback : out
    }

    /// White space at both ends and dots at the end, by scalars, until neither is left.
    static func trimmed(_ s: String) -> String {
        var scalars = Array(s.unicodeScalars)
        while let first = scalars.first, first.properties.isWhitespace { scalars.removeFirst() }
        while let last = scalars.last, last.properties.isWhitespace || last == "." { scalars.removeLast() }
        var view = String.UnicodeScalarView()
        view.append(contentsOf: scalars)
        return String(view)
    }

    /// `name`'s extension: what follows its last dot, when that dot is not its first scalar and the
    /// extension is 1 to `maxExtensionBytes` UTF-8 bytes.
    static func split(_ name: String) -> (base: String, ext: String?) {
        let scalars = Array(name.unicodeScalars)
        guard let dot = scalars.lastIndex(of: "."), dot > 0, dot < scalars.count - 1 else { return (name, nil) }
        var base = String.UnicodeScalarView(), ext = String.UnicodeScalarView()
        base.append(contentsOf: scalars[..<dot]); ext.append(contentsOf: scalars[(dot + 1)...])
        let e = String(ext)
        guard e.utf8.count <= maxExtensionBytes else { return (name, nil) }
        return (String(base), e)
    }

    /// At most `maxBytes`, by whole characters, the extension kept; what the cut leaves at the end is
    /// trimmed again.
    static func cut(_ name: String) -> String {
        guard name.utf8.count > maxBytes else { return name }
        let (base, ext) = split(name)
        let budget = ext.map { maxBytes - $0.utf8.count - 1 } ?? maxBytes
        var kept = "", used = 0
        for c in base {
            let n = String(c).utf8.count
            if used + n > budget { break }
            kept.append(c); used += n
        }
        // A first character larger than the budget leaves nothing: never ".ext" (a hidden file).
        if kept.isEmpty, ext != nil { kept = fallback }
        return trimmed(ext.map { kept + "." + $0 } ?? kept)
    }

    /// `name`, or "name 2.ext", "name 3.ext"… whichever `taken` says is free (the folder's own answer: a
    /// volume that ignores case counts "A.pdf" as "a.pdf"). Nil after `uniqueTries`. The move into place
    /// is exclusive anyway, so a name taken in between is never overwritten.
    public static func unique(_ name: String, taken: (String) -> Bool) -> String? {
        if !taken(name) { return name }
        let (base, ext) = split(name)
        for n in 2...(uniqueTries + 1) {
            let suffix = " (\(n))" + (ext.map { "." + $0 } ?? "")
            var kept = "", used = suffix.utf8.count
            for ch in base {
                let length = String(ch).utf8.count
                guard used + length <= maxBytes else { break }
                kept.append(ch)
                used += length
            }
            let candidate = (kept.isEmpty ? fallback : kept) + suffix
            if !taken(candidate) { return candidate }
        }
        return nil
    }
}
