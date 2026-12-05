import Foundation

/// One Swift token. Comments are omitted. A newline is a token. `#if`, `#else`,
/// `#elseif` and `#endif` stay tokens. A string literal, including its escapes and
/// any `\( … )` interpolation, is one token.
struct SwiftSourceToken: Equatable {
    var text: String
    var start: String.Index
    var end: String.Index
}

func swiftSourceTokens(_ source: String) -> [SwiftSourceToken] {
    var lexer = SwiftLexer(source)
    return lexer.tokenize()
}

func swiftFindAll(_ tokens: [SwiftSourceToken], _ needle: [String]) -> [Int] {
    guard !needle.isEmpty, tokens.count >= needle.count else { return [] }
    var hits: [Int] = []
    let last = tokens.count - needle.count
    var i = 0
    while i <= last {
        var match = true
        for (offset, want) in needle.enumerated() where tokens[i + offset].text != want {
            match = false
            break
        }
        if match { hits.append(i) }
        i += 1
    }
    return hits
}

func swiftFindUnique(_ tokens: [SwiftSourceToken], _ needle: [String]) -> Int? {
    let hits = swiftFindAll(tokens, needle)
    return hits.count == 1 ? hits[0] : nil
}

func swiftMatchingClose(_ tokens: [SwiftSourceToken], open: Int) -> Int? {
    guard open >= 0, open < tokens.count else { return nil }
    let openText = tokens[open].text
    let closeText: String
    switch openText {
    case "{": closeText = "}"
    case "(": closeText = ")"
    case "[": closeText = "]"
    default: return nil
    }
    var depth = 0
    var i = open
    while i < tokens.count {
        let text = tokens[i].text
        if text == openText { depth += 1 }
        else if text == closeText {
            depth -= 1
            if depth == 0 { return i }
        }
        i += 1
    }
    return nil
}

/// The type member whose body contains `index`: the `{ … }` that sits directly in the type.
/// `name` is the `func` or `var` identifier, or `init`.
func swiftMemberBody(_ tokens: [SwiftSourceToken], containing index: Int) -> (name: String, open: Int, close: Int)? {
    guard index >= 0, index < tokens.count else { return nil }
    var depth = 0
    var best: (name: String, open: Int, close: Int)?
    var i = 0
    while i < tokens.count {
        let text = tokens[i].text
        if text == "{" {
            if depth == 1, let name = swiftMemberName(tokens, brace: i) {
                if let close = swiftMatchingClose(tokens, open: i), index >= i, index <= close {
                    if best == nil || (close - i) < (best!.close - best!.open) {
                        best = (name, i, close)
                    }
                }
            }
            depth += 1
        } else if text == "}" {
            depth -= 1
        }
        i += 1
    }
    return best
}

func swiftLine(_ source: String, _ index: String.Index) -> Int {
    var line = 1
    var i = source.startIndex
    while i < index {
        if source[i] == "\n" { line += 1 }
        i = source.index(after: i)
    }
    return line
}

/// Comments become spaces. Newlines and every other character stay where they were.
func swiftBlankComments(_ source: String, _ tokens: [SwiftSourceToken]) -> String {
    var out: [Character] = []
    out.reserveCapacity(source.count)
    var cursor = source.startIndex
    func appendGap(_ end: String.Index) {
        var comment = false
        var k = cursor
        while k < end {
            let c = source[k]
            if c != " " && c != "\t" && c != "\n" && c != "\r" { comment = true; break }
            k = source.index(after: k)
        }
        k = cursor
        while k < end {
            let c = source[k]
            if comment && c != "\n" && c != "\r" { out.append(" ") } else { out.append(c) }
            k = source.index(after: k)
        }
        cursor = end
    }
    for token in tokens {
        appendGap(token.start)
        var k = token.start
        while k < token.end {
            out.append(source[k])
            k = source.index(after: k)
        }
        cursor = token.end
    }
    appendGap(source.endIndex)
    return String(out)
}

/// Tokens joined so a later reader still sees identifiers and dotted names.
func swiftJoined(_ tokens: ArraySlice<SwiftSourceToken>) -> String {
    var out = ""
    var previous = ""
    for token in tokens {
        let text = token.text
        if !previous.isEmpty, text != "\n", previous != "\n", !swiftGlued(previous, text) {
            out.append(" ")
        }
        out.append(text)
        previous = text
    }
    return out
}

private func swiftGlued(_ left: String, _ right: String) -> Bool {
    left == "." || right == "." || left == "?." || right == "?." || left == "@"
}

