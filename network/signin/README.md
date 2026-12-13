# Mac sign-in page

Both mobile clients package [index.html](index.html) as one local resource. It uses the Apple ARD
type 30 account authentication from noVNC v1.7.0. The page waits for macOS to report the console
state after authentication. Its RFB implementation ends at the authentication result.

## Rebuild

Run `python3 network/signin/build.py` with Bun 1.4.2 to reproduce the artifact. The script downloads
the official noVNC source archive for commit `63107bd06d9e1f6136ff21aeda8cd62cbf0d433e` and
checks its SHA-256 before building. Its annotated release tag is `v1.7.0`
(`9e7def8703ac3234c4bae0cd08663f5dd526ee22`). GitHub reports the tag as unsigned.
Use `--archive PATH` for an offline rebuild and `--check` to verify the checked-in artifact.
Rebuild after changing AppShare's design tokens. Normal app builds use the checked-in page.

The bundled key exchange, MD5 and AES compatibility routines come directly from noVNC's
`core/crypto` at the pinned revision. [ard-auth.js](ard-auth.js) contains the AppShare adaptation of
the upstream `core/rfb.js` authentication framing. The original source and licenses are listed in
[THIRD_PARTY_NOTICES.txt](THIRD_PARTY_NOTICES.txt), which also appears in the generated HTML.

## Native bridge

Load the one-file page in an ephemeral WebView in a secure context. The Content Security Policy
allows embedded script and styles by hash. The WebView must restrict navigation to this resource.

The page posts `{type, data?, code?}` via the iOS `appshareSignIn` or Android `AppShareSignIn`
message handler. Android receives its JSON representation.

| Type | Native action |
|---|---|
| `ready` | Open the user's current paired Mac sign-in tunnel. |
| `send` | Relay the base64-decoded chunk and call `AppShareSignInSent()` after the host acknowledges it. |
| `input` | On iOS, deliver one manual Lock Screen packet as base64. |
| `inputBatch` | On Android, queue a bounded set of manual key or click pairs in their original order. The native writer paces delivery while picture acknowledgements continue. |
| `close` | Cancel the current tunnel. |
| `error` | End the current tunnel and handle the fixed local error code. |

Call `AppShareSignInReceive(chunk)` with each base64 server chunk. The common maximum is
65,536 decoded bytes per chunk. Call `AppShareSignInClosed(code)` when the tunnel closes. The code
`unlocked` is reserved for a confirmed macOS unlock, and `locked` means macOS still reports the
console locked after authentication.

After the host's authenticated ready, and before the form needs input, call
`AppShareSignInAccount(name, interactive)`. `name` is the Mac's short account name, unchanged:
1 to 63 UTF-8 bytes, with no control characters and no NUL. A leading U+FEFF is kept.
`interactive` must be the boolean `true` or `false`. Omit it, or pass `false`, for account
authentication only. Pass `true` only together with a real account name. The call returns
`true` only when that pair is accepted. It returns `false` and does not throw for an invalid
or missing name, a non-boolean mode, a second call, or a call after the form is waiting or
the attempt has ended.

An accepted name is shown as inert text. The editable user name is hidden, and this attempt
asks only for the password. The name and password are not written to storage, logs, posted
messages, or the page URL, and the password is not typed into the Lock Screen. Closing the
attempt, leaving the page, backgrounding it, or submitting the password clears both. A client
that never calls `AppShareSignInAccount` still shows the manual user name and password form.

When `interactive` was `true`, a successful account authentication shows the Lock Screen in
[lock-screen.js](lock-screen.js). The page then posts `input` only for manual packets from that
screen. Call `AppShareSignInPicture(base64)` with one JPEG frame of at most 262,144 decoded
bytes. It returns `true` only when the screen accepts the frame. Authentication-only attempts
ignore pictures and do not show the Lock Screen. Any outcome or a move to the background
destroys the screen. Its picture URLs are blob URLs; the page does not load other images.

## Check the packaged page

Run `node --test network/signin/client.test.cjs` with Playwright and Chromium available.
`APP_SHARE_PLAYWRIGHT` can point to an installed Playwright module and `APP_SHARE_CHROME`
can point to a local Chromium executable. The tests serve the file and Android asset
origins inside the browser fixture and use synthetic credentials and a synthetic ARD challenge.
