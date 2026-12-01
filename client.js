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

    return {
      inject: ['slots', 'conversation', 'commandUi'],
      apply(ctx) {
        const conversation = ctx.get('conversation')
        const commandUi = ctx.get('commandUi')
        const zh = typeof navigator !== 'undefined' && /^zh\b/i.test(navigator.language || '')
        const dicts = {
          en: {
            button: 'Screenshot',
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
          },
          zh: {
            button: '截屏',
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

          ctx.effect(() => commandUi.register({
            name: 'screenshot-placement',
            label: () => tr('placement'),
            description: () => tr('placementDesc'),
            icon: CameraIcon,
            available: () => true,
            ui: {
              kind: 'popupSelect',
              async options() {
                const current = placement
                return PLACEMENTS.map((id) => ({
                  id,
                  label: tr(id),
                  detail: tr(`${id}Desc`),
                  active: id === current,
                }))
              },
              onSelect(option) {
                setPlacement(option.id)
              },
            },
          }))

          ctx.effect(() => commandUi.register({
            name: 'screenshot-shortcut',
            label: () => tr('shortcutTitle'),
            description: () => tr('shortcutDesc'),
            icon: CameraIcon,
            available: () => true,
            ui: {
              kind: 'popupSelect',
              async options() {
                const current = shortcut
                const items = [{ id: 'off', label: tr('off'), active: current === 'off' }]
                for (const id of SHORTCUTS) {
                  const labelKey = id === 'ctrl+shift+x' ? 'cutX' : id === 'ctrl+shift+a' ? 'cutA' : 'cutS'
                  items.push({ id, label: tr(labelKey), active: id === current })
                }
                return items
              },
              onSelect(option) {
                setShortcut(option.id)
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
