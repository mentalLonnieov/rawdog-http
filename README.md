# Rawdog HTTP

*Skip the foreplay. Send the request.*

A lightweight, native macOS HTTP and WebSocket client built with SwiftUI and AppKit: no Electron, nothing
between you and the server. Send API requests, organize them into collections, switch between environments,
and import your existing Postman collections.

On macOS 26 the interface uses native Liquid Glass; on macOS 14–15 it falls back to system materials.

## Features

- **Requests:** `GET`, `POST`, `PUT`, `PATCH`, `DELETE`, `HEAD`, `OPTIONS`, with query params, headers,
  timeouts and optional redirect following. The URL bar and the Params table stay in sync. A redirect
  to another site (or from https to http) drops credential headers: `Authorization`, `Cookie`, the API
  key, headers that use a secret variable and headers named like `*token*`, `*key*`, `*session*`.
- **WebSocket:** pick **WS** in the method menu or open a WebSocket tab (`⌥⌘T`). Connect with the
  request's params, headers and auth, send text or JSON messages (`⌘↩`), and follow the message log and
  the handshake.
- **Request body:** JSON (with `//` comments, Beautify / Minify, `⌘/` to toggle comments), raw text,
  `x-www-form-urlencoded`, and multipart form (text fields and files).
- **Auth:** Bearer token, Basic auth, and API key (sent as a header or query parameter).
- **Tabs:** several requests open at once, with unsaved-change markers.
- **Collections and history:** save requests into folders; the last 200 sent requests are kept in history.
- **Environments and `{{variables}}`:**
  - Variables are highlighted inline. Hover to see a value, edit it, add a missing variable, or see what a built-in generates.
  - `{{$guid}}` and `{{$randomUUID}}` generate UUIDs v4, `{{$timestamp}}` gives Unix time in seconds,
    `{{$isoTimestamp}}` gives ISO 8601 time in UTC, and `{{$randomInt}}` gives an integer from 0 through 1000.
    Use `{{$randomInt(100, 700)}}` for custom bounds. Both endpoints are included and can be negative.
  - Each occurrence is evaluated separately when sending a request or calling `pm.variables.replaceIn()`.
    A user variable with the exact same name (including `$`) takes precedence.
  - Secret variables are masked and their values are kept in the Keychain, not on disk.
- **Responses:** Pretty, Raw, Headers and Preview views, plus status, timing and size.
- **cURL:** import a cURL command, or copy any request as cURL with variables either resolved or left as is.
- **Postman compatibility:** import Postman Collection v2.0 / v2.1 and environment files; export
  collections as v2.1.
- **Quick switcher** (`⌘K`) to jump to any saved request.
- **Console** (`⌥⌘C`): a log of every request sent in this session, like Postman's console. Each entry
  shows the final URL with variables resolved, the headers actually sent (including `Host`, `User-Agent`,
  `Accept-Encoding`), request and response bodies, remote address, protocol, TLS version, connection
  reuse, a timing waterfall (DNS, TCP, TLS, waiting, download) and the redirect chain. Filter by errors
  or text; copy an entry as cURL, reopen it in a tab, or paste it into the terminal.
