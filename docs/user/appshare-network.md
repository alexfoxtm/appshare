# AppShare Network

Reach a paired Mac from your phone when you are away from home Wi-Fi. Pair once while both devices are on the same network, then sign in to AppShare Network on both devices with the same Tailscale account. Your saved Macs keep working without pairing again.

## Sign in

Open **Settings → AppShare Network** and choose **Sign In**. The app opens your browser to finish signing in — keep the app open until it reports it is connected.

- If the account row says **Waiting for approval**, approve this phone in Tailscale, then return here.
- **Stop AppShare Network** disconnects this phone but keeps your sign-in, so you can start again without the browser step.
- **Sign Out** removes this device's sign-in. Saved Macs stay on the phone either way.

## Connection details

Each saved Mac's connection details in **Settings → AppShare Network** describe the current connection only:

- **Path**: how this connection reaches your Mac.
- **Interface**: the phone's network interface carrying it (for example Wi-Fi or cellular).
- **Round trip**: how long a single probe took while the connection was opening. It is measured once at open — it is not a live ping and does not update while you use the Mac.
- **Sample age**: how old that round-trip sample is. An older age means the number says less about the connection right now.
- **Transport**: the phone-side transport. On Galaxy phones this is a TCP connection local to the phone itself — the app's hop to the on-device network engine — not a claim about the whole path to your Mac.
- **Unknown** means the value was not measured for this connection, not that it is zero or broken.

## What it never shows

The details never show overlay (Tailscale) addresses, and they never guess whether the path is relayed or direct, or anything about UDP. If a value is missing or its sample age looks old, take a fresh one: stop and restart the connection (or sign back in) and read the new sample. A stale number is not a speed reading.

## Troubleshooting

- **Not signed in**: sign in with the same Tailscale account in AppShare on both devices. A new Mac pairs from **Settings → AppShare Network → Pair Device…** on the Mac.
- **Mac not reachable**: check Wi-Fi on the phone, confirm the Mac is awake with AppShare open, and confirm both devices are signed in to the same account.
- **Values stale or Unknown**: reconnect to take a fresh sample. Round trip is taken once at open, so it never refreshes on its own.
- **Prefer Wi-Fi**: screen mirroring and Terminal feel noticeably better on Wi-Fi. Cellular works away from home, but expect slower responses and mind metered data.

AppShare Network does not reconnect by itself. If the connection drops — a network change, a sleeping Mac, or a stopped network — open the Mac again (or Stop and Start AppShare Network) to reconnect.
