# Screenshot to chat

A floating ball on the desktop starts a capture on a single click; it can be dragged anywhere, its spot is remembered, and a right-click hides it or ends the resident service. Adds a **Screenshot** button to the conversation composer's tool row. The host window hides as the capture starts - like any capture tool - so the overlay never contains the app it was launched from. Clicking it puts the desktop into selection mode — everything outside the region is dimmed by half while the selection keeps its brightness — then drag to select a region. The selection stays editable: move it, drag its handles to resize it, then confirm. The result is saved as a PNG, copied to the clipboard, and inserted into the current draft as an image attachment, ready to send together with your message.

The chrome follows the common capture-tool layout: a thin dark dashed outline, eight white round handles, a white rounded size chip just outside the top-left corner (`W * H`), and one white rounded bar under the selection holding flat identical items: eight annotation tools at its left ([pen][box][arrow][number][text][mosaic][undo][color]) and Copy / Cancel / Insert into chat after them.

## Usage

1. Open a conversation.
2. Click the **Screenshot** entry in the composer tool row or in the `+` menu — or press `Ctrl+Shift+X` while the DSH window has focus.
3. Drag over the area you want to capture. A single click on a window picks that window instead; hovering previews it with the dashed outline.
4. Adjust: drag inside the selection to move it, drag a corner or edge handle to resize it.
5. Annotate: pick a tool from the bar's left half; the pen draws freehand, box/arrow/mosaic take a dragged rectangle, mosaic pixelates the pixels underneath, number stamps 1, 2, 3 … on each click, text opens an inline box where you type (Enter commits, Esc cancels, clicking elsewhere commits too), the colour chip cycles 红/黄/蓝/黑/白, and `Ctrl+Z` or the undo item drops the last stroke. Right-clicking the pen or mosaic button steps 细/中/粗 and the hover card shows the current setting. Picking the active tool again returns the body to moving.
6. Confirm with `Enter`, a double-click inside the selection, or the **Insert into chat** pill; the host window is raised while the overlay closes, so a capture started from another app ends up in front of you. **Copy** puts the image on the clipboard without closing the selection (the label briefly reads "已复制"). **Cancel** and `Esc` discard it.
7. The screenshot appears as an attachment in the composer. Type your question and send.

## Notes

- The window shortcut fires only while DSH has focus, among four settings picked in **Settings → Screenshot** (`Ctrl+Shift+X` by default, `Ctrl+Shift+A`, `Alt+Shift+S`, off). Only one capture runs at a time, so a second press is ignored while the overlay is open.
- The **global hotkey** (`Alt+Shift+S` by default, `Ctrl+Alt+Shift+X`, or off) is registered with Windows by the resident helper, so it works with DSH in the background or covered by another app. It exists only while DSH runs: quit DSH and the binding goes with it. Shots taken this way are parked in a host-side inbox and picked up by the renderer within 3s, landing in whichever draft is open - or queued until a composer mounts if none is.
- All three preferences (entry placement, window shortcut, global hotkey) live only on a **Screenshot** page in Settings; the `+` menu keeps just the capture action, no configuration rows.
- Windows only: capture uses Windows PowerShell and .NET screen APIs.
- Multi-monitor: drag across monitors to capture any visible region; the selection overlay spans the whole virtual desktop, and coordinates are per-monitor DPI aware, so scaled displays are captured at their native pixels.
- Annotations live on one transparent, screen-sized layer, so the overlay never repaints paths mid-drag: a stroke is inked once on release and the per-frame paint blits the layer. The layer is blitted into the crop on save, which is why marks land exactly where they were painted.
- Once a stroke exists the selection freezes - moving or resizing the crop underneath screen-space marks would decouple them from what gets saved.
- The latest image is also copied to the clipboard, so you can paste it elsewhere.
- The PNG is written to the system temporary directory (`dsh-screenshot-tool`) only to hand its bytes over, then deleted; the clipboard keeps the copy.
- A resident PowerShell helper is preheated when the plugin loads (about 60–80MB private memory) so the overlay appears in roughly 130–220ms instead of restarting a process per click. It exits with the host, and any overlay it left open closes within a second if the host disappears.
- To read the image content, the active model must support image input.
