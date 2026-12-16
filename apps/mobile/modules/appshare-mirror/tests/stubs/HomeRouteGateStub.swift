// Stand-in for HomeTerminalAdmission's HomeRouteGate, which imports
// AppShareNetwork (UIKit/SwiftUI/VisionKit) and cannot build in the offline
// Catalyst probe. Token semantics match the real gate; run-probes.sh fails
// loudly when a mirrored declaration drifts from HomeTerminalAdmission.swift.

import Foundation

final class HomeRouteGate: @unchecked Sendable {
  enum Kind: Equatable {
    case mirror, terminal
  }

  struct Token: Equatable {
    let kind: Kind
    let id: String
  }

  static let shared = HomeRouteGate()
  // The real value is HomeMirrorRoute.eligibleForHome.
  static var eligible: Bool {
    true
  }
  private var installed = false
  private var terminal: String?
  private var mirrors: Set<String> = []

  private init() {}

  func setInstalled(_ installed: Bool) {
    self.installed = installed
  }

  func reserveTerminal(_ owner: String) -> Bool {
    guard installed, Self.eligible else { return false }
    if let terminal { return terminal == owner }
    guard mirrors.isEmpty else { return false }
    terminal = owner
    return true
  }

  func acquireMirror() -> Token? {
    guard installed, terminal == nil else { return nil }
    let token = Token(kind: .mirror, id: UUID().uuidString)
    mirrors.insert(token.id)
    return token
  }

  func release(_ token: Token) {
    switch token.kind {
    case .mirror: mirrors.remove(token.id)
    case .terminal: if terminal == token.id { terminal = nil }
    }
  }
}
