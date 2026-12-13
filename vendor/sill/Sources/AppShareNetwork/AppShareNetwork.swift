import CAppShareNetwork

public enum AppShareNetwork {
    public static func call(_ request: String) -> String {
        request.withCString { utf8 in
            guard let reply = appshare_net_call(utf8) else {
                return #"{"ok":false,"error":"bridge-allocation"}"#
            }
            defer { appshare_net_free(reply) }
            return String(cString: reply)
        }
    }
}
