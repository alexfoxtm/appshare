/// ScreenCaptureKit's app filter can conflate two processes with the same bundle identifier.
/// On that display, include the selected process's individual windows instead.
enum StageCaptureWindows: Equatable {
    struct Application {
        let pid: Int32
        let bundleID: String
    }

    struct Window {
        let id: UInt32
        let owner: Application
        let onStage: Bool
    }

    case application
    case windows(Set<UInt32>)

    static func keepsWindowDuringRefresh(pid: Int32, ownerPID: Int32?, returningHome: Bool) -> Bool {
        pid == ownerPID && !returningHome
    }

    init(selectedID: UInt32, owner: Application, applications: [Application], windows: [Window]) {
        let duplicate = !owner.bundleID.isEmpty && (applications + windows.map(\.owner)).contains {
            $0.pid != owner.pid && $0.bundleID.lowercased() == owner.bundleID.lowercased()
        }
        if duplicate {
            self = .windows(Set(windows.filter { $0.onStage && $0.owner.pid == owner.pid }.map(\.id)).union([selectedID]))
        } else {
            self = .application
        }
    }
}
