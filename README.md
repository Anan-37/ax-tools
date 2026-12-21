# ax

**The eyes and hands for AI agents on macOS** — a zero-dependency Swift CLI that reads, finds, clicks and verifies UI elements in any app.

It reaches where AppleScript cannot look: WebView interfaces such as Douyin and ChatGPT, and web pages inside a browser (`./ax Safari`). One binary; only the macOS system frameworks are used.

English | [中文](README.zh-CN.md)

## Quick start (30 seconds)

**Get the binaries:** download `ax` and `axcheck` from [Releases](../../releases), or build `ax` with `swiftc -O ax.swift -o ax` (needs Command Line Tools, not Xcode).

```bash
chmod +x ax axcheck

# 1. Check the app is readable through Accessibility, then read it
./axcheck Safari                       # "AX 可读（N 行）" → good to go
./ax Safari --refs                     # JSON list: ref, role, name, x/y/w/h

# 2. Find an element, click it, confirm the screen changed
./ax find Safari 登录                  # prints a ref
./ax click Safari 登录 --verify        # clicks and waits for the text to change
```

If macOS refuses to run the downloaded binary (“unidentified developer”), clear the quarantine flag: `xattr -d com.apple.quarantine ./ax`.

Only tested on **macOS arm64 (Apple Silicon)**; Intel is untested. There is no `--version` flag yet — quote the commit SHA (or release tag) when reporting an issue.

## Permissions

In System Settings → Privacy & Security:

- reading and clicking → **Accessibility**
- `pos` / `move` / `drag` / `scroll` → **Input Monitoring** or **Accessibility**
- `shot` → **Screen Recording**

Grant it to the terminal (or other host app) you run `ax` from, then restart that app.

## Examples

```bash
./ax 抖音                                  # read the current window's text
./ax find 抖音 推荐                        # find the “推荐” link and print its ref
./ax click 抖音 推荐 --verify              # click it and confirm the page changed
./ax click-at 抖音 301 210 --verify        # click by coordinate
./ax scroll -600 --at 800 500              # scroll down one screen at that point
./ax shot /tmp/screen.png                  # full-screen screenshot
```

## Command reference

```bash
./ax <App>              # read the current window's text (one text line per item, menus excluded); in a browser, the current page
./ax <App> --refs       # JSON: each item has ref, role, name, x, y, w, h
./ax <App> --tree       # indented full UI tree (add --json for nodes: depth/role/name/ref)
./ax <App> --menus      # read the menu bar too
./ax <App> --limit 500  # collect at most 500 clickable elements (default 3000)
./ax find <App> <name> [--role AXLink]   # find an element by name/role and print its ref
./ax click <App> <ref|name> [--verify [--wait ms] [--expect text] [--expect-not text]] [--no-restore] [--json]
./ax click-at <App> <x> <y> [--verify [--wait ms] [--expect text] [--expect-not text]] [--double] [--right] [--json]
./ax type <App> <text> [--window <id>] [--verify [--wait ms] [--expect text] [--expect-not text]] [--json]   # type; CJK goes via clipboard + Cmd-V, then the clipboard is restored
./ax key <App> <combo> [--window <id>] [--verify [--wait ms] [--expect text] [--expect-not text]] [--json]   # e.g. ax key Safari cmd+l / ax key 计算器 return
./ax keydown <App> <combo> [--window <id>] [--json]   # hold a key (e.g. shift+a); later release with ax keyup on the same combo
./ax mousedown | mouseup [--right|--middle] [--at <x> <y>] [--json]   # hold/release the mouse at the current pointer (global logical coordinates)
./ax apps [--json] | ./ax launch|activate|show <App> [--json]   # list running apps / open / bring to front / unminimise + bring to front
./ax actions <App> <ref|name> [--window <id>] [--json]   # list the element's native AX actions (e.g. AXPress / AXShowMenu)
./ax action <App> <ref|name> <AXAction> [--window <id>] [--verify] [--json]   # perform a native AX action
./ax setval <App> <ref|name> <text> [--window <id>] [--verify] [--json]   # write AXValue directly (writable controls only)
./ax select <App> <ref|name> <text> [--prefix text] [--suffix text] [--cursor before|after] [--window <id>] [--json]   # first occurrence by default; --prefix/--suffix narrow the context (include the spaces); --cursor sets a zero-length cursor
./ax at <App> <x> <y> [--window <id>] [--json]   # what AX element is at this point; with --window, x,y are window screenshot px
./ax waitfor <App> <text> [--window <id>] [--timeout ms] [--role AX...] [--json]   # wait for an element to appear, default 5000 ms
./ax hover <App> <ref|name> [--window <id>] [--json]   # move the mouse to the element centre and hover (the pointer stays there)
./ax ocr <image> [--json] | ./ax ocr --window <id> [--json]   # Vision OCR in one step: --window screenshots first; text + box coordinates
./ax pos                          # print the cursor position
./ax move <x> <y>                 # move the cursor
./ax drag <x1> <y1> <x2> <y2> [--no-restore] [--verify] [--window <id>]   # drag from A to B; with --window, coordinates are window screenshot px
./ax scroll <dy> [--at <x> <y>] [--window <id>]   # mouse wheel, negative = down; with --window, --at is window screenshot px; without --at it scrolls at the window centre
./ax windows <App> [--json]        # list that app's windows (id / on-screen / position and size / title)
./ax shot [<path>] [--window <id>]  # full-screen screenshot; --window captures just that window (no shadow)
./ax <App> --window <id|latest|prev> [--refs]  # read this window only (find/click/--verify also accept --window); latest/prev come from click --follow
./ax click-at <App> <x> <y> --window <id>  # x,y are window screenshot pixel coordinates (0,0 top-left)
./ax grid [<path>]                # screenshot with a coordinate grid overlay (100pt cells, with labels) — read coordinates straight off it
./ax scale                        # main screen logical size / scale factor / pixel size (for screenshot coordinate conversion)
./ax -h                           # usage overview
```

