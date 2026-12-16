import Foundation

// Offline parity checker: reads one candidate per line and prints 1 when the
// native projection keeps it, 0 when it drops it. Mode is "address" (default)
// or "endpoint". Built with HomePathStatus.swift so it exercises the exact
// production validation the iOS bridge uses.

let mode = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "address"

while let line = readLine() {
    let value: String? = line.isEmpty ? nil : line
    let kept: String?
    switch mode {
    case "endpoint":
        kept = EnginePathFacts.numericEndpoint(value)
    default:
        kept = EnginePathFacts.numericAddress(value)
    }
    print(kept == value && value != nil ? "1" : "0")
}
