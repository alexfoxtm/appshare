/// The Mac person's answer to one dedicated Terminal request (`HostViewerModeSession.terminalConsent`).
/// `stop` is the prompt's visible Stop: it refuses this request and ends the Terminal access this link
/// holds, where a window close is a plain denial (the default).
package enum TerminalConsentDecision: Sendable {
    case allowOnce
    case deny
    case stop
}