## Notes

- `App` is the display name (e.g. `抖音`, `ChatGPT`). `select`'s `--prefix` / `--suffix` are strictly adjacent context, including spaces (e.g. `--prefix 'alpha '`); `--cursor before|after` sets a zero-length cursor. `keydown` / `keyup` must use the same combo (e.g. `shift+a`): sending `keydown shift` then `keydown a` is not recognised as Shift+A. `mousedown` / `mouseup` act on the global mouse at the current pointer or at `--at`; they do not take `--window`. `apps` / `launch` / `activate` / `show` are app-level; `launch` calls `/usr/bin/open -a` (localised names such as 预览 may not resolve — use the name LaunchServices accepts, e.g. Preview).
- `--window <id>`: get an id from `./ax windows <App>`. Reading the tree, `find`, `click`, `click-at`, `--verify`, `type` and `key` are all restricted to that window; a window id that does not belong to this app is an error. `drag` / `scroll` also accept `--window` (coordinates are then window screenshot pixels; `scroll` without `--at` scrolls at the window centre).
- `click` / `click-at` automatically look for a new window: record window ids before the click, then check every 40 ms for up to 500 ms (tune with `--follow-wait <ms>`, 0–5000). Both same-app and cross-app new windows are checked; it prints `→ 新窗口 #<id> 《title》 <App>`. **Only a single trusted candidate** (same app, the foreground app before/after the click, or the app's main/focused window) is written to that app's `--window latest`; with several candidates, or none trusted, it only prints candidates and does not set `latest`. `--no-follow` turns this off. A cross-app window that appears only after 500 ms will be missed (raise `--follow-wait`). If the app's old `latest` is still alive when a new window is recorded, the old id is kept as that app's `--window prev` (one level, not a history stack). Using `--window latest` or `--window prev` first checks that the window still exists and belongs to that app — otherwise it exits with an error. `./ax <App> --window prev [--refs]` reads the window you were on before the last followed window.
- `shot --window <id>` prints `frame=… pt image=… px scale=…`; `click-at --window` takes pixel coordinates from that window screenshot and converts them itself — no need to divide by 2 on Retina. Window shots use `screencapture -o -l` (no shadow).
- `ax windows` lists only normal (layer 0), at-least-40×40 windows; the on-screen column is on/off; `--json` gives `{"windows":[...]}`.
- `click` physically clicks the centre of the element (CGEvent); after the click it moves the cursor back by default.
- `type` enters text through the clipboard (Chinese and English both work; the old clipboard is restored). `key` presses a key or shortcut — modifiers `cmd` / `shift` / `ctrl` / `alt(opt)` / `fn`, joined with `+` (e.g. `cmd+shift+t`). Key names include a–z, 0–9, return, tab, space, esc, delete, arrows, F1–F12 and so on.
- `type` / `key` with `--window` first bring the window to the front, make it the Main/Focused window and AXRaise it, then send the keys; tested on two TextEdit documents — `--window` hit the intended one each time. Without `--window`, the app is activated first.
- `--verify` re-reads the UI after an action (polling every 100 ms): by default it is ok once the text changes; `--expect <text>` waits for text to appear, `--expect-not <text>` for text to disappear (can be repeated; all must be satisfied). The JSON `verify` object has `ok` / `changed` / `added` / `removed`.
- `--no-restore` leaves the cursor where it is (supported by `click` / `drag`).
- `--json` prints one line of JSON (the element JSON for `click`; the click result for `click-at`) for scripts. The default `follow` object and the `--verify` object are merged into that same JSON object (no extra line).
- `--wait <ms>` with `--verify`: maximum wait in milliseconds (polling, returns as soon as satisfied), default 800. On timeout, `ok:false` and exit 1. `--expect` implies `--verify`.
- `actions` / `action` are the native AX action interfaces (AXUIElementCopyActionNames / AXUIElementPerformAction): what works depends on the actions the control supports. `setval` writes AXValue directly; failure usually means it is read-only — use `type` instead. `select` sets AXSelectedTextRange and reads back AXSelectedText to verify.
- **A ref is not a permanent snapshot**: every invocation walks the tree again, and a ref is a traversal index. If the tree has not changed (e.g. `find` then immediately `actions` / `click`) you can reuse it; if the UI has changed, re-run `--refs` / `find` — an old ref may point at a different element (like a stale CUA snapshot). Every read stores element signatures in `/tmp/ax-snap-<pid>-<window>.txt`; when the UI has changed since the last read, stderr prints `ax: 提示：界面自上次读后变过，旧 ref 可能已失效，请重新 --refs`; `--refs --json` also gains a `snapshot` field (hash).
- `at` calls AXUIElementCopyElementAtPosition and returns the element under that point (role / subrole / name / actions / frame; with `--window`, coordinates are window screenshot pixels, same as `click-at`); exit 1 if no element is there.
- `waitfor` checks once immediately; if nothing matches it attaches an AXObserver to the app (window created / focus / value / title / layout / selected text / activation / move notifications) and re-walks the current window looking for an item whose name contains the text; it also wakes every 0.2 s. `--timeout` defaults to 5000 ms. On success it prints the item JSON plus `found` / `waitedMs` / `ok`; on timeout exit 1 and (with `--json`) `found:false / ok:false / timeout:true`.
- `hover` only moves the real mouse and sends `mouseMoved` to the element centre — it does **not** move back (that would end the hover); use `./ax move x y` yourself. `ocr` uses the system Vision framework (Chinese and English); with `--window` it first screenshots that window to `/tmp/ax-ocr-<id>.png`, then reads it; `--json` lines carry text / confidence / x / y / w / h (`x`/`y` are image pixel coordinates, `w`/`h` the box).
- `--double` / `--right` apply only to `click-at`: double-click / right-click.
- `drag --verify` compares screenshots before and after the drag to tell whether anything changed — approximate.
- Window id ↔ AXWindow: first `_AXUIElementGetWindow` (a private API) grabs the AXWindow's CGWindowID; if that fails it falls back to matching frames within 30 pt. This keeps Stage Manager thumbnails (CG 101×139 pt vs AX 905×701 pt) paired correctly.

## Known issues

- If you only get the line `AXApplication :: <name>` and no window content, the window is probably minimised — AX does not expose minimised windows; bring it to the front first.
- `click-at`, `drag` and `scroll` move the **real mouse**: a wrong coordinate really happens. Confirm the position before a coordinate operation.
- Flutter apps such as FlClash do not expose their controls to Accessibility (`--refs` is empty); click by coordinates.
- Retina: `ax` uses logical points (e.g. 1470×956) while a full-screen screenshot is in physical pixels (e.g. 2940×1912). To use a pixel point measured on the screenshot, run `./ax scale` for the factor (usually 2) and divide. **Window mode needs no maths**: `./ax shot <path> --window <id>` prints pixel scale, and `click-at <App> <x> <y> --window <id>` takes window screenshot pixels directly (0,0 = image top-left).
- In a browser you can read the web elements (`./ax Safari`), but not the system UI outside the page.
- `grid` marks ticks in logical points (the same coordinate system as `click` / `click-at`): read the number off the grid and use it — no scale division.

## Should you use AX at all?

Before automating any app, run `./axcheck <App>`:

- It prints `AX 可读（N 行）` → read with `./ax <App>`, operate with `find` / `click`.
- `AX 只有 N 行` / `AX 超时` → this app cannot be read; use a screenshot + OCR (`ax shot` or the system screenshot tool). For Electron apps, try relaunching with `--force-renderer-accessibility`:
  `open -a <App> --args --force-renderer-accessibility`
- Known: Chaoxing (学习通, Electron) can block `ax` for 60 seconds during startup; after signing in and settling it reads 400+ lines — do not judge it at launch.

## Safety: confirmations and logs

- There is no per-app authorisation prompt; ordinary clicks, typing and key presses run.
- Dangerous actions (the target text contains 发送/提交/发布/删除/清空/移除/付款/支付/购买/下单/转账/注销/解绑/重置/退出登录/举报/拉黑 or the English equivalents, or you pass `--danger`) are **not run by default**: exit 2, stdout `{"ok":false,"blocked":"needs-confirmation","action":...,"app":...,"target":...,"hint":...}`. The agent should show this action to the user for confirmation; after the user agrees, re-run the same command with `--confirmed`.
- `--dialog` shows a local macOS “ax dangerous action confirm” dialogue (Allow once / Cancel) instead — only for when a person is at the computer; a remote phone user cannot see it.
- Every `click` / `click-at` / `type` / `key` appends one JSONL line to `~/Library/Logs/ax/actions.jsonl` (ts, action, app, window, target, ok, verifyOk); use `./ax log [N]` for the last N. Local only, never uploaded.

## License and contributing

MIT — see [LICENSE](LICENSE). Copyright (c) 2026 anan.

Issues and PRs are welcome. This is a personal project, so there is no promised response time. Changes that do not break existing commands and explain themselves are welcome.
