# Postwoman

A lightweight, native macOS HTTP client built with SwiftUI and AppKit. It is a fast, Postman-compatible
alternative for sending API requests, organizing them into collections, and switching between environments.

On macOS 26 the interface uses native Liquid Glass; on macOS 14–15 it falls back to system materials.

## Features

- **Requests:** `GET`, `POST`, `PUT`, `PATCH`, `DELETE`, `HEAD`, `OPTIONS`, with query params, headers,
  timeouts and optional redirect following.
- **Request body:** JSON (with `//` comments, Beautify / Minify, `⌘/` to toggle comments), raw text,
  `x-www-form-urlencoded`, and multipart form (text fields and files).
- **Auth:** Bearer token, Basic auth, and API key (sent as a header or query parameter).
- **Tabs:** several requests open at once, with unsaved-change markers.
- **Collections and history:** save requests into folders; the last 200 sent requests are kept in history.
- **Environments and `{{variables}}`:**
  - variables are highlighted inline (accent color when defined, red when undefined);
  - hover a variable to see its value, edit it in place, or add it to the active environment;
  - secret variables are masked.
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
- Xcode 26 or later (Swift 6.2 toolchain), to build from source. The first build downloads the
  [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) package (MIT), so it needs network access.

## Build and run

Build a release `Postwoman.app` bundle in the project folder:

```bash
./build_app.sh
open Postwoman.app
```

Run a debug build straight from SwiftPM:

```bash
swift run Postwoman
```

Run the tests:

```bash
swift test
```

## Keyboard shortcuts

| Shortcut | Action |
|---|---|
| `⌘T` | New request tab |
| `⌘W` | Close tab |
| `⌘S` | Save request |
| `⌘↩` | Send request (or cancel a running one) |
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

Everything is stored locally as JSON in `~/Library/Application Support/Postwoman/`:

| File | Contents |
|---|---|
| `collections.json` | Collections, folders and saved requests |
| `environments.json` | Environments and their variables |
| `history.json` | Request history |
| `workspace.json` | Open tabs and the active environment |

Requests go through an ephemeral `URLSession`: cookies are not persisted between requests, and responses
are not cached. The console log is kept in memory only and is cleared when the app quits.

macOS AutoFill (password and contact suggestions) is turned off for the app's text fields, so macOS does
not start its per-app "AutoFill (Postwoman)" helper process. To turn it back on:

```bash
defaults write local.personal.postwoman NSAutoFillHeuristicsEnabled -bool true
```

## Project structure

```
Sources/
  PostwomanCore/   Models, HTTP client, persistence, cURL and Postman import/export,
                   variable resolution, JSON formatting (UI-independent, unit-tested)
  PostwomanApp/    SwiftUI app: views, sheets, and AppKit-backed editors
    ConsoleLog.swift       In-memory request log behind the console
    TerminalSession.swift  Long-lived shell process and terminal view (SwiftTerm)
    Components/    Liquid Glass helpers, segmented bar, code editor, variable fields and hover card
    Views/         Main window, sidebar, tab bar, request and response panes, sheets
      BottomPanel/ Console and terminal panel
Tests/
  PostwomanCoreTests/
build_app.sh       Builds the release binary and assembles Postwoman.app with its icon
```
