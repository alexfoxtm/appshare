import Darwin
import Foundation

/// The shell the Mac Terminal runs: the owner's login shell, as their own Terminal starts it.
///
/// The PTY is this app's child, so macOS privacy judges its file access as this app's: the shell
/// inherits only what the app was granted, never another terminal's grants. Starting the owner's
/// own shell as a login, interactive shell still makes the session theirs: their shell, their
/// profile files, their words.
struct MacTerminalShell: Equatable {
    /// What the PTY executes, and what `SHELL` says.
    let executable: String
    /// `argv`: the shell's own name, then login and interactive options as `zsh -l -i`
    /// (zsh(1), "Invocation": `-l` reads the login files, `-i` the interactive ones).
    let arguments: [String]

    /// No passwd entry and no usable `SHELL`.
    static let fallback = "/bin/zsh"

    /// `pw_shell` first, then `SHELL`, then the fallback. Only an absolute path that is an
    /// executable file is taken: an empty, relative or missing one falls through.
    static func executable(passwd: String?, environment: String?,
                           isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }) -> String {
        for candidate in [passwd, environment] {
            guard let candidate, candidate.hasPrefix("/"), isExecutable(candidate) else { continue }
            return candidate
        }
        return fallback
    }

    static func resolve(passwd: String? = passwdShell(),
                        environment: String? = ProcessInfo.processInfo.environment["SHELL"],
                        isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }) -> MacTerminalShell {
        let executable = executable(passwd: passwd, environment: environment, isExecutable: isExecutable)
        let name = (executable as NSString).lastPathComponent
        return MacTerminalShell(executable: executable, arguments: [name, "-l", "-i"])
    }

    /// This user's `pw_shell`. `getpwuid_r`, because `getpwuid` shares one static entry.
    static func passwdShell(uid: uid_t = getuid()) -> String? {
        var entry = passwd()
        var result: UnsafeMutablePointer<passwd>?
        var buffer = [CChar](repeating: 0, count: 16_384)
        return buffer.withUnsafeMutableBufferPointer { bytes -> String? in
            guard getpwuid_r(uid, &entry, bytes.baseAddress, bytes.count, &result) == 0,
                  result != nil, entry.pw_uid == uid, let shell = entry.pw_shell else { return nil }
            return String(validatingCString: shell)
        }
    }
}
