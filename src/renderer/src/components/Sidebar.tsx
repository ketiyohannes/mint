import { useEffect, useRef, useState, type JSX } from 'react'
import type { ClassBundle, SourceMeta } from '@shared/types'
import { useApp } from '../state/app'
import { api, timeAgo } from '../lib/api'
import { useUpdates } from '../lib/useUpdates'
import { chatDraftKey, writeDraft } from '../lib/drafts'
import { IS_MAC, shortcutLabel } from '../lib/shortcuts'
import { MODE_ICON, NEW_CLASS_KINDS, useNewClass, type NewClassKind } from '../lib/newClass'
import { useDeleteClass } from '../lib/deleteClass'
import { Icon, type IconName } from './Icon'
import { ThemePopover } from './ThemePopover'

export { IS_MAC }

export const KIND_ICON: Record<SourceMeta['kind'], IconName> = {
  pdf: 'pdf',
  web: 'globe',
  youtube: 'video',
  markdown: 'file',
  text: 'file',
  docx: 'file',
  html: 'globe'
}

/**
 * Classes like projects in a coding agent: open a folder to start one, and
 * the open class lists its chats (lessons are chats too).
 */
export function Sidebar({ bundle, onCollapse }: { bundle: ClassBundle | null; onCollapse: () => void }): JSX.Element {
  const { route, go, classes, jobs, run } = useApp()
  const activeClass = route.name === 'class' ? route.classId : null
  const activeChat = route.name === 'class' ? route.chatId : undefined
  const { creating, create, dialog: newClassDialog } = useNewClass()
  const deleteClass = useDeleteClass()

  const chats = bundle ? bundle.threads.filter((t) => t.anchor.kind === 'general').sort((a, b) => b.updatedAt.localeCompare(a.updatedAt)) : []

  return (
    <aside className="sidebar" data-testid="sidebar">
      <div className="sidebar-head">
        <button className="icon-btn sidebar-toggle" onClick={onCollapse} title={`Hide the sidebar (${shortcutLabel('toggleSidebar')})`} aria-label="Hide the sidebar" data-testid="sidebar-collapse">
          <Icon name="sidebarLeft" size={15} />
        </button>
        <span className="brand">
          <span className="brand-mark" aria-hidden="true" />
          mint
        </span>
        <span className="spacer" />
        <button className="icon-btn" onClick={() => void create('course')} disabled={creating} title="Open a folder of materials as a new course" aria-label="Open folder" data-testid="open-folder">
          {creating ? <span className="spinner tiny" /> : <Icon name="folderPlus" size={15} />}
        </button>
        <NewClassMenu disabled={creating} onPick={(kind) => void create(kind)} />
      </div>

      <div className="side-label">Classes</div>
      <nav className="class-list" aria-label="Classes">
        {classes.map((c) => {
          const active = activeClass === c.id
          const busy = jobs.some((j) => j.classId === c.id)
          return (
            <div key={c.id} className="class-group">
              <div className={`class-row ${active ? 'active' : ''}`}>
                <button className="class-open" aria-current={active ? 'page' : undefined} onClick={() => go({ name: 'class', classId: c.id })} title={c.title} data-testid="sidebar-class">
                  <Icon name={c.mode === 'course' ? (active ? 'folderOpen' : 'folder') : MODE_ICON[c.mode]} size={14} />
                  <span className="ellipsis">{c.title}</span>
                </button>
                {busy ? (
                  <span className="spinner tiny" />
                ) : c.reviewsDue > 0 ? (
                  <span className="count warn" title="Reviews due">
                    {c.reviewsDue}
                  </span>
                ) : null}
                <button
                  className="icon-btn ghost-hover"
                  title={active ? `New chat (${shortcutLabel('newChat')})` : 'New chat'}
                  aria-label={`New chat in ${c.title}`}
                  onClick={() => go({ name: 'class', classId: c.id, chatId: null })}
                  data-testid="new-chat"
                >
                  <Icon name="compose" size={12} />
                </button>
                <button className="icon-btn ghost-hover" title="Delete class" aria-label={`Delete class ${c.title}`} onClick={() => void deleteClass(c)} data-testid="sidebar-delete-class">
                  <Icon name="trash" size={12} />
                </button>
              </div>
              {active && bundle && bundle.meta.id === c.id && (
                <div className="chat-list">
                  {chats.map((t) => (
                    <div key={t.id} className={`chat-row ${activeChat === t.id ? 'active' : ''}`} data-testid="sidebar-chat">
                      <button className="chat-open" aria-current={activeChat === t.id ? 'page' : undefined} onClick={() => go({ name: 'class', classId: c.id, chatId: t.id })} title={t.title}>
                        <span className="ellipsis">{t.title}</span>
                        <span className="chat-time">{timeAgo(t.updatedAt).replace(' ago', '')}</span>
                      </button>
                      <button
                        className="icon-btn ghost-hover"
                        aria-label={`Delete chat ${t.title}`}
                        title="Delete chat"
                        onClick={() => {
                          if (!window.confirm(`Delete the chat "${t.title}"?`)) return
                          if (activeChat === t.id) go({ name: 'class', classId: c.id, chatId: null })
                          writeDraft(chatDraftKey(c.id, t.id), '')
                          void run(() => api.threads.remove(c.id, t.id))
                        }}
                        data-testid="sidebar-delete-chat"
                      >
                        <Icon name="trash" size={11} />
                      </button>
                    </div>
                  ))}
                  {!chats.length && <div className="side-empty small">No chats yet</div>}
                </div>
              )}
            </div>
          )
        })}
        {!classes.length && <div className="side-empty">Start from a folder, web links, a paper to explain, or a quick course.</div>}
      </nav>

      {newClassDialog}
      <div className="sidebar-foot">
        <UpdateRow />
        <div className="sidebar-foot-row">
          <button
            className={`class-row plain ${route.name === 'settings' ? 'active' : ''}`}
            aria-current={route.name === 'settings' ? 'page' : undefined}
            onClick={() => go({ name: 'settings' })}
            title={`Settings (${shortcutLabel('settings')})`}
            data-testid="nav-settings"
          >
            <Icon name="settings" size={14} /> Settings
          </button>
          <ThemePopover />
        </div>
      </div>
    </aside>
  )
}

