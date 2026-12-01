# DSH Screenshot

[![DSH Market](https://raw.githubusercontent.com/2BingLing/dsh-market/master/assets/readme/badge-listed-en.svg)](https://dsh.market/) [![Windows only](https://img.shields.io/badge/platform-Windows-0078d4)](#install)

The capture entry has two possible homes: a camera button in the composer tool row, and a **Screenshot** row in the composer `+` menu. Either one drags a region (the chrome is the familiar capture-tool layout: dimmed desktop, dashed outline, size chip, action bar), confirms, and the PNG lands in the draft as an image attachment. Both places ship enabled, and **Settings → Screenshot** switches between menu only, button only, or both.

**Windows only.** The overlay is a Windows PowerShell + WinForms window; other platforms are refused explicitly (HTTP 501) instead of failing silently.

![selection UI](https://raw.githubusercontent.com/mbcc5732/dsh-screenshot/main/docs/preview.png)

![annotation flow: capture, circle, arrow, numbered badges, a text label, mosaic, insert into chat](https://raw.githubusercontent.com/mbcc5732/dsh-screenshot/main/docs/flow.gif)

## Features

- **Region capture** — drag any rectangle on the desktop, or single-click a window to take the whole window; the region stays movable and resizable before you commit. The DSH window hides itself the moment a capture starts, so it never ends up inside the shot.
- **Annotation you can undo** — pen, box, arrow, numbered step badges, text labels, mosaic, colour cycle and per-stroke undo, painted on a transparent layer above the frozen pixels; pen weight and mosaic coarseness each step through 细/中/粗 by right-clicking the button.
- **One-click into the conversation** — the result is cropped, flattened with your marks and attached to the current draft; nothing is written to disk.
- **Two entry points, switchable** — a camera button in the tool row and a **Screenshot** row in the `+` menu (`dsh-screenshot:placement` decides which).
- **Window shortcut** — `Ctrl+Shift+X` starts a capture anywhere in the DSH window; the shortcut section in **Settings → Screenshot** switches it to `Ctrl+Shift+A`, `Alt+Shift+S` or off. One capture at a time, so a double press cannot stack overlays.
- **Global hotkey** — `Alt+Shift+S` works with DSH in the background or covered by another app, and the shot lands in the draft that is open, so you never have to switch windows first. Same section in settings switches it to `Ctrl+Alt+Shift+X` or off.
- **Floating ball** — a 48px disc stays on the desktop and starts a capture on one click, through the same path as the hotkey. Drag it anywhere and the spot is remembered; right-click for **hide** or **quit the service**. It steps out of the frame for the grab, so it never appears in the shot. Toggle it under **Settings → Screenshot → Floating ball**.
- **Zero configuration** — no keys, no extra service, no network calls; `Ctrl+Z` undoes, `Esc` cancels.
- **Windows only** — PowerShell + WinForms overlay, other platforms get an explicit HTTP 501.

## Usage

1. Pick **Screenshot** in the `+` menu (or the camera button, depending on where you put the entry) — or use a key: `Ctrl+Shift+X` inside the DSH window, `Alt+Shift+S` as a global hotkey that works with any app in front.
2. Drag a region; a single click on a window picks that window, with a dashed hover preview.
3. The selection stays editable: drag inside it to move, drag the eight white round handles to resize.
4. Annotate: the left half of the bar is [pen][box][arrow][number][text][mosaic][undo][color]. Pick one to enable it, pick it again to hand the body back to moving. The pen draws freehand; box, arrow and mosaic take a dragged rectangle; mosaic pixelates the pixels underneath; **number** stamps 1, 2, 3 … on each click, for step-by-step screenshots; **text** drops a label you type in place (`Enter` commits, `Esc` cancels, clicking elsewhere commits too); the colour chip cycles 红/黄/蓝/黑/白; `Ctrl+Z` or undo drops the last stroke. **Right-click the pen or mosaic button** to step 细/中/粗 — the hover card shows the setting you are on.
5. Confirm with `Enter`, a double-click inside the selection, or the **Insert into chat** pill — DSH comes to the foreground as it closes, so a capture taken with the global hotkey lands in view. **Copy** only fills the clipboard (label flashes 已复制) without closing. **Cancel** / `Esc` discards.
6. The image appears in the composer; type your question and send.

Once a stroke exists the selection is frozen: marks live in screen coordinates, so moving or resizing the crop underneath them would decouple the marks from what gets saved. Undo them away to adjust the region again.

### Where the entry lives

**Settings → Screenshot** holds four sections - where the entry lives, the window shortcut, the global hotkey and the floating ball; a pick applies immediately and is remembered in browser localStorage across restarts:

- **Both places** (default) — button plus menu row.
- **`+` menu only** — the button retracts, leaving one menu row (it sits in the 添加 group, right under 文件).
- **Toolbar button only** — just the camera button left of the composer.

Chrome: everything outside the selection is dimmed by half while the region keeps its brightness; a dark dashed outline, eight white round handles, a white rounded size chip outside the top-left corner, and a white rounded action bar under the selection: eight annotation tools at its left, then the identical Copy / Cancel / Insert into chat items. No toasts.

## Configuration

The only settings are where the entry lives and the two key combos, all changed from the UI rather than a file:

| Key | Values | Default |
| --- | --- | --- |
| `dsh-screenshot:placement` (localStorage) | `both` / `menu` / `toolbar` | `both` |
| `dsh-screenshot:shortcut` (localStorage) | `ctrl+shift+x` / `ctrl+shift+a` / `alt+shift+s` / `off` | `ctrl+shift+x` |
| `dsh-screenshot:hotkey` (localStorage) | `alt+shift+s` / `ctrl+alt+shift+x` / `off` | `alt+shift+s` |

The global hotkey is registered with Windows (`RegisterHotKey`) and the floating ball is a window of its own, both owned by the resident overlay helper - so they only exist while DSH runs: quit DSH and both go with it, nothing is left behind.

Pick it in **Settings → Screenshot**; the choice survives a restart. There is no config file and nothing to install besides the plugin itself.

## Install

```bash
dsh plugin --profile web add github:mbcc5732/dsh-screenshot
```

- **Locally**: drop this directory into `default-workspace/` and mount it through `cordis.patch.yml` — that is how it currently runs.
- **Through the market index**: add `https://mbcc5732.github.io/dsh-screenshot/index.json` as an index source, search `截图`, install. Same bundle, see below.

## Publishing to the plugin market

The DSH plugin market is a **JSON index** (format 1), not an app-store upload: host the index at any HTTPS URL, and users add that URL as an index source in the plugin market to find and install this bundle.

1. Push to a public repository (GitHub et al.) containing this directory.
2. Build the index:
   ```
   node market/build-index.mjs --repo https://github.com/<you>/dsh-screenshot
   ```
   With a git checkout, `commit`, `publishTimestamp` and the URL default to `HEAD`, the commit date and the `origin` remote; `--commit`, `--timestamp` and `--path` (package subdirectory) override them.
   For npm, use `--npm --registry https://registry.npmjs.org` — that also requires actually publishing the package and renaming `name` to your own scope.
3. Upload the resulting index to any HTTPS static host (GitHub Pages, object storage, your own domain). This repository already serves one:

   ```
   https://mbcc5732.github.io/dsh-screenshot/index.json
   ```

4. Add that URL as an index source in the plugin market. Installs use a pinned spec like
   `git+https://github.com/mbcc5732/dsh-screenshot.git#<40-hex-commit>`.

Republishing after a code change: commit, push, then rebuild `docs/index.json` from the new HEAD and push it again.

```
git add . && git commit -m "..." && git push
node market/build-index.mjs --out docs/index.json
git add docs/index.json && git commit -m "index: rebuild" && git push
```

`market/example.index.json` is the sample produced from an example repository; its shape passes DSH's own validator (`parseMarketIndex` from `@deepseek-ai/dsh-plugin-market-index`).

Listing in the official index is curated by the DeepSeek team; this repository has no self-serve entry point.

## Permissions and implementation

- Keeps one resident `powershell.exe` (`capture.ps1 -Serve`) preheated, so a click costs ~130–220ms. It exits with the host, and closes any open overlay within a second if the host disappears.
- Captures the whole desktop (per-monitor DPI v2, native pixels on scaled displays), crops to the selection, writes a PNG into `%TEMP%\dsh-screenshot-tool`, hands the bytes back and deletes the file at once; the clipboard keeps a copy.
- Only the pixels you framed are uploaded; no other window leaks into the attachment.

## Docs

- `docs/DETAIL.md` / `docs/DETAIL.zh.md` — behaviour and limits, item by item.