private func swiftMemberName(_ tokens: [SwiftSourceToken], brace: Int) -> String? {
    var paren = 0
    var i = brace - 1
    while i >= 0 {
        let text = tokens[i].text
        if text == ")" { paren += 1 }
        else if text == "(" {
            paren -= 1
            if paren < 0 { return nil }
        } else if paren == 0 {
            if text == "{" || text == "}" { return nil }
            if text == "func" || text == "var" || text == "init" || text == "subscript" || text == "deinit" {
                if text == "init" || text == "deinit" || text == "subscript" { return text }
                var j = i + 1
                while j < brace {
                    let name = tokens[j].text
                    if name != "\n", name != "@", !name.hasPrefix("@") {
                        let first = name.first
                        if let first, first.isLetter || first == "_" { return name }
                    }
                    j += 1
                }
                return nil
            }
            if text == "if" || text == "else" || text == "guard" || text == "while" || text == "for"
                || text == "switch" || text == "do" || text == "catch" || text == "defer" || text == "in" {
                return nil
            }
        }
        i -= 1
    }
    return nil
}

private struct SwiftLexer {
    let source: String
    var i: String.Index
    var tokens: [SwiftSourceToken] = []

    init(_ source: String) {
        self.source = source
        self.i = source.startIndex
    }

    mutating func tokenize() -> [SwiftSourceToken] {
        while i < source.endIndex {
            let c = source[i]
            if c == "\n" {
                let start = i
                i = source.index(after: i)
                take(start)
                continue
            }
            if c == " " || c == "\t" || c == "\r" || c == "\u{000C}" {
                i = source.index(after: i)
                continue
            }
            if starts("//") {
                skipLineComment()
                continue
            }
            if starts("/*") {
                skipBlockComment()
                continue
            }
            if atStringStart() {
                let start = i
                skipString()
                take(start)
                continue
            }
            if c == "#" {
                let start = i
                if hashDirective() { take(start); continue }
            }
            if matchOperator(from: i) {
                continue
            }
            if isIdentStart(c) {
                let start = i
                i = source.index(after: i)
                while i < source.endIndex, isIdentContinue(source[i]) { i = source.index(after: i) }
                take(start)
                continue
            }
            if c == "`" {
                let start = i
                i = source.index(after: i)
                while i < source.endIndex, source[i] != "`" { i = source.index(after: i) }
                if i < source.endIndex { i = source.index(after: i) }
                take(start)
                continue
            }
            let start = i
            i = source.index(after: i)
            take(start)
        }
        return tokens
    }

    mutating func take(_ start: String.Index) {
        let end = i
        guard start < end else { return }
        tokens.append(SwiftSourceToken(text: String(source[start..<end]), start: start, end: end))
    }

    mutating func skipLineComment() {
        i = source.index(i, offsetBy: 2)
        while i < source.endIndex, source[i] != "\n" { i = source.index(after: i) }
    }

    mutating func skipBlockComment() {
        i = source.index(i, offsetBy: 2)
        var depth = 1
        while i < source.endIndex, depth > 0 {
            if starts("/*") {
                depth += 1
                i = source.index(i, offsetBy: 2)
                continue
            }
            if starts("*/") {
                depth -= 1
                i = source.index(i, offsetBy: 2)
                continue
            }
            i = source.index(after: i)
        }
    }

    func starts(_ prefix: String) -> Bool {
        guard let end = source.index(i, offsetBy: prefix.count, limitedBy: source.endIndex) else { return false }
        return source[i..<end] == prefix
    }

    func isIdentStart(_ c: Character) -> Bool {
        c.isLetter || c.isNumber || c == "_" || c == "$"
    }

    func isIdentContinue(_ c: Character) -> Bool { isIdentStart(c) }

    mutating func hashDirective() -> Bool {
        var j = source.index(after: i)
        guard j < source.endIndex, isIdentStart(source[j]), !source[j].isNumber else { return false }
        while j < source.endIndex, isIdentContinue(source[j]) { j = source.index(after: j) }
        i = j
        return true
    }

    static let operators = [
        ">>>=", ">>=", "<<=", "===", "!==", "...", "..<", "&&=", "||=",
        "??", "?.", "->", "==", "!=", "<=", ">=", "&&", "||",
        "+=", "-=", "*=", "/=", "%=", "&=", "|=", "^=", "~=",
    ]

    mutating func matchOperator(from start: String.Index) -> Bool {
        for op in SwiftLexer.operators where starts(op) {
            i = source.index(i, offsetBy: op.count)
            take(start)
            return true
        }
        return false
    }