/** The ways to start a class: a course (with or without materials), a simple class, or a quick course. */
function NewClassMenu({ disabled, onPick }: { disabled: boolean; onPick: (kind: NewClassKind) => void }): JSX.Element {
  const [open, setOpen] = useState(false)
  const ref = useRef<HTMLDivElement>(null)
  useEffect(() => {
    if (!open) return
    const onDown = (e: MouseEvent) => !ref.current?.contains(e.target as Node) && setOpen(false)
    const onKey = (e: KeyboardEvent) => {
      if (e.key !== 'Escape') return
      setOpen(false)
      // Back to the button that opened the menu.
      ref.current?.querySelector('button')?.focus()
    }
    window.addEventListener('mousedown', onDown)
    window.addEventListener('keydown', onKey)
    return () => {
      window.removeEventListener('mousedown', onDown)
      window.removeEventListener('keydown', onKey)
    }
  }, [open])
  return (
    <div className="new-class" ref={ref}>
      <button className={`icon-btn ${open ? 'on' : ''}`} onClick={() => setOpen((o) => !o)} disabled={disabled} title="New class" aria-label="New class" aria-expanded={open} data-testid="new-class">
        <Icon name="plus" size={15} />
      </button>
      {open && (
        <div className="menu new-class-menu" role="menu" data-testid="new-class-menu">
          {NEW_CLASS_KINDS.map((k) => (
            <button
              key={k.kind}
              role="menuitem"
              className="menu-item tall"
              onClick={() => {
                setOpen(false)
                onPick(k.kind)
              }}
              data-testid={`new-${k.kind}`}
            >
              <Icon name={k.icon} size={15} />
              <span className="menu-item-text">
                <b>{k.label}</b>
                <span className="muted">{k.hint}</span>
              </span>
            </button>
          ))}
        </div>
      )}
    </div>
  )
}

/** A new version, once found: download it, follow the download, then restart into it. */
function UpdateRow(): JSX.Element | null {
  const { status, download, install } = useUpdates()
  const state = status?.state
  if (state?.status === 'available') {
    return (
      <button className="class-row plain update-row" onClick={download} title={`mint ${state.version} is available`} data-testid="update-row">
        <Icon name="update" size={14} /> Update mint
        <span className="update-row-note">{state.version}</span>
      </button>
    )
  }
  if (state?.status === 'downloading') {
    return (
      <div className="class-row plain update-row" data-testid="update-row">
        <span className="spinner" /> Downloading update
        <span className="update-row-note">{state.percent}%</span>
      </div>
    )
  }
  if (state?.status === 'ready') {
    return (
      <button className="class-row plain update-row" onClick={install} title={`Restart into mint ${state.version}`} data-testid="update-row">
        <Icon name="update" size={14} /> Restart to update
      </button>
    )
  }
  return null
}
