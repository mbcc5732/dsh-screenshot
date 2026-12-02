window.__ModuleLoader__.load({
  id: '@local/dsh-screenshot',
  factory(require) {
    const React = require('react')
    const h = React.createElement
    const CAPTURE_ROUTE = '/api/dsh-screenshot/capture'
    // The host kills its PowerShell at 130s; failing here first keeps the button
    // from sitting disabled through a dead request.
    const CAPTURE_TIMEOUT_MS = 140000

    // Where the entry lives: 'menu' = only in the composer "+" menu,
    // 'toolbar' = only the inline button, 'both' = both places.
    const PLACEMENT_KEY = 'dsh-screenshot:placement'
    const PLACEMENTS = ['menu', 'toolbar', 'both']
    const PLACEMENT_FALLBACK = 'both'
    const placementListeners = new Set()
    const shortcutListeners = new Set()
    // sessionId -> capture callback, published by the mounted composer button so
    // the menu row can drive the exact same flow (attachments need the slot's
    // inputActions and the session-bound conversation).
    const captureHandlers = new Map()

    function readPlacement() {
      try {
        const stored = window.localStorage.getItem(PLACEMENT_KEY)
        return PLACEMENTS.indexOf(stored) === -1 ? PLACEMENT_FALLBACK : stored
      } catch (error) {
        return PLACEMENT_FALLBACK
      }
    }

    let placement = readPlacement()

    // In-window shortcut: pressing it starts the same flow as the button or the
    // menu row. Window-scoped on purpose - the overlay is a local process, so a
    // system-wide hotkey would fire with no DSH window to drop the shot into.
    const SHORTCUT_KEY = 'dsh-screenshot:shortcut'
    const SHORTCUTS = ['ctrl+shift+x', 'ctrl+shift+a', 'alt+shift+s']
    const SHORTCUT_FALLBACK = 'ctrl+shift+x'

    function readShortcut() {
      try {
        const stored = window.localStorage.getItem(SHORTCUT_KEY)
        if (stored === 'off') return 'off'
        return SHORTCUTS.indexOf(stored) === -1 ? SHORTCUT_FALLBACK : stored
      } catch (error) {
        return SHORTCUT_FALLBACK
      }
    }

    let shortcut = readShortcut()

    function setShortcut(next) {
      if (next !== 'off' && SHORTCUTS.indexOf(next) === -1) return
      if (next === shortcut) return
      shortcut = next
      try {
        window.localStorage.setItem(SHORTCUT_KEY, next)
      } catch (error) {
        /* storage disabled: still applies for this session */
      }
      for (const listener of shortcutListeners) listener(next)
    }

    function subscribeShortcut(listener) {
      shortcutListeners.add(listener)
      listener(shortcut)
      return () => { shortcutListeners.delete(listener) }
    }

    function shortcutMatches(event) {
      if (shortcut === 'off') return false
      const key = String(event.key || '').toLowerCase()
      if (!key) return false
      if (shortcut === 'ctrl+shift+x') {
        return event.ctrlKey && event.shiftKey && !event.altKey && key === 'x'
      }
      if (shortcut === 'ctrl+shift+a') {
        return event.ctrlKey && event.shiftKey && !event.altKey && key === 'a'
      }
      return event.altKey && event.shiftKey && !event.ctrlKey && key === 's'
    }

    // System-wide hotkey: the resident helper registers it with RegisterHotKey,
    // so a press works while another app has focus. This half owns the value and
    // pushes it to the host on load and on every change.
    const HOTKEY_KEY = 'dsh-screenshot:hotkey'
    const HOTKEYS = ['alt+shift+s', 'ctrl+alt+shift+x']
    const HOTKEY_FALLBACK = 'alt+shift+s'
    const hotkeyListeners = new Set()
    const INBOX_ROUTE = '/api/dsh-screenshot/inbox'

    function readHotkey() {
      try {
        const stored = window.localStorage.getItem(HOTKEY_KEY)
        if (stored === 'off') return 'off'
        return HOTKEYS.indexOf(stored) === -1 ? HOTKEY_FALLBACK : stored
      } catch (error) {
        return HOTKEY_FALLBACK
      }
    }

    let hotkey = readHotkey()

    function syncHotkey() {
      try {
        fetch('/api/dsh-screenshot/hotkey', {
          method: 'POST',
          headers: { 'content-type': 'application/json' },
          body: JSON.stringify({ hotkey }),
        }).catch(() => {})
      } catch (error) { /* the host keeps its own last value */ }
    }

    function setHotkey(next) {
      if (next !== 'off' && HOTKEYS.indexOf(next) === -1) return
      if (next === hotkey) return
      hotkey = next
      try {
        window.localStorage.setItem(HOTKEY_KEY, next)
      } catch (error) {
        /* storage disabled: still applies for this session */
      }
      syncHotkey()
      for (const listener of hotkeyListeners) listener(next)
    }

    function subscribeHotkey(listener) {
      hotkeyListeners.add(listener)
      listener(hotkey)
      return () => { hotkeyListeners.delete(listener) }
    }

    // Floating ball: the resident helper owns the always-on-top window, and this
    // half only stores the user's choice and pushes it, so a restart comes back
    // looking the way it was left.
    const FLOAT_KEY = 'dsh-screenshot:float'
    const floatListeners = new Set()

    function readFloat() {
      try {
        return window.localStorage.getItem(FLOAT_KEY) === 'off' ? 'off' : 'on'
      } catch (error) {
        return 'on'
      }
    }

    let floatVisible = readFloat()

    function syncFloat() {
      try {
        fetch('/api/dsh-screenshot/float', {
          method: 'POST',
          headers: { 'content-type': 'application/json' },
          body: JSON.stringify({ on: floatVisible === 'on' }),
        }).catch(() => {})
      } catch (error) { /* the host keeps its own last value */ }
    }

    // The host is the truth: the ball can be hidden from its own context menu,
    // which the settings page never sees otherwise. Adopt, do not push back.
    function adoptFloatState(value) {
      if (value !== 'on' && value !== 'off') return
      if (value === floatVisible) return
      floatVisible = value
      try {
        window.localStorage.setItem(FLOAT_KEY, value)
      } catch (error) { }
      for (const listener of floatListeners) listener(value)
      diag({ stage: 'float-adopt', value })
    }

    function setFloat(next) {
      if (next !== 'on' && next !== 'off') return
      // No early return: if the ball drifted out of sync with this value (hidden
      // from its menu), picking the same option has to push it back anyway.
      floatVisible = next
      try {
        window.localStorage.setItem(FLOAT_KEY, next)
      } catch (error) {
        /* storage disabled: still applies for this session */
      }
      syncFloat()
      for (const listener of floatListeners) listener(next)
    }

    function subscribeFloat(listener) {
      floatListeners.add(listener)
      listener(floatVisible)
      return () => { floatListeners.delete(listener) }
    }

    function setPlacement(next) {
      if (PLACEMENTS.indexOf(next) === -1 || next === placement) return
      placement = next
      try {
        window.localStorage.setItem(PLACEMENT_KEY, next)
      } catch (error) {
        /* storage disabled: the choice still applies for this session */
      }
      for (const listener of placementListeners) listener(next)
    }

    function subscribePlacement(listener) {
      placementListeners.add(listener)
      listener(placement)
      return () => { placementListeners.delete(listener) }
    }

    function base64ToFile(base64, name) {
      const binary = atob(base64)
      const bytes = new Uint8Array(binary.length)
      for (let i = 0; i < binary.length; i += 1) bytes[i] = binary.charCodeAt(i)
      return new File([bytes], name, { type: 'image/png' })
    }

    // One capture at a time, shared by the button, the "+" menu row and the
    // shortcut: a double press must not open two overlays.
    let capturing = false
    // Latest mounted composer, so the shortcut knows which draft to attach to.
    let activeContext = null

    async function startCapture(context, onBusy) {
      if (capturing || !context) return
      capturing = true
      if (typeof onBusy === 'function') onBusy(true)
      try {
        const response = await fetch(CAPTURE_ROUTE, {
          method: 'POST',
          headers: { 'content-type': 'application/json' },
          body: '{}',
          signal: typeof AbortSignal.timeout === 'function'
            ? AbortSignal.timeout(CAPTURE_TIMEOUT_MS)
            : undefined,
        })
        const result = await response.json().catch(() => null)
        if (!response.ok || !result || !result.ok) {
          throw new Error(result && result.error ? result.error : `HTTP ${response.status}`)
        }
        // Cancelling is a normal end: the overlay closed on Esc, nothing to report.
        if (result.cancelled) return
        const file = base64ToFile(result.data, result.name || 'screenshot.png')
        const drafts = context.conversation.createDrafts(context.sessionId, [file], true)
        if (!context.inputActions.addAttachments(drafts.map((draft) => draft.id))) {
          context.conversation.releaseDraftAttachments(drafts)
          throw new Error('could not attach screenshot')
        }
      } catch (error) {
        // No toast on screen; failures stay diagnosable in the console.
        console.error('[dsh-screenshot]', error && error.message ? error.message : String(error))
      } finally {
        capturing = false
        if (typeof onBusy === 'function') onBusy(false)
      }
    }

    // Screenshots taken with the global hotkey arrive through the inbox instead
    // of a request; the open draft is wherever the composer was last mounted,
    // even if the window is in the background.
    const queuedFiles = []

    function attachFiles(files) {
      const context = activeContext
      if (!context) return false
      const drafts = context.conversation.createDrafts(context.sessionId, files, true)
      if (!context.inputActions.addAttachments(drafts.map((draft) => draft.id))) {
        context.conversation.releaseDraftAttachments(drafts)
        return false
      }
      return true
    }

    function flushQueuedFiles() {
      if (queuedFiles.length === 0 || !activeContext) return
      const files = queuedFiles.splice(0, queuedFiles.length)
      if (!attachFiles(files)) queuedFiles.unshift(...files)
    }

    let polling = false
    let waitedForComposer = false

    const STATE_ROUTE = '/api/dsh-screenshot/state'

    async function pollFloatState() {
      try {
        const response = await fetch(STATE_ROUTE, { method: 'POST', body: '{}' })
        if (!response.ok) return
        const result = await response.json().catch(() => null)
        if (result && result.ok) adoptFloatState(result.float)
      } catch (error) {
        /* the poll simply retries */
      }
    }

    async function pollInbox() {
      // Nothing to attach to yet; the file waits in the host inbox.
      if (polling) return
      if (!activeContext) {
        if (!waitedForComposer) {
          waitedForComposer = true
          diag({ stage: 'inbox-wait', reason: 'no-composer' })
        }
        return
      }
      polling = true
      try {
        // Long poll: the host answers as soon as a capture is parked, so the
        // image shows up right after the confirm key instead of on the next tick.
        const response = await fetch(INBOX_ROUTE, {
          method: 'POST',
          headers: { 'content-type': 'application/json' },
          body: JSON.stringify({ waitMs: 25000 }),
        })
        if (!response.ok) {
          const text = await response.text().catch(() => '')
          diag({ stage: 'inbox-http', status: response.status, body: text.slice(0, 120) })
          return
        }
        const result = await response.json().catch(() => null)
        if (!result || !result.ok) return
        adoptFloatState(result.float)
        if (!Array.isArray(result.items) || result.items.length === 0) return
        const files = result.items.map((item) => base64ToFile(item.data, item.name || 'screenshot.png'))
        const attached = attachFiles(files)
        if (!attached) queuedFiles.push(...files)
        diag({ stage: 'inbox', count: files.length, attached })
      } catch (error) {
        /* the poll simply retries */
      } finally {
        polling = false
      }
    }

    // The host appends these to %TEMP%\dsh-screenshot-client.log: a menu entry
    // that fails to register is invisible on screen, so it needs a paper trail.
    function diag(payload) {
      try {
        fetch('/api/dsh-screenshot/diag', {
          method: 'POST',
          headers: { 'content-type': 'application/json' },
          body: JSON.stringify(payload),
        }).catch(() => {})
      } catch (error) { /* diagnostics never break the plugin */ }
    }

    // The "+" menu's two sections are a hard-coded roster inside
    // @deepseek-ai/dsh-client-ui-commands (Add = file/goal/plan/feedback,
    // Commands = compact/permission/model/export); a contribution outside both
    // rosters is appended to the end of Commands and there is no public way to
    // ask for the Add group. So the runtime's candidate builder is wrapped: for
    // the empty-query menu only - the one place sections exist - the screenshot
    // row is lifted out and re-inserted directly below "file", carrying the
    // Add group's own section label. A typed query keeps the shared ranking
    // untouched, and if a future build renames the method nothing matches and
    // the row simply stays where it was.
    const PIN_MARK = '__dshScreenshotMenuPin'

    function liftRow(rows) {
      if (!Array.isArray(rows) || rows.length < 2) return rows
      const moving = []
      const rest = []
      for (const row of rows) {
        if (row && row.name === 'screenshot') moving.push(row)
        else rest.push(row)
      }
      if (moving.length === 0) return rows
      const anchor = rest.findIndex((row) => row && row.name === 'file')
      if (anchor === -1) return rows
      const section = rest[anchor].section
      const lifted = moving.map((row) => (section === undefined ? row : Object.assign({}, row, { section })))
      return rest.slice(0, anchor + 1).concat(lifted, rest.slice(anchor + 1))
    }

    function pinScreenshotRow(commandUi) {
      try {
        const carrier = typeof commandUi.candidates === 'function' ? commandUi : Object.getPrototypeOf(commandUi)
        const original = carrier && carrier.candidates
        if (typeof original !== 'function') {
          diag({ stage: 'pin-missing' })
          return
        }
        if (carrier[PIN_MARK] === true) return
        const wrapped = function (...args) {
          const result = original.apply(this, args)
          if (result === null || typeof result !== 'object' || typeof result.then !== 'function') return result
          return result.then((rows) => liftRow(rows))
        }
        carrier[PIN_MARK] = true
        carrier.candidates = wrapped
        let applied = carrier.candidates === wrapped
        if (!applied) {
          const proto = Object.getPrototypeOf(carrier)
          if (proto && typeof proto.candidates === 'function' && proto[PIN_MARK] !== true) {
            proto[PIN_MARK] = true
            proto.candidates = wrapped
            applied = proto.candidates === wrapped
          }
        }
        diag({ stage: 'pin', applied })
      } catch (error) {
        diag({ stage: 'pin-failed', error: String((error && error.stack) || error) })
      }
    }

    // Camera glyph: rounded body, a viewfinder hump on the top edge, thick lens
    // ring - one path so the hump merges into the outline. Shared by the
    // composer button and the two menu rows.
    function CameraIcon(props) {
      const size = (props && props.size) || 16
      return h('svg', {
        viewBox: '0 0 24 24', width: size, height: size,
        fill: 'none', stroke: '#3b7dd8', 'stroke-width': 2,
        'stroke-linecap': 'round', 'stroke-linejoin': 'round',
        'aria-hidden': true,
      },
        h('path', { d: 'M6.1 8.5H9Q12 5.1 15 8.5H17.9A2.5 2.5 0 0 1 20.4 11V17.9A2.5 2.5 0 0 1 17.9 20.4H6.1A2.5 2.5 0 0 1 3.6 17.9V11A2.5 2.5 0 0 1 6.1 8.5Z' }),
        h('circle', { cx: 12, cy: 14.3, r: 3.5 }),
      )
    }

    function ScreenshotButton({ inputActions, sessionId, conversation, t }) {
      const [busy, setBusy] = React.useState(false)
      const [mode, setMode] = React.useState(placement)

      React.useEffect(() => subscribePlacement(setMode), [])

      const onClick = React.useCallback(() => {
        startCapture({ conversation, inputActions, sessionId }, setBusy)
      }, [conversation, inputActions, sessionId])

      // Published while mounted - also while hidden in "menu" mode - so the
      // menu row and the shortcut never depend on this button being visible.
      React.useEffect(() => {
        captureHandlers.set(sessionId, onClick)
        activeContext = { conversation, inputActions, sessionId }
        // A hotkey shot taken while this composer was unmounted waits here.
        flushQueuedFiles()
        return () => {
          if (captureHandlers.get(sessionId) === onClick) captureHandlers.delete(sessionId)
          if (activeContext && activeContext.sessionId === sessionId) activeContext = null
        }
      }, [onClick, conversation, inputActions, sessionId])

      return h('span', {
        style: {
          position: 'relative',
          display: mode === 'menu' ? 'none' : 'inline-flex',
          alignItems: 'center',
        },
        title: t('button'),
      },
        h('button', {
          type: 'button',
          onClick,
          'data-dsh-screenshot': '',
          // Button presses steal focus from the draft editor; suppressing the
          // default at mousedown keeps the caret where the user left it, which
          // is what every native composer control does.
          onMouseDown: (event) => { event.preventDefault() },
          disabled: busy,
          'aria-label': t('button'),
          style: {
            display: 'inline-flex',
            alignItems: 'center',
            justifyContent: 'center',
            width: 30,
            height: 30,
            padding: 0,
            border: '1px solid transparent',
            borderRadius: 6,
            background: 'transparent',
            color: 'var(--dsw-alias-label-secondary, currentColor)',
            cursor: busy ? 'default' : 'pointer',
            opacity: busy ? 0.5 : 1,
          },
        }, h(CameraIcon, { size: 18 }))
      )
    }

    // Settings → Screenshot. Both preferences used to live only in the "+" menu,
    // which is a command palette, not a place to configure things; the same two
    // values get a real page here and the menu rows stay as a shortcut.
    const SETTINGS_BORDER = 'var(--dsw-alias-border-l2, rgba(0, 0, 0, 0.1))'
    const SETTINGS_BORDER_ON = 'var(--dsw-alias-border-selected, rgba(0, 0, 0, 0.24))'
    const SETTINGS_BG_ON = 'var(--dsw-alias-bg-layer-2, rgba(0, 0, 0, 0.04))'
    const SETTINGS_TEXT = 'var(--dsw-alias-label-primary, currentColor)'
    const SETTINGS_TEXT_SUB = 'var(--dsw-alias-label-secondary, inherit)'
    const SETTINGS_TICK = 'var(--dsw-alias-state-success-primary, #0a8f4c)'

    function SettingsChoice(props) {
      return h('button', {
        type: 'button',
        role: 'radio',
        'aria-checked': props.active,
        onClick: props.onSelect,
        style: {
          display: 'flex',
          alignItems: 'flex-start',
          gap: 10,
          width: '100%',
          padding: '10px 12px',
          textAlign: 'left',
          font: 'inherit',
          color: SETTINGS_TEXT,
          background: props.active ? SETTINGS_BG_ON : 'transparent',
          border: `1px solid ${props.active ? SETTINGS_BORDER_ON : SETTINGS_BORDER}`,
          borderRadius: 8,
          cursor: 'pointer',
        },
      },
        h('span', {
          'aria-hidden': true,
          style: { flex: '0 0 auto', width: 14, marginTop: 1, color: props.active ? SETTINGS_TICK : 'transparent' },
        }, '✓'),
        h('span', { style: { display: 'flex', flexDirection: 'column', gap: 2 } },
          h('span', { style: { fontSize: 13, fontWeight: 500, lineHeight: 1.4 } }, props.label),
          props.desc
            ? h('span', { style: { fontSize: 12, lineHeight: 1.4, color: SETTINGS_TEXT_SUB } }, props.desc)
            : null
        )
      )
    }

    function ScreenshotSettings(props) {
      const t = props.t
      const [state, setState] = React.useState(() => ({
        placement: props.getPlacement(),
        shortcut: props.getShortcut(),
        hotkey: props.getHotkey(),
        float: props.getFloat(),
      }))
      React.useEffect(() => {
        // The "+" menu rows write the same values, so the page has to follow
        // them rather than keep whichever value it mounted with.
        const offPlacement = props.subscribePlacement((value) => setState((prev) => Object.assign({}, prev, { placement: value })))
        const offShortcut = props.subscribeShortcut((value) => setState((prev) => Object.assign({}, prev, { shortcut: value })))
        const offHotkey = props.subscribeHotkey((value) => setState((prev) => Object.assign({}, prev, { hotkey: value })))
        const offFloat = props.subscribeFloat((value) => setState((prev) => Object.assign({}, prev, { float: value })))
        return () => { offPlacement(); offShortcut(); offHotkey(); offFloat() }
      }, [])
      const headings = (title, desc) => h('div', null,
        h('div', { style: { fontSize: 14, fontWeight: 600, lineHeight: 1.5 } }, title),
        h('div', { style: { fontSize: 12, marginTop: 2, lineHeight: 1.5, color: SETTINGS_TEXT_SUB } }, desc)
      )
      const group = (rows) => h('div', { role: 'radiogroup', style: { display: 'grid', gap: 8 } }, rows)
      return h('div', { style: { display: 'flex', flexDirection: 'column', gap: 28, padding: '4px 0 16px', color: SETTINGS_TEXT } },
        h('section', { style: { display: 'flex', flexDirection: 'column', gap: 10 } },
          headings(t('placement'), t('placementDesc')),
          group([
            { id: 'both', label: t('both'), desc: t('bothDesc') },
            { id: 'menu', label: t('menu'), desc: t('menuDesc') },
            { id: 'toolbar', label: t('toolbar'), desc: t('toolbarDesc') },
          ].map((option) => h(SettingsChoice, {
            key: option.id,
            label: option.label,
            desc: option.desc,
            active: state.placement === option.id,
            onSelect: () => props.setPlacement(option.id),
          })))
        ),
        h('section', { style: { display: 'flex', flexDirection: 'column', gap: 10 } },
          headings(t('shortcutTitle'), t('shortcutDesc')),
          group([
            { id: 'ctrl+shift+x', label: t('cutX') },
            { id: 'ctrl+shift+a', label: t('cutA') },
            { id: 'alt+shift+s', label: t('cutS') },
            { id: 'off', label: t('off') },
          ].map((option) => h(SettingsChoice, {
            key: option.id,
            label: option.label,
            active: state.shortcut === option.id,
            onSelect: () => props.setShortcut(option.id),
          })))
        ),
        h('section', { style: { display: 'flex', flexDirection: 'column', gap: 10 } },
          headings(t('hotkeyTitle'), t('hotkeyDesc')),
          group([
            { id: 'alt+shift+s', label: t('hkS') },
            { id: 'ctrl+alt+shift+x', label: t('hkX') },
            { id: 'off', label: t('off') },
          ].map((option) => h(SettingsChoice, {
            key: option.id,
            label: option.label,
            active: state.hotkey === option.id,
            onSelect: () => props.setHotkey(option.id),
          })))
        ),
        h('section', { style: { display: 'flex', flexDirection: 'column', gap: 10 } },
          headings(t('floatTitle'), t('floatDesc')),
          group([
            { id: 'on', label: t('floatOn') },
            { id: 'off', label: t('off') },
          ].map((option) => h(SettingsChoice, {
            key: option.id,
            label: option.label,
            active: state.float === option.id,
            onSelect: () => props.setFloat(option.id),
          })))
        )
      )
    }

    return {
      inject: ['slots', 'conversation', 'commandUi'],
      apply(ctx) {
        const conversation = ctx.get('conversation')
        const commandUi = ctx.get('commandUi')
        const zh = typeof navigator !== 'undefined' && /^zh\b/i.test(navigator.language || '')
        const dicts = {
          en: {
            button: 'Screenshot',
            settingsNav: 'Screenshot',
            row: 'Screenshot',
            rowDesc: 'Select a screen region and attach it as an image',
            placement: 'Screenshot entry',
            placementDesc: 'Choose where the screenshot entry lives',
            menu: '“+” menu only',
            menuDesc: 'One row inside the composer + menu, no toolbar button',
            toolbar: 'Toolbar button only',
            toolbarDesc: 'The camera button left of the composer',
            both: 'Both places',
            bothDesc: 'Button plus the + menu row',
            shortcutTitle: 'Screenshot shortcut',
            shortcutDesc: 'Press a key combo in this window to start a capture',
            off: 'Off',
            cutX: 'Ctrl + Shift + X',
            cutA: 'Ctrl + Shift + A',
            cutS: 'Alt + Shift + S',
            hotkeyTitle: 'Global hotkey',
            hotkeyDesc: 'Press it with any app in front; the shot lands in the open draft',
            hkS: 'Alt + Shift + S',
            hkX: 'Ctrl + Alt + Shift + X',
            floatTitle: 'Floating ball',
            floatDesc: 'A small ball stays on the desktop; one click starts a capture. Drag it wherever you like, the spot is remembered, right-click to tuck it away.',
            floatOn: 'Show the ball',
          },
          zh: {
            button: '截屏',
            settingsNav: '截图',
            row: '截图',
            rowDesc: '框选屏幕区域，作为图片附件插入',
            placement: '截图入口',
            placementDesc: '选择截图入口放在哪里',
            menu: '仅“+”菜单',
            menuDesc: '收进输入框「+」菜单里，工具栏不再占按钮',
            toolbar: '仅工具栏按钮',
            toolbarDesc: '输入框左侧的相机按钮',
            both: '两处都放',
            bothDesc: '按钮 + “+”菜单里各一个',
            shortcutTitle: '截屏快捷键',
            shortcutDesc: '在本窗口内按组合键直接开始截图',
            off: '关闭',
            cutX: 'Ctrl + Shift + X',
            cutA: 'Ctrl + Shift + A',
            cutS: 'Alt + Shift + S',
            hotkeyTitle: '全局热键',
            hotkeyDesc: '任何应用在前台都能按，截完直接进当前草稿',
            hkS: 'Alt + Shift + S',
            hkX: 'Ctrl + Alt + Shift + X',
            floatTitle: '悬浮窗',
            floatDesc: '桌面上常驻一个小圆球，点一下直接开始截图。可以拖到任意位置，位置会记住；右键可收起。',
            floatOn: '显示悬浮球',
          },
        }
        const tr = (key) => (zh ? dicts.zh : dicts.en)[key] || key

        ctx.slots.inject('conversation.input.left', () => ctx.slots.register({
          name: 'conversation.input.left',
          id: 'dsh-screenshot',
          order: 10,
          inject: (sessionId) => ({ sessionId }),
        }, (props) => h(ScreenshotButton, {
          inputActions: props.inputActions,
          sessionId: props.sessionId,
          conversation,
          t: tr,
        })))

        // A real settings page: the settings shell is a list slot, so any feature
        // can own one section and its nav entry.
        ctx.slots.inject('settings.section', () => ctx.slots.register({
          name: 'settings.section',
          id: 'screenshot',
          order: 60,
          label: () => tr('settingsNav'),
          inject: () => ({
            getPlacement: () => placement,
            getShortcut: () => shortcut,
            getHotkey: () => hotkey,
            subscribePlacement,
            subscribeShortcut,
            subscribeHotkey,
            setPlacement,
            setShortcut,
            setHotkey,
            getFloat: () => floatVisible,
            subscribeFloat,
            setFloat,
          }),
        }, (props) => h(ScreenshotSettings, Object.assign({}, props, { t: tr }))))

        diag({ stage: 'settings-section', registered: true })

        diag({
          stage: 'apply',
          hasCommandUi: commandUi !== undefined,
          hasSlots: ctx.get('slots') !== undefined,
          language: zh ? 'zh' : 'en',
        })

        if (commandUi === undefined) {
          console.error('[dsh-screenshot] commandUi unavailable: the + menu entry is off')
          return
        }

        pinScreenshotRow(commandUi)

        // Registered outside the menu so it works with the menu closed; capture
        // phase runs first so a host binding the same combo wins through
        // defaultPrevented.
        ctx.effect(() => {
          const onKeyDown = (event) => {
            if (event.defaultPrevented || event.repeat) return
            if (!activeContext) return
            if (!shortcutMatches(event)) return
            event.preventDefault()
            startCapture(activeContext)
          }
          window.addEventListener('keydown', onKeyDown, true)
          return () => window.removeEventListener('keydown', onKeyDown, true)
        })

        // Tell the host which combo it should hold down system-wide, then poll
        // for shots that arrived while another app had focus.
        ctx.effect(() => {
          syncHotkey()
          syncFloat()
          let stopped = false
          // One request stays parked at the host, so a shot that lands is attached
          // immediately; the loop only re-arms after an answer or a timeout.
          const loop = async () => {
            while (!stopped) {
              await pollInbox()
              await new Promise((resolve) => window.setTimeout(resolve, activeContext ? 30 : 400))
            }
          }
          void loop()
          const timer = window.setInterval(() => { void pollFloatState() }, 3000)
          return () => { stopped = true; window.clearInterval(timer) }
        })

        try {
          ctx.effect(() => commandUi.register({
            name: 'screenshot',
            label: () => tr('row'),
            description: () => tr('rowDesc'),
            icon: CameraIcon,
            // Re-read on every menu build, so switching to "toolbar only" drops
            // the row from the menu on the next open instead of leaving it behind.
            available: () => placement !== 'toolbar',
            ui: {
              kind: 'action',
              run(session) {
                const key = session === undefined || session === null ? '' : String(session.sessionId)
                const exact = captureHandlers.get(key)
                if (exact !== undefined) {
                  exact()
                  return
                }
                // The mounted composer button owns the flow for the active session.
                const element = document.querySelector('[data-dsh-screenshot]')
                if (element) {
                  element.click()
                  return
                }
                const any = captureHandlers.values().next().value
                if (any !== undefined) any()
              },
            },
          }))
        } catch (error) {
          diag({
            stage: 'register-failed',
            error: String((error && error.stack) || error),
          })
          console.error('[dsh-screenshot] could not register the menu entries', error)
        }
      },
    }
  },
})
