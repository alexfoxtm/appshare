import Foundation
import Network

/// Presents the in-process dial proof to the local bridge before starting end-to-end Sill TLS.
final class EmbeddedBridgeFramer: NWProtocolFramerImplementation {
    static let label = "AppShare bridge"
    private static let definition = NWProtocolFramer.Definition(implementation: EmbeddedBridgeFramer.self)
    private static let tokenKey = "token"
    private static let tlsKey = "tls"

    static func parameters(token: Data, tls: NWProtocolTLS.Options, tcp: NWProtocolTCP.Options) -> NWParameters {
        let options = NWProtocolFramer.Options(definition: definition)
        options[tokenKey] = token
        options[tlsKey] = tls
        let parameters = NWParameters(tls: nil, tcp: tcp)
        parameters.defaultProtocolStack.applicationProtocols = [options]
        parameters.serviceClass = .interactiveVideo
        return parameters
    }

    required init(framer: NWProtocolFramer.Instance) {}

    func start(framer: NWProtocolFramer.Instance) -> NWProtocolFramer.StartResult {
        framer.async {
            guard let token = framer.options[Self.tokenKey] as? Data, token.count == 32,
                  let tls = framer.options[Self.tlsKey] as? NWProtocolTLS.Options else {
                framer.markFailed(error: .posix(.EINVAL))
                return
            }
            do {
                try framer.prependApplicationProtocol(options: tls)
            } catch {
                framer.markFailed(error: .posix(.EPROTO))
                return
            }
            framer.writeOutput(data: token)
            framer.passThroughInput()
            framer.passThroughOutput()
            framer.markReady()
        }
        return .willMarkReady
    }

    func handleInput(framer: NWProtocolFramer.Instance) -> Int { 0 }
    func handleOutput(framer: NWProtocolFramer.Instance, message: NWProtocolFramer.Message, messageLength: Int, isComplete: Bool) {}
    func wakeup(framer: NWProtocolFramer.Instance) {}
    func stop(framer: NWProtocolFramer.Instance) -> Bool { true }
    func cleanup(framer: NWProtocolFramer.Instance) {}
}