- **Terminal** (`` ⌃` ``): your login shell (zsh by default) in the bottom panel, built on
  [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm). It keeps running while the panel is hidden.

## Requirements

- macOS 14 Sonoma or later (Liquid Glass requires macOS 26).
- Xcode 16 or later, to build from source. The first build downloads the
  [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) package (MIT), so it needs network access.

Build with Xcode 26 or later to get Liquid Glass. Xcode 16 builds the app without it, as if the
Liquid Glass switch in Settings were off. Xcode 16 also can't use the SwiftTerm version pinned in
`Package.resolved` (it needs Swift 6.2), so run `swift package update` once first. In Xcode, use
File → Packages → Update to Latest Package Versions. Either one switches to SwiftTerm 1.21.

## Build and run

Build a release `Rawdog HTTP.app` bundle in the project folder:

```bash
./build_app.sh
open "Rawdog HTTP.app"
```

### Signing

By default `build_app.sh` signs the app ad hoc. To sign it with a certificate instead, so the Keychain
keeps trusting the app across rebuilds, copy `signing.local.example` to `signing.local` (ignored by git)
and set `RAWDOG_SIGN_IDENTITY` to the SHA-1 hash or name of a code signing identity:

```bash
security find-identity -v -p codesigning
cp signing.local.example signing.local
```

An "Apple Development" certificate from Xcode works, and so does a self-signed code signing certificate
made in Keychain Access. The variable can also be set in the environment for a single build.

Run a debug build straight from SwiftPM:

```bash
swift run Rawdog
```

Run the tests:

```bash
swift test
```

## Keyboard shortcuts

| Shortcut | Action |
|---|---|
| `⌘T` | New request tab |
| `⌥⌘T` | New WebSocket tab |
| `⌘W` | Close tab |
| `⌘S` | Save request |
| `⌘↩` | Send request (or cancel a running one); for a WebSocket, connect, then send the message |
| `⌘L` | Focus the URL bar |
| `⌘K` | Quick switcher |
| `⌘I` | Import cURL or Postman |
| `⌘E` | Manage environments |
| `⌘\` | Toggle split layout (horizontal / vertical) |
| `⌥⌘C` | Show / hide the console |
| `` ⌃` `` | Show / hide the terminal |
| `⌥⌘K` | Clear the console |
| `⌘/` | Toggle `//` comments in the JSON body |
| `Esc` | Leave the focused input field |

## Data storage

Everything is stored locally as JSON in `~/Library/Application Support/Rawdog HTTP/`, readable by your
user only (folder `0700`, files `0600`):

| File | Contents |
|---|---|
| `collections.json` | Collections, folders and saved requests |
| `environments.json` | Environments and their variables, without the values of secret ones |
| `history.json` | Request history |
| `workspace.json` | Open tabs and the active environment |

The app used to be called Postwoman. On its first launch as Rawdog HTTP it copies the data from
`~/Library/Application Support/Postwoman/` and its settings; the old folder is left in place as a backup
and can be deleted afterwards.

The values of secret variables are encrypted in `environments.json` (AES-GCM, each value bound to its
variable), and only the 256-bit key is kept in the login Keychain (service `local.personal.rawdog-http`,
account `environment-secrets-key`), as Postman's vault does. Plaintext secrets an older version left in
the file, and values an earlier version kept in the Keychain itself (account `environment-secrets`), are
encrypted into the file on the next launch; that old Keychain item is then deleted. macOS asks once for
access to the key: choose **Always Allow**. It remembers the answer by the app's signature, so sign the
build with a certificate (see [Signing](#signing)); an ad hoc build gets a new signature each time and is
asked again after every rebuild.

**Secret Key** in Environments copies the key, saves it to a file, imports one or resets it. Until the
current key has been copied or saved, a reminder in the main window asks to keep a copy of it (only a hash
of the saved key is remembered, in the app's settings). To move the
data to another Mac or restore it from a backup, copy the data folder and import the exported key there.
Without the key, encrypted values show up empty and stay in the file untouched; importing the key unlocks
them, and resetting it deletes them. If the Keychain can't be read, nothing is re-encrypted; if no key can
be saved, values stay in plaintext so nothing is lost.

Requests go through an ephemeral `URLSession`: cookies are not persisted between requests, and responses
are not cached. The console log is kept in memory only and is cleared when the app quits.

macOS AutoFill (password and contact suggestions) is turned off for the app's text fields, so macOS does
not start its per-app "AutoFill (Rawdog HTTP)" helper process. To turn it back on:

```bash
defaults write local.personal.rawdog-http NSAutoFillHeuristicsEnabled -bool true
```

## Project structure

```
Sources/
  RawdogCore/      Models, HTTP and WebSocket clients, persistence, cURL and Postman import/export,
                   variable resolution, JSON formatting (UI-independent, unit-tested)
  RawdogApp/       SwiftUI app: views, sheets, and AppKit-backed editors
    ConsoleLog.swift       In-memory request log behind the console
    TerminalSession.swift  Long-lived shell process and terminal view (SwiftTerm)
    Components/    Liquid Glass helpers, segmented bar, code editor, variable fields and hover card
    Views/         Main window, sidebar, tab bar, request and response panes, sheets
      BottomPanel/ Console and terminal panel
Tests/
  RawdogCoreTests/
build_app.sh       Builds the release binary and assembles Rawdog HTTP.app with its icon
```

## License

[MIT](LICENSE)
