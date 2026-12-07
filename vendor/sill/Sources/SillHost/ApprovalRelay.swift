import ApprovalXPC
import Foundation

/// Moves kind 220 between the approval daemon and paired phones.
/// The daemon and this relay are transport. The PAM module checks the signature.
public final class ApprovalRelay {
    public static let shared = ApprovalRelay()
    private let queue = DispatchQueue(label: "dev.appshare.mac.approval.relay")
    private var deliver: ((Data, Data) -> Void)?
    private var started = false

    public func attach(_ deliver: @escaping (Data, Data) -> Void) {
        queue.sync { self.deliver = deliver }
    }

    /// Looks up the daemon. A missing service must not block the host, and this does not run from `StreamServer.init`.
    public func start() {
        queue.async {
            guard !self.started else { return }
            self.started = true
            approval_host_start({ bytes, length, _ in
                guard let bytes, length > 0, length <= 12288 else { return }
                ApprovalRelay.shared.receive(Data(bytes: bytes, count: length))
            }, nil)
        }
    }

    /// A phone's approve, decline, or cancel. The daemon keeps the waiter until an approve or a decline.
    public func acceptPhone(_ payload: Data) {
        guard (1...12288).contains(payload.count) else { return }
        payload.withUnsafeBytes { raw in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return }
            approval_host_send(base, payload.count)
        }
    }

    private func receive(_ frame: Data) {
        guard frame.count >= 9 + 85, frame[frame.startIndex] == 1 else { return }
        let start = frame.index(frame.startIndex, offsetBy: 9 + 53)
        let pin = frame.subdata(in: start..<frame.index(start, offsetBy: 32))
        let deliver = queue.sync { self.deliver }
        deliver?(frame, pin)
    }
}
