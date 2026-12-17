import Foundation

extension MacTerminal {
    /// A macOS privacy (TCC) refusal seen in a shell's output, and the Settings pane that fixes it.
    ///
    /// A shell spawned by AppShare is judged as AppShare by TCC, and the app cannot grant itself
    /// access: reading a guarded folder prints "operation not permitted" (EPERM) from the owner's
    /// profile, and a person must allow it in System Settings. The raw message stays in the
    /// terminal; this only adds where to grant it.
    public struct AccessHint: Equatable, Sendable {
        public enum Setting: String, Equatable, Sendable {
            /// Privacy & Security › Files & Folders: Desktop, Documents, Downloads and volumes.
            case filesAndFolders = "Privacy_FilesAndFolders"
            /// Privacy & Security › Full Disk Access: everything else macOS guards.
            case fullDiskAccess = "Privacy_AllFiles"
        }

        public var setting: Setting
        /// The path the shell was refused, when its message named one.
        public var path: String?

        public init(setting: Setting, path: String? = nil) {
            self.setting = setting
            self.path = path
        }
    }

    /// Watches the shell's output for TCC's EPERM message, across chunk boundaries.
    ///
    /// Nothing is kept beyond a bounded window, and a refusal is reported only after its line
    /// ends: a path cut by a chunk boundary would map to the wrong pane.
    public struct AccessHintDetector: Sendable {
        /// Enough for a long profile line and the path after it.
        public static let maxWindowBytes = 1024
        private static let phrase = "operation not permitted"
        private static let guardedHome = ["Downloads", "Desktop", "Documents"]

        private var window: [UInt8] = []

        public init() {}

        /// One filtered output chunk: a hint once per refusal, nil otherwise.
        public mutating func feed(_ bytes: Data) -> AccessHint? {
            guard !bytes.isEmpty else { return nil }
            window.append(contentsOf: bytes)
            if window.count > Self.maxWindowBytes { window.removeFirst(window.count - Self.maxWindowBytes) }
            let text = String(decoding: window, as: UTF8.self)
            guard let phrase = text.range(of: Self.phrase, options: .caseInsensitive) else { return nil }
            let rest = text[phrase.upperBound...]
            // The line's end is what makes its path complete; a full window is the bound.
            guard rest.contains("\n") || window.count >= Self.maxWindowBytes else { return nil }
            let path = Self.path(after: phrase.upperBound, in: text) ?? Self.lastPath(before: phrase.lowerBound, in: text)
            // One hint per refusal line: the next starts in fresh bytes. A second refusal in the
            // same chunk maps to the same pane and is printed again by the next shell.
            window.removeAll(keepingCapacity: true)
            return AccessHint(setting: Self.setting(for: path), path: path)
        }

        /// Which pane fixes a refusal of `path`: the three home folders and volumes are Files &
        /// Folders' own rows, the rest of the guarded home data (`~/Library`, Mail, Messages…)
        /// Full Disk Access. A message with no path keeps the common case.
        public static func setting(for path: String?) -> AccessHint.Setting {
            guard let path else { return .filesAndFolders }
            if path.hasPrefix("/Volumes/") || path.hasPrefix("/Network/") { return .filesAndFolders }
            let relative: Substring
            if path.hasPrefix("~/") {
                relative = path.dropFirst(2)
            } else if path == "~" {
                relative = ""
            } else if path.hasPrefix("/Users/") {
                let parts = path.dropFirst("/Users/".count).split(separator: "/", maxSplits: 1)
                guard parts.count == 2 else { return .filesAndFolders }
                relative = parts[1]
            } else {
                return .fullDiskAccess
            }
            guard let first = relative.split(separator: "/").first else { return .filesAndFolders }
            return guardedHome.contains(String(first)) ? .filesAndFolders : .fullDiskAccess
        }

        /// zsh and fish put the failing path after the message, on the same line:
        /// `~/.zshrc:188: operation not permitted: ~/Downloads/…`.
        private static func path(after index: String.Index, in text: String) -> String? {
            let rest = text[index...]
            guard let colon = rest.firstIndex(of: ":") else { return nil }
            let line = rest[rest.index(after: colon)...].prefix { $0 != "\n" && $0 != "\r" }
            return token(line.trimmingCharacters(in: .whitespaces))
        }

        /// bash and sh put it before: `bash: /Users/me/Downloads/x: Operation not permitted`.
        private static func lastPath(before index: String.Index, in text: String) -> String? {
            let line = text[..<index].split(separator: "\n", omittingEmptySubsequences: false).last.map(String.init) ?? ""
            let tokens = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            for token in tokens.reversed() {
                if let path = self.token(String(token)) { return path }
            }
            return nil
        }

        /// A path token, without punctuation a message may wrap it in; nil if it is no path.
        private static func token(_ text: String) -> String? {
            var value = text.trimmingCharacters(in: CharacterSet(charactersIn: "\"'`(),;"))
            while let last = value.last, last == ":" || last == "." {
                value.removeLast()
            }
            guard value.hasPrefix("/") || value.hasPrefix("~/") else { return nil }
            return value.isEmpty ? nil : value
        }
    }
}