    func atStringStart() -> Bool {
        var j = i
        while j < source.endIndex, source[j] == "#" { j = source.index(after: j) }
        return j < source.endIndex && source[j] == "\""
    }

    mutating func skipString() {
        var hashes = 0
        while i < source.endIndex, source[i] == "#" {
            hashes += 1
            i = source.index(after: i)
        }
        guard i < source.endIndex, source[i] == "\"" else { return }
        var quotes = 0
        var j = i
        while quotes < 3, j < source.endIndex, source[j] == "\"" {
            quotes += 1
            j = source.index(after: j)
        }
        if quotes == 3 {
            i = j
            skipMultilineString(hashes)
        } else {
            i = source.index(after: i)
            skipSingleLineString(hashes)
        }
    }

    mutating func skipSingleLineString(_ hashes: Int) {
        while i < source.endIndex {
            if source[i] == "\n" { return }
            if isRawInterpolation(hashes) {
                skipInterpolation(hashes)
                continue
            }
            if hashes == 0, source[i] == "\\" {
                skipEscape()
                continue
            }
            if source[i] == "\"", trailingHashes(source.index(after: i)) == hashes {
                i = source.index(after: i)
                i = source.index(i, offsetBy: hashes, limitedBy: source.endIndex) ?? source.endIndex
                return
            }
            i = source.index(after: i)
        }
    }

    mutating func skipMultilineString(_ hashes: Int) {
        while i < source.endIndex, source[i] == " " || source[i] == "\t" { i = source.index(after: i) }
        if i < source.endIndex, source[i] == "\n" { i = source.index(after: i) }
        var lineStart = true
        while i < source.endIndex {
            if lineStart {
                var j = i
                while j < source.endIndex, source[j] == " " || source[j] == "\t" { j = source.index(after: j) }
                if quoteRun(j) >= 3, trailingHashes(source.index(j, offsetBy: 3)) == hashes {
                    i = source.index(j, offsetBy: 3)
                    i = source.index(i, offsetBy: hashes, limitedBy: source.endIndex) ?? source.endIndex
                    return
                }
            }
            if isRawInterpolation(hashes) {
                skipInterpolation(hashes)
                lineStart = false
                continue
            }
            if hashes == 0, source[i] == "\\" {
                skipEscape()
                lineStart = false
                continue
            }
            if source[i] == "\n" {
                lineStart = true
                i = source.index(after: i)
                continue
            }
            lineStart = false
            i = source.index(after: i)
        }
    }

    func quoteRun(_ start: String.Index) -> Int {
        var n = 0
        var j = start
        while j < source.endIndex, source[j] == "\"", n < 3 {
            n += 1
            j = source.index(after: j)
        }
        return n
    }

    func trailingHashes(_ start: String.Index) -> Int {
        var n = 0
        var j = start
        while j < source.endIndex, source[j] == "#" {
            n += 1
            j = source.index(after: j)
        }
        return n
    }

    func isRawInterpolation(_ hashes: Int) -> Bool {
        guard i < source.endIndex, source[i] == "\\" else { return false }
        var j = source.index(after: i)
        for _ in 0..<hashes {
            guard j < source.endIndex, source[j] == "#" else { return false }
            j = source.index(after: j)
        }
        return j < source.endIndex && source[j] == "("
    }

    mutating func skipInterpolation(_ hashes: Int) {
        i = source.index(after: i)
        for _ in 0..<hashes {
            if i < source.endIndex { i = source.index(after: i) }
        }
        guard i < source.endIndex, source[i] == "(" else { return }
        i = source.index(after: i)
        var depth = 1
        while i < source.endIndex, depth > 0 {
            if starts("//") { skipLineComment(); continue }
            if starts("/*") { skipBlockComment(); continue }
            if atStringStart() { skipString(); continue }
            let c = source[i]
            if c == "(" { depth += 1 }
            else if c == ")" { depth -= 1 }
            i = source.index(after: i)
        }
    }

    mutating func skipEscape() {
        i = source.index(after: i)
        guard i < source.endIndex else { return }
        if source[i] == "u" {
            let next = source.index(after: i)
            if next < source.endIndex, source[next] == "{" {
                i = source.index(after: next)
                while i < source.endIndex, source[i] != "}" { i = source.index(after: i) }
                if i < source.endIndex { i = source.index(after: i) }
                return
            }
        }
        i = source.index(after: i)
    }
}
