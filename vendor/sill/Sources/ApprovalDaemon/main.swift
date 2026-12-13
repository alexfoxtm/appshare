import ApprovalCore
import ApprovalXPC
import Darwin
import Foundation

let installed = "/Applications/AppShare.app/Contents/Library/HelperTools/dev.appshare.mac.approval"

func refuse(_ why: String) -> Never {
    fputs("approval daemon: \(why)\n", stderr)
    exit(78)
}

if geteuid() != 0 { refuse("not running as the system daemon") }
if ApprovalPolicy.typesMacPassword || ApprovalPolicy.passwordFallbackImplemented { refuse("password typing is implemented") }
if ApprovalPolicy.modulePath != "/usr/local/libexec/appshare/pam_appshare.so" { refuse("module path") }
var buffer = [Int8](repeating: 0, count: Int(MAXPATHLEN))
let got = proc_pidpath(getpid(), &buffer, UInt32(buffer.count))
if got <= 0 { refuse("path unreadable") }
if String(cString: buffer) != installed { refuse("not the installed copy") }

let broker = ApprovalBroker()
let context = Unmanaged.passRetained(broker).toOpaque()

let onSudo: approval_sudo_fn = { op, frame, length, hosts, ctx, status, signature, signatureLen in
    guard let ctx, let status else { return }
    let broker = Unmanaged<ApprovalBroker>.fromOpaque(ctx).takeUnretainedValue()
    let bytes = frame.map { Data(bytes: $0, count: length) } ?? Data()
    if op == 1 {
        let now = UInt64(Date().timeIntervalSince1970 * 1000)
        status.pointee = Int32(broker.submit(frame: bytes, hosts: Int(hosts), now: now))
        return
    }
    if op == 2, length == 8, let frame {
        let id = Data(bytes: frame, count: 8)
        let answer = broker.collect(id: id, waitMs: 30_000)
        status.pointee = Int32(answer.status)
        if answer.status == 5, let signature, let signatureLen, answer.signature.count <= 128 {
            answer.signature.copyBytes(to: signature, count: answer.signature.count)
            signatureLen.pointee = answer.signature.count
        }
        return
    }
    // Enrollment stays refused. This process does not write `/Library` or any other system path.
    if op == 5 || op == 6 {
        status.pointee = 0
        return
    }
    status.pointee = 0
}

let onPhone: approval_phone_fn = { frame, length, ctx in
    guard let frame, let ctx, length > 0 else { return }
    let broker = Unmanaged<ApprovalBroker>.fromOpaque(ctx).takeUnretainedValue()
    broker.phone(Data(bytes: frame, count: length))
}

approval_xpc_serve(onSudo, onPhone, context)
