# `auto-stream-policy`

**Checks:** a remote Mirror's Auto policy (`AutoStreamPolicy`): Auto starts at a 1280 long edge and 30 fps rather than the display's 5120×2880 and full rate; an explicit long edge or frame rate is never moved by pressure, and a legacy viewer (`autoFPS` nil) keeps its requested rate; the two dimensions are Auto independently; sustained good seconds raise the rate at 8 and the long edge at 20, while persistent congestion falls after 3 and renews a settle window that keeps an alternating link from oscillating; a request keeps the level Auto reached and restarts its dwell; Auto never asks for more than the viewer's own rate; the transition-only pressure reports StreamServer sends still fall and promote when their level is held; and nothing moves at home.

**Compiles:** `Sources/SillHost/AutoStreamPolicy.swift`. Pure Foundation only, so the real coordinator, encoder and network remain integration checks.
