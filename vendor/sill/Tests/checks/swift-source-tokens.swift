import Foundation

/// One Swift token. Comments are omitted. LF, CR, and CRLF are each one newline token.
/// A backticked identifier has the same text as its plain spelling. `#if`, `#else`,
/// `#elseif`, and `#endif` stay tokens. Code inside `\( … )` is tokenized as code.
/// A string with no interpolation stays one token.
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

/// LF, a lone CR, and CRLF each end a line. CRLF is one Swift Character, so the count is
/// one String index step, or 0 when `index` is not a line end.
func swiftLineEndLength(in source: String, at index: String.Index) -> Int {
    guard index < source.endIndex else { return 0 }
    let scalars = source[index].unicodeScalars
    if scalars.count == 1, let scalar = scalars.first, scalar == "\n" || scalar == "\r" { return 1 }
    if scalars.count == 2, scalars.first == "\r", scalars.dropFirst().first == "\n" { return 1 }
    return 0
}

func swiftLine(_ source: String, _ index: String.Index) -> Int {
    var line = 1
    var i = source.startIndex
    while i < index {
        let end = swiftLineEndLength(in: source, at: i)
        if end > 0 {
            line += 1
            let next = source.index(i, offsetBy: end)
            if next > index { break }
            i = next
        } else {
            i = source.index(after: i)
        }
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
        lex(stopAtParen: false)
        return tokens
    }

    /// When `stopAtParen` is set, a `)` at parenthesis depth zero ends interpolation and is not a token.
    mutating func lex(stopAtParen: Bool) {
        var paren = 0
        while i < source.endIndex {
            if stopAtParen, paren == 0, source[i] == ")" {
                i = source.index(after: i)
                return
            }
            let c = source[i]
            let lineEnd = swiftLineEndLength(in: source, at: i)
            if lineEnd > 0 {
                let start = i
                i = source.index(i, offsetBy: lineEnd)
                tokens.append(SwiftSourceToken(text: "\n", start: start, end: i))
                continue
            }
            if c == " " || c == "\t" || c == "\u{000C}" {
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
                consumeString()
                continue
            }
            if c == "#" {
                let start = i
                if hashDirective() { take(start, &paren); continue }
            }
            if matchOperator(from: i, &paren) {
                continue
            }
            if isIdentStart(c) {
                let start = i
                i = source.index(after: i)
                while i < source.endIndex, isIdentContinue(source[i]) { i = source.index(after: i) }
                take(start, &paren)
                continue
            }
            if c == "`", consumeBacktick(&paren) {
                continue
            }
            let start = i
            i = source.index(after: i)
            take(start, &paren)
        }
    }

    mutating func take(_ start: String.Index, _ paren: inout Int) {
        let end = i
        guard start < end else { return }
        let text = String(source[start..<end])
        if text == "(" { paren += 1 }
        else if text == ")" { paren -= 1 }
        tokens.append(SwiftSourceToken(text: text, start: start, end: end))
    }

    mutating func consumeBacktick(_ paren: inout Int) -> Bool {
        let open = i
        var j = source.index(after: i)
        while j < source.endIndex, source[j] != "`", swiftLineEndLength(in: source, at: j) == 0 {
            j = source.index(after: j)
        }
        guard j < source.endIndex, source[j] == "`" else { return false }
        let interiorStart = source.index(after: open)
        let interior = String(source[interiorStart..<j])
        i = source.index(after: j)
        guard !interior.isEmpty else { return true }
        if interior == "(" { paren += 1 }
        else if interior == ")" { paren -= 1 }
        tokens.append(SwiftSourceToken(text: interior, start: open, end: i))
        return true
    }

    mutating func skipLineComment() {
        i = source.index(i, offsetBy: 2)
        while i < source.endIndex, swiftLineEndLength(in: source, at: i) == 0 {
            i = source.index(after: i)
        }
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

    mutating func matchOperator(from start: String.Index, _ paren: inout Int) -> Bool {
        for op in SwiftLexer.operators where starts(op) {
            i = source.index(i, offsetBy: op.count)
            take(start, &paren)
            return true
        }
        return false
    }

    func atStringStart() -> Bool {
        var j = i
        while j < source.endIndex, source[j] == "#" { j = source.index(after: j) }
        return j < source.endIndex && source[j] == "\""
    }

    mutating func consumeString() {
        let literalStart = i
        var hashes = 0
        while i < source.endIndex, source[i] == "#" {
            hashes += 1
            i = source.index(after: i)
        }
        guard i < source.endIndex, source[i] == "\"" else {
            i = literalStart
            return
        }
        var quotes = 0
        var j = i
        while quotes < 3, j < source.endIndex, source[j] == "\"" {
            quotes += 1
            j = source.index(after: j)
        }
        let multiline = quotes == 3
        if multiline {
            i = j
            while i < source.endIndex, source[i] == " " || source[i] == "\t" { i = source.index(after: i) }
            let opening = swiftLineEndLength(in: source, at: i)
            if opening > 0 { i = source.index(i, offsetBy: opening) }
        } else {
            i = source.index(after: i)
        }
        var segmentStart = literalStart
        var emitted = false
        var lineStart = multiline
        while i < source.endIndex {
            if multiline, lineStart {
                var k = i
                while k < source.endIndex, source[k] == " " || source[k] == "\t" { k = source.index(after: k) }
                if quoteRun(k) >= 3, trailingHashes(source.index(k, offsetBy: 3)) == hashes {
                    i = source.index(k, offsetBy: 3)
                    i = source.index(i, offsetBy: hashes, limitedBy: source.endIndex) ?? source.endIndex
                    appendWholeOrSegment(literalStart, segmentStart, emitted)
                    return
                }
            }
            let lineEnd = swiftLineEndLength(in: source, at: i)
            if !multiline, lineEnd > 0 {
                appendWholeOrSegment(literalStart, segmentStart, emitted)
                return
            }
            if isRawInterpolation(hashes) {
                appendLiteral(segmentStart)
                emitted = true
                skipInterpolationOpener(hashes)
                lex(stopAtParen: true)
                segmentStart = i
                lineStart = false
                continue
            }
            if hashes == 0, source[i] == "\\" {
                skipEscape()
                lineStart = false
                continue
            }
            if !multiline, source[i] == "\"", trailingHashes(source.index(after: i)) == hashes {
                i = source.index(after: i)
                i = source.index(i, offsetBy: hashes, limitedBy: source.endIndex) ?? source.endIndex
                appendWholeOrSegment(literalStart, segmentStart, emitted)
                return
            }
            if multiline, lineEnd > 0 {
                i = source.index(i, offsetBy: lineEnd)
                lineStart = true
                continue
            }
            lineStart = false
            i = source.index(after: i)
        }
        appendWholeOrSegment(literalStart, segmentStart, emitted)
    }

    mutating func appendLiteral(_ start: String.Index) {
        guard start < i else { return }
        tokens.append(SwiftSourceToken(text: String(source[start..<i]), start: start, end: i))
    }

    mutating func appendWholeOrSegment(_ literalStart: String.Index, _ segmentStart: String.Index, _ emitted: Bool) {
        if !emitted {
            appendLiteral(literalStart)
        } else {
            appendLiteral(segmentStart)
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

    mutating func skipInterpolationOpener(_ hashes: Int) {
        i = source.index(after: i)
        for _ in 0..<hashes {
            if i < source.endIndex { i = source.index(after: i) }
        }
        if i < source.endIndex, source[i] == "(" { i = source.index(after: i) }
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

private let swiftDeclModifiers: Set<String> = [
    "private", "public", "internal", "fileprivate", "open", "static", "class", "final",
    "override", "package", "mutating", "nonmutating", "weak", "unowned", "lazy",
    "indirect", "required", "convenience", "dynamic", "optional", "isolated",
    "nonisolated", "consuming", "borrowing", "distributed", "actor", "prefix", "postfix", "infix",
    "async", "throws", "rethrows",
]

private let swiftNotBinding: Set<String> = [
    "return", "if", "else", "guard", "while", "for", "switch", "do", "catch", "defer", "throw",
    "break", "continue", "var", "let", "func", "case", "where", "import", "struct", "class",
    "enum", "protocol", "extension", "init", "subscript", "typealias", "fallthrough", "repeat",
    "in", "true", "false", "nil", "self", "Self", "super", "is", "as", "try", "await", "some",
    "any", "each", "repeat", "throws", "async",
]

private func swiftIdent(_ text: String) -> Bool {
    guard let first = text.first, first.isLetter || first == "_" || first == "$" else { return false }
    return text.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "$" }
}

private func swiftBare(_ text: String, _ names: Set<String>) -> String {
    if text.hasPrefix("$") {
        let bare = String(text.dropFirst())
        if names.contains(bare) { return bare }
    }
    return text
}

/// `#if`, `#elseif`, `#else`, and `#endif` lines that enclose the declaration or sit inside it.
/// Each line is the directive's tokens through the newline, joined by spaces.
func swiftConditionalLines(_ tokens: [SwiftSourceToken], open: Int, close: Int) -> [String] {
    guard open >= 0, close >= open, close < tokens.count else { return [] }
    var stack: [Int] = []
    var ranges: [(Int, Int)] = []
    for (index, token) in tokens.enumerated() {
        if token.text == "#if" { stack.append(index) }
        else if token.text == "#endif", let start = stack.popLast() { ranges.append((start, index)) }
    }
    let unclosed = stack.filter { $0 < open }
    func covered(_ index: Int) -> Bool {
        if index >= open, index <= close { return true }
        for range in ranges where range.0 < open && range.1 > close && index >= range.0 && index <= range.1 {
            return true
        }
        for start in unclosed where index >= start { return true }
        return false
    }
    var lines: [String] = []
    var index = 0
    while index < tokens.count {
        let text = tokens[index].text
        if text == "#if" || text == "#elseif" || text == "#else" || text == "#endif", covered(index) {
            var parts: [String] = []
            while index < tokens.count, tokens[index].text != "\n" {
                parts.append(tokens[index].text)
                index += 1
            }
            lines.append(parts.joined(separator: " "))
            continue
        }
        index += 1
    }
    return lines
}

/// Every token of a watched name, `$` form included, with the function that encloses it.
func swiftNamePlaces(_ tokens: [SwiftSourceToken], _ names: Set<String>) -> [String] {
    var places: [String] = []
    for (index, token) in tokens.enumerated() {
        let name = swiftBare(token.text, names)
        guard names.contains(name) else { continue }
        let owner = swiftMemberBody(tokens, containing: index)?.name ?? "-"
        places.append(owner + " " + name)
    }
    return places
}

/// Declarations of `names`: `var`, `let`, `func`, function parameters, closure parameters, and captures.
func swiftDeclarations(_ tokens: [SwiftSourceToken], _ names: Set<String>) -> [String] {
    var out: [String] = []
    func record(_ index: Int, _ kind: String, _ name: String) {
        let bare = swiftBare(name, names)
        guard names.contains(bare) else { return }
        let owner = swiftMemberBody(tokens, containing: index)?.name ?? "-"
        out.append("\(owner) \(kind) \(bare)")
    }
    var i = 0
    while i < tokens.count {
        let keyword = tokens[i].text
        if keyword == "{" {
            recordClosure(tokens, i, names, &out)
        } else if keyword == "for" {
            var j = i + 1
            while j < tokens.count, tokens[j].text == "\n" { j += 1 }
            if j < tokens.count, swiftIdent(tokens[j].text), !swiftNotBinding.contains(tokens[j].text) {
                var k = j + 1
                while k < tokens.count, k < j + 6, tokens[k].text != "{" && tokens[k].text != "in" { k += 1 }
                if k < tokens.count, tokens[k].text == "in" { record(i, "for", tokens[j].text) }
            }
        } else if keyword == "var" || keyword == "let" || keyword == "func" {
            var j = i + 1
            while j < tokens.count {
                let text = tokens[j].text
                if text == "\n" || text.hasPrefix("@") || swiftDeclModifiers.contains(text) { j += 1; continue }
                break
            }
            if j < tokens.count, swiftIdent(tokens[j].text), !swiftNotBinding.contains(tokens[j].text) {
                record(i, keyword, tokens[j].text)
                if keyword == "func" {
                    var k = j + 1
                    while k < tokens.count, tokens[k].text == "\n" { k += 1 }
                    if k < tokens.count, tokens[k].text == "(", let end = swiftMatchingClose(tokens, open: k) {
                        recordParameters(tokens, k, end, names, &out)
                    }
                } else {
                    recordCommas(tokens, j, names, keyword, &out)
                }
            }
        }
        i += 1
    }
    return out
}

private func recordClosure(_ tokens: [SwiftSourceToken], _ brace: Int, _ names: Set<String>, _ out: inout [String]) {
    var j = brace + 1
    if j < tokens.count, tokens[j].text == "[" {
        recordCaptures(tokens, j, names, &out)
        guard let end = swiftMatchingClose(tokens, open: j) else { return }
        j = end + 1
    }
    var bound: [String] = []
    let limit = min(tokens.count, brace + 32)
    while j < limit {
        let text = tokens[j].text
        if text == "\n" { j += 1; continue }
        if text == "in" {
            for name in bound {
                let bare = swiftBare(name, names)
                guard names.contains(bare) else { continue }
                let owner = swiftMemberBody(tokens, containing: brace)?.name ?? "-"
                out.append("\(owner) closure \(bare)")
            }
            return
        }
        if text == "_" || text == "," { j += 1; continue }
        if text == ":" {
            j += 1
            if j < limit, swiftIdent(tokens[j].text) { j += 1 }
            continue
        }
        if swiftIdent(text), !swiftNotBinding.contains(text), !text.hasPrefix("@") {
            bound.append(text)
            j += 1
            continue
        }
        return
    }
}

private func recordCaptures(_ tokens: [SwiftSourceToken], _ open: Int, _ names: Set<String>, _ out: inout [String]) {
    guard let end = swiftMatchingClose(tokens, open: open) else { return }
    var j = open + 1
    while j < end {
        let text = tokens[j].text
        if swiftDeclModifiers.contains(text) || text == "," || text == "\n" { j += 1; continue }
        if swiftIdent(text), !swiftNotBinding.contains(text) {
            let next = j + 1
            if next <= end, next == end || tokens[next].text == "=" || tokens[next].text == "," || tokens[next].text == "]" {
                let bare = swiftBare(text, names)
                if names.contains(bare) {
                    let owner = swiftMemberBody(tokens, containing: open)?.name ?? "-"
                    out.append("\(owner) capture \(bare)")
                }
            }
            j += 1
            continue
        }
        j += 1
    }
}

private func recordParameters(_ tokens: [SwiftSourceToken], _ open: Int, _ close: Int, _ names: Set<String>, _ out: inout [String]) {
    var j = open + 1
    var depth = 1
    while j < close {
        let text = tokens[j].text
        if text == "(" || text == "[" || text == "{" { depth += 1 }
        else if text == ")" || text == "]" || text == "}" { depth -= 1 }
        else if depth == 1, (swiftIdent(text) || text == "_"), !swiftNotBinding.contains(text) {
            var found: [String] = []
            var k = j
            while k < close, depth == 1, (swiftIdent(tokens[k].text) || tokens[k].text == "_"), !swiftNotBinding.contains(tokens[k].text) {
                if tokens[k].text != "_" { found.append(tokens[k].text) }
                k += 1
            }
            if k < close, tokens[k].text == ":", let internalName = found.last {
                let bare = swiftBare(internalName, names)
                if names.contains(bare) {
                    let owner = swiftMemberBody(tokens, containing: open)?.name ?? "-"
                    out.append("\(owner) param \(bare)")
                }
            }
            j = k
        }
        j += 1
    }
}

private func recordCommas(_ tokens: [SwiftSourceToken], _ nameAt: Int, _ names: Set<String>, _ kind: String, _ out: inout [String]) {
    var j = nameAt + 1
    var depth = 0
    while j < tokens.count {
        let text = tokens[j].text
        if text == "(" || text == "[" || text == "{" { depth += 1 }
        else if text == ")" || text == "]" || text == "}" {
            if depth == 0 { return }
            depth -= 1
        } else if depth == 0, text == "," {
            var k = j + 1
            while k < tokens.count, tokens[k].text == "\n" { k += 1 }
            if k < tokens.count, swiftIdent(tokens[k].text), !swiftNotBinding.contains(tokens[k].text) {
                let bare = swiftBare(tokens[k].text, names)
                if names.contains(bare) {
                    let owner = swiftMemberBody(tokens, containing: nameAt)?.name ?? "-"
                    out.append("\(owner) \(kind) \(bare)")
                }
                j = k
            }
        } else if depth == 0, text == "\n" {
            let next = j + 1
            if next >= tokens.count || tokens[next].text != "," { return }
        }
        j += 1
    }
}
