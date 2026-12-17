# `installed-offer-open`

**Checks:** One live exact offer's installed-row open: `InstalledOfferOpen` resolves the id on the
catalog that minted it and opens the app through an injected opener without activating it or starting
a new instance; a running bundle is reported already open and not launched again; a launch error is
reported with its sentence; a spent or unknown id, or an ask for another offer, calls no opener. It
also checks the live-offer decision (`InstalledOpenDecision`) before and after the launch await:
which facts admit, refuse or settle the reply, and that a long note is bounded to the reply cap.
`StreamCoordinator.swift` and `StreamServer.swift` are read as text for the wiring that lets the ask
in and the reply out.

**Compiles:** `InstalledOfferOpen` with `InstalledOfferCatalog`, `InstalledApps`, `InstalledAppOpen`
and `InstalledOpenDecision`, plus the StreamProtocol wire types they read, listed in `module.txt`.

Synthetic fixture applications only: nothing is opened, launched, streamed or asked about a Space.
