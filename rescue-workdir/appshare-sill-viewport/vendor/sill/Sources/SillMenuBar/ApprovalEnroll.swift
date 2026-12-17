import ApprovalCore
import Foundation
import Security

/// Asks macOS for the enrollment right. The system dialog types the password.
/// This process does not. The right is not installed here, and a missing right stops enrollment.
enum ApprovalEnroll {
    static func begin() {
        ApprovalPolicy.enrollRight.withCString { name in
            var item = AuthorizationItem(name: name, valueLength: 0, value: nil, flags: 0)
            withUnsafeMutablePointer(to: &item) { itemPointer in
                var rights = AuthorizationRights(count: 1, items: itemPointer)
                var auth: AuthorizationRef?
                guard AuthorizationCreate(nil, nil, [], &auth) == errAuthorizationSuccess, let auth else { return }
                defer { AuthorizationFree(auth, []) }
                if AuthorizationCopyRights(auth, &rights, nil, [.interactionAllowed, .extendRights], nil) != errAuthorizationSuccess {
                    return
                }
            }
        }
    }

    /// Writes one approver plist. The live `/Library` directory is refused. The menu button does not call this.
    static func writeApprover(_ record: ApprovalRecord, directory: String) -> Bool {
        ApprovalEnrollment.persist(record, directory: directory)
    }
}
