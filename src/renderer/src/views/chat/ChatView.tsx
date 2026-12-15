import { useCallback, useEffect, useMemo, useRef, useState, type JSX } from 'react'
import { RUNG_LABELS, type ChatCommand, type ClassBundle, type Thread, type ThreadMessage } from '@shared/types'
import { api, errorMessage, newStreamId } from '../../lib/api'
import { copyText } from '../../lib/clipboard'
import { chatDraftKey, readDraft, writeDraft } from '../../lib/drafts'
import { useApp } from '../../state/app'
import { RichText } from '../../components/RichText'
import { Icon, type IconName } from '../../components/Icon'
import { useStudy } from '../study/context'
import { checkDraft } from '../study/drafts'
import { ChatCtx, type ChatApi } from './chatContext'
import { Composer, parseSlash, SLASH_COMMANDS } from './Composer'
import { quoteMessage, splitQuoted } from '@shared/quote'
import { classMode, explainRequest, QUICK_LENGTHS } from '@shared/mode'
import { splitDirectives } from '@shared/directives'
import { Widget } from './Widget'

interface Pending {
  streamId: string
  user?: string
  text: string
  label: string
}

interface Props {
  bundle: ClassBundle
  thread: Thread | undefined
  /** The chat now exists (or was replaced): show it. */
  onThread: (threadId: string) => void
  onAddMaterials: () => void
  /** Ask for links to add as materials. */
  onAskLinks: () => void
  /** Add links found in the message being typed as materials. */
  onAddLinks: (urls: string[]) => void
  /** Tool requests from elsewhere (tutor offers, lesson buttons) to run in this chat. One-shot: call onHandled. */
  commandRequest: { command: ChatCommand; arg?: string; nonce: number } | null
  /** A highlighted passage to attach to the next message. One-shot: call onHandled. */
  quoteRequest: { text: string; source: string; nonce: number } | null
  onHandled: (kind: 'command' | 'quote') => void
}

/** The main chat: a conversation with the tutor in which tools post interactive widgets. */
/**
 * Mounted per chat (the parent remounts it when another chat is opened), so
 * in-flight state never leaks between chats.
 */
export function ChatView({ bundle, thread, onThread, onAddMaterials, onAskLinks, onAddLinks, commandRequest, quoteRequest, onHandled }: Props): JSX.Element {
  const { toast, jobs, settings } = useApp()
  /** Coach style shows the help ladder (rung tags, More help); Teach always explains in full. */
  const ladder = settings?.tutorStyle === 'coach'
  const study = useStudy()
  const classId = bundle.meta.id
  const mode = classMode(bundle.meta)
  /** A quick class before its course: the next message is the request the course is written from. */
  const awaitingRequest = mode === 'quick' && !bundle.quickCourse
  /** The reading time to ask for (null: mint picks it from the request). */
  const [minutes, setMinutes] = useState<number | null>(null)
  const [pending, setPending] = useState<Pending | null>(null)
  const [local, setLocal] = useState<Thread | undefined>(thread)
  const [follow, setFollow] = useState<{ messageId: string; quote: string; x: number; y: number } | null>(null)
  const [quote, setQuote] = useState<{ text: string; source: string } | null>(null)
  const bodyRef = useRef<HTMLDivElement>(null)
  const composerRef = useRef<HTMLTextAreaElement>(null)
  const stickToBottom = useRef(true)
  /** Mirrors stickToBottom for the "Jump to latest" pill. */
  const [atBottom, setAtBottom] = useState(true)
  // A call can outlive the view (another chat was opened meanwhile): its result must not steer the app.
  const alive = useRef(true)
  useEffect(() => {
    alive.current = true
    return () => {
      alive.current = false
    }
  }, [])
  const onThreadRef = useRef(onThread)
  onThreadRef.current = onThread
  /** The chat this view shows (or created itself). */
  const adopted = useRef<string | null>(thread?.id ?? null)

  // Prefer the freshest copy: the live bundle once it has caught up with our own result.
  const shown = useMemo(() => {
    if (!thread) return local
    if (!local || local.id !== thread.id) return thread
    return thread.updatedAt >= local.updatedAt ? thread : local
  }, [thread, local])

  // The unsent message, kept per chat: it survives leaving the chat and a restart.
  const draftKey = chatDraftKey(classId, shown?.id)
  const [draft, setDraft] = useState(() => readDraft(chatDraftKey(classId, thread?.id)))
  const savedKey = useRef(draftKey)
  useEffect(() => {
    // A new chat that became a real one takes its draft along.
    if (savedKey.current !== draftKey) writeDraft(savedKey.current, '')
    savedKey.current = draftKey
    writeDraft(draftKey, draft)
  }, [draftKey, draft])

  /** Put a sent message back in the box (with the passage it quoted) to edit and send again. */
  const restore = useCallback((text: string, replace: boolean) => {
    const quoted = splitQuoted(text)
    if (quoted.quote) setQuote({ text: quoted.quote, source: quoted.source ?? '' })
    const body = quoted.quote ? quoted.body : text
    setDraft((d) => (replace || !d ? body : d))
    composerRef.current?.focus()
  }, [])

  const adopt = useCallback((t: Thread) => {
    if (!alive.current) return
    adopted.current = t.id
    setLocal(t)
    onThreadRef.current(t.id)
  }, [])

  // One stream subscription for the view's lifetime.
  const streamRef = useRef<string | null>(null)
  /** The learner pressed stop: the call ends as cancelled, which is not an error to report. */
  const stopRequested = useRef(false)
  useEffect(
    () =>
      api.on.stream((e) => {
        if (!streamRef.current || e.streamId !== streamRef.current) return
        if (e.threadId && e.threadId !== adopted.current) {
          adopted.current = e.threadId
          onThreadRef.current(e.threadId)
        }
        if (e.delta) setPending((p) => (p && p.streamId === e.streamId ? { ...p, text: p.text + e.delta } : p))
      }),
    []
  )

  useEffect(() => {
    const el = bodyRef.current
    if (el && stickToBottom.current) el.scrollTo({ top: el.scrollHeight })
  }, [shown?.messages.length, pending?.text, pending?.user])

  /** Run a call that may stream a tutor message into this chat. */
  const run = useCallback(
    async (label: string, user: string | undefined, task: (streamId: string) => Promise<Thread>) => {
      if (pending) return
      const streamId = newStreamId()
      streamRef.current = streamId
      stopRequested.current = false
      stickToBottom.current = true
      setPending({ streamId, user, text: '', label })
      try {
        const out = await task(streamId)
        adopt(out)
      } catch (err) {
        if (!stopRequested.current) toast(errorMessage(err), 'error')
        if (user && !user.startsWith('/')) restore(user, false)
      } finally {
        streamRef.current = null
        setPending(null)
      }
    },
    [pending, adopt, toast, restore]
  )

  const submit = useCallback(
    (input: string) => {
      const attached = quote
      setQuote(null)
      const slash = parseSlash(input)
      if (slash) {
        // A tool on a quoted passage focuses on that passage.
        const arg = slash.arg || (attached ? `"${attached.text.slice(0, 400)}"` : '')
        const call = `/${slash.command}${arg ? ` ${arg}` : ''}`
        void run(TOOL_LABEL[slash.command], call, (streamId) => api.chat.command({ classId, threadId: shown?.id, command: slash.command, arg, streamId }))
        return
      }
      const text = attached ? quoteMessage(attached.text, attached.source, input || 'Can you help me understand this passage?') : input
      // The tutor also sees the answer being written for the open lesson, from any chat.
      const studyDraft = checkDraft(study.sessionId)
      void run(awaitingRequest ? 'Planning your course' : 'Thinking', text, (streamId) =>
        api.chat.send({ classId, threadId: shown?.id, message: text, streamId, studyDraft, minutes: awaitingRequest ? (minutes ?? undefined) : undefined })
      )
    },
    [run, classId, shown?.id, study.sessionId, quote, awaitingRequest, minutes]
  )

  const contents = bundle.contents
  const command = useCallback(
    (cmd: ChatCommand, arg?: string) => {
      // An item of the contents is asked for by name, in the words its chat opens with.
      const item = cmd === 'explain' ? contents?.items.find((i) => i.id === arg) : undefined
      const call = item ? explainRequest(item.title) : `/${cmd}${arg ? ` ${arg}` : ''}`
      void run(TOOL_LABEL[cmd], call, (streamId) => api.chat.command({ classId, threadId: shown?.id, command: cmd, arg, streamId }))
    },
    [run, classId, shown?.id, contents]
  )

  // Requests from outside the chat (offer chips, lesson buttons, quotes). Each runs once.
  const handled = useRef(new Set<number>())
  useEffect(() => {
    if (!commandRequest || handled.current.has(commandRequest.nonce) || pending) return
    handled.current.add(commandRequest.nonce)
    onHandled('command')
    command(commandRequest.command, commandRequest.arg)
  }, [commandRequest, command, onHandled, pending])
  useEffect(() => {
    if (!quoteRequest || handled.current.has(quoteRequest.nonce)) return
    handled.current.add(quoteRequest.nonce)
    onHandled('quote')
    setQuote({ text: quoteRequest.text, source: quoteRequest.source })
  }, [quoteRequest, onHandled])

  const moreHelp = () => {
    if (!shown) return
    void run('More help', undefined, (streamId) => api.threads.moreHelp({ classId, threadId: shown.id, streamId, studyDraft: checkDraft(study.sessionId) }))
  }

  const chatApi = useMemo<ChatApi>(
    () => ({
      threadId: shown?.id ?? '',
      busy: Boolean(pending),
      stream: (task) => run('Reviewing your code', undefined, task)
    }),
    [shown?.id, pending, run]
  )

  /** Show the Chat / Side chat toolbar at the selection in a reply, or put it away when there is none in view. */
  const placeFollow = useCallback(() => {
    const sel = window.getSelection()
    const body = bodyRef.current
    if (!sel || sel.isCollapsed || !sel.rangeCount || !body) return setFollow(null)
    const range = sel.getRangeAt(0)
    const node = range.commonAncestorContainer
    const el = (node instanceof Element ? node : node.parentElement)?.closest<HTMLElement>('[data-message-id]')
    const quote = sel.toString().replace(/\s+/g, ' ').trim()
    if (!el || !quote || !body.contains(el)) return setFollow(null)
    const rect = range.getBoundingClientRect()
    const view = body.getBoundingClientRect()
    if (rect.bottom < view.top || rect.top > view.bottom) return setFollow(null)
    setFollow({ messageId: el.dataset.messageId!, quote: quote.slice(0, 600), x: rect.left + rect.width / 2, y: rect.top })
  }, [])

  // The toolbar goes when the selection does (a click elsewhere, a key press).
  const following = Boolean(follow)
  useEffect(() => {
    if (!following) return
    const onChange = () => {
      const sel = window.getSelection()
      if (!sel || sel.isCollapsed) setFollow(null)
    }
    document.addEventListener('selectionchange', onChange)
    return () => document.removeEventListener('selectionchange', onChange)
  }, [following])

  const jumpToLatest = () => {
    const el = bodyRef.current
    if (!el) return
    stickToBottom.current = true
    setAtBottom(true)
    el.scrollTo({ top: el.scrollHeight })
  }

  const messages = shown?.messages ?? []
  const lastTutor = [...messages].reverse().find((m) => m.role === 'tutor')
  const rung = shown?.rung ?? bundle.independence.defaultRung
  const canMoreHelp = Boolean(ladder && shown && shown.anchor.kind === 'general' && lastTutor?.rung && !lastTutor.widget && rung < 4 && !pending)
  const lastUser = [...messages].reverse().find((m) => m.role === 'user')
  const showPendingUser = pending?.user && !(lastUser?.text === pending.user && messages[messages.length - 1] === lastUser)
  const empty = !messages.length && !pending
  const lastSent = pending?.user ?? lastUser?.text
  const recall = lastSent ? splitQuoted(lastSent).body || lastSent : undefined
  /** Try again on a failed reply: the message it answered goes back in the box. */
  const retry = (replyId: string) => {
    const before = messages.slice(
      0,
      messages.findIndex((m) => m.id === replyId)
    )
    const asked = before.reverse().find((m) => m.role === 'user')
    if (asked) restore(asked.text, true)
  }
  const job = jobs.filter((j) => j.classId === classId).at(-1)

  /** A course before its plan: the first message starts the intake. */
  const intake = mode === 'course' && bundle.meta.stage === 'intake'
  const listing = jobs.some((j) => j.classId === classId && /^Listing/.test(j.label))
  const chips: { text: string; run: () => void; icon?: IconName }[] = awaitingRequest
    ? QUICK_EXAMPLES.map((text) => ({ text, run: () => submit(text) }))
    : mode === 'simple'
      ? [
          // The first things in the material, one click from an explanation.
          ...(contents?.items.slice(0, 4) ?? []).map((item) => ({ text: item.title, icon: 'list' as const, run: () => study.command('explain', item.id) })),
          { text: 'Explain the main idea in plain words', run: () => submit('Explain the main idea in plain words') }
        ]
      : (intake
          ? ['I want to understand this deeply', 'I have an exam coming up', 'I need this for a project at work']
          : mode === 'quick'
            ? ['Explain the main idea in plain words', '/quiz', 'What should I read next?']
            : ['/lesson', '/quiz', 'Explain the main idea in plain words', '/code']
        ).map((text) => ({ text: text.startsWith('/') ? TOOL_CHIP[text] : text, icon: text.startsWith('/') ? commandIcon(text) : undefined, run: () => submit(text) }))

  const composer = (
    <Composer
      draft={draft}
      onDraft={setDraft}
      inputRef={composerRef}
      onSubmit={submit}
      busy={Boolean(pending)}
      onStop={
        pending
          ? () => {
              stopRequested.current = true
              void api.threads.cancel(pending.streamId)
            }
          : undefined
      }
      placeholder={
        awaitingRequest
          ? 'Describe what you want to learn, and how much you already know…'
          : empty
            ? intake
              ? 'What do you want to learn from this?'
              : mode === 'simple'
                ? 'Ask anything about this material, or type / for tools'
                : 'Ask anything, or type / for tools'
            : 'Reply… (/ for tools)'
      }
      centered={empty}
      mode={mode}
      autoFocus
      onAddMaterials={onAddMaterials}
      // A quick course is written from a description: it has no materials to add to.
      onAskLinks={mode === 'quick' ? undefined : onAskLinks}
      onAddLinks={mode === 'quick' ? undefined : onAddLinks}
      recall={recall}
      quote={quote}
      onClearQuote={() => setQuote(null)}
    />
  )

  return (
    <ChatCtx.Provider value={chatApi}>
      {empty ? (
        <div className="chat-hero" data-testid="chat-hero">
          <div className="hero-inner">
            <h1 className="hero-title">{intake || awaitingRequest ? 'What do you want to learn?' : bundle.meta.title}</h1>
            <div className="hero-sub">
              {bundle.sources.length ? (
                <span>
                  <Icon name="folderOpen" size={13} /> {bundle.meta.title} · {bundle.sources.length} source{bundle.sources.length === 1 ? '' : 's'}
                  {mode === 'simple' && contents ? ` · ${contents.items.length} thing${contents.items.length === 1 ? '' : 's'} to pick from` : ''}
                </span>
              ) : awaitingRequest ? (
                <span>Describe it, and mint writes you a short course to read. No lessons, no plan.</span>
              ) : mode === 'quick' ? (
                <span>Your course is open beside the chat. Ask anything about it.</span>
              ) : mode === 'simple' ? (
                <span>Add the paper or book you want to read. mint lists what is in it and explains what you pick.</span>
              ) : (
                <span>No materials yet: mint finds trusted sources, or add your own.</span>
              )}
              {mode === 'simple' && listing && !job && (
                <span className="hero-job">
                  <span className="spinner tiny" /> Listing what is in your material…
                </span>
              )}
              {job && (
                <span className="hero-job">
                  <span className="spinner tiny" /> {job.label}…
                </span>
              )}
            </div>
            {composer}
            {awaitingRequest && (
              <div className="hero-length" data-testid="quick-length">
                <span className="muted small">Length</span>
                <div className="seg" role="group" aria-label="Length of the course">
                  <button
                    className={minutes === null ? 'on' : ''}
                    aria-pressed={minutes === null}
                    onClick={() => setMinutes(null)}
                    title="mint picks a length from what you ask for"
                    data-testid="quick-length-auto"
                  >
                    Auto
                  </button>
                  {QUICK_LENGTHS.map((l) => (
                    <button
                      key={l.minutes}
                      className={minutes === l.minutes ? 'on' : ''}
                      aria-pressed={minutes === l.minutes}
                      onClick={() => setMinutes(l.minutes)}
                      data-testid={`quick-length-${l.minutes}`}
                    >
                      {l.label}
                    </button>
                  ))}
                </div>
              </div>
            )}
            <div className="hero-chips">
              {chips.map((c) => (
                <button key={c.text} className="hero-chip" onClick={c.run} disabled={Boolean(pending)} data-testid="hero-chip">
                  {c.icon && <Icon name={c.icon} size={13} />}
                  {c.text}
                </button>
              ))}
            </div>
          </div>
        </div>
      ) : (
        <>
          <div
            className="chat-body"
            ref={bodyRef}
            onMouseUp={() => setTimeout(placeFollow, 0)}
            onScroll={(e) => {
              const el = e.currentTarget
              stickToBottom.current = el.scrollHeight - el.scrollTop - el.clientHeight < 80
              setAtBottom(stickToBottom.current)
              // The toolbar follows its selection as the chat scrolls.
              if (follow || !window.getSelection()?.isCollapsed) placeFollow()
            }}
            data-testid="chat-body"
          >
            <div className="chat-col">
              {messages.map((m) => (
                <MessageView
                  key={m.id}
                  m={m}
                  isLast={m === lastTutor}
                  ladder={ladder}
                  canMoreHelp={canMoreHelp && m === lastTutor}
                  onMoreHelp={moreHelp}
                  onRetry={m.error && !pending ? () => retry(m.id) : undefined}
                />
              ))}
              {showPendingUser && <UserMessage text={pending!.user!} />}
              {pending && (
                <div className="msg tutor" data-testid="tutor-streaming">
                  {pending.text ? (
                    <RichText text={pending.text} streaming />
                  ) : (
                    <div className="thinking">
                      <span className="spinner tiny" /> {job?.label ?? pending.label}…
                    </div>
                  )}
                </div>
              )}
            </div>
          </div>
          <div className="chat-foot">
            {!atBottom && (
              <button className="jump-latest" onClick={jumpToLatest} data-testid="jump-latest">
                <Icon name="arrowDown" size={12} /> Jump to latest
              </button>
            )}
            <div className="chat-col">{composer}</div>
          </div>
        </>
      )}
      {follow && shown && (
        <div className="sel-toolbar floating-ask" style={{ left: follow.x, top: Math.max(8, follow.y - 44) }} onMouseDown={(e) => e.preventDefault()}>
          <button
            onClick={() => {
              setQuote({ text: follow.quote, source: 'Tutor' })
              setFollow(null)
              window.getSelection()?.removeAllRanges()
            }}
            data-testid="quote-in-chat"
          >
            <Icon name="chat" size={14} /> Chat
          </button>
          <button
            onClick={() => {
              study.ask({ kind: 'message', threadId: shown.id, messageId: follow.messageId, quote: follow.quote }, new DOMRect(follow.x, follow.y, 0, 0))
              setFollow(null)
              window.getSelection()?.removeAllRanges()
            }}
            data-testid="ask-followup"
          >
            <Icon name="ask" size={14} /> Side chat
          </button>
        </div>
      )}
    </ChatCtx.Provider>
  )
}

const TOOL_LABEL: Record<ChatCommand, string> = {
  quiz: 'Writing a quiz',
  code: 'Writing a code exercise',
  diagram: 'Drawing a diagram',
  lesson: 'Preparing the lesson',
  plan: 'Re-planning',
  explain: 'Reading the passage'
}

/** Requests to try, in a quick class that has no course yet. */
const QUICK_EXAMPLES = ['How public-key cryptography works, for a programmer', 'A 10-minute introduction to Bayesian reasoning', 'Rust ownership, coming from Python']

const TOOL_CHIP: Record<string, string> = { '/lesson': 'Start the next lesson', '/quiz': 'Quiz me', '/code': 'Give me a code exercise' }

function commandIcon(text: string): IconName {
  const slash = parseSlash(text)
  return SLASH_COMMANDS.find((c) => c.command === slash?.command)?.icon ?? 'sparkle'
}

function UserMessage({ text }: { text: string }): JSX.Element {
  const slash = parseSlash(text)
  if (slash)
    return (
      <div className="tool-call" data-testid="tool-call">
        <Icon name={commandIcon(text)} size={13} /> <b>/{slash.command}</b> {slash.arg && <span className="muted">{slash.arg}</span>}
      </div>
    )
  const { quote, source, body } = splitQuoted(text)
  if (quote)
    return (
      <div className="msg user quoted" data-testid="user-message">
        <blockquote className="user-quote">
          <span>{quote}</span>
          {source && <cite>{source}</cite>}
        </blockquote>
        {body}
      </div>
    )
  return (
    <div className="msg user" data-testid="user-message">
      {text}
    </div>
  )
}

/** A reply as plain text for the clipboard: a citation chip becomes "(Source, section)", the other chips go. */
function plainReply(text: string, sourceTitle: (sourceId: string) => string | undefined): string {
  return splitDirectives(text)
    .map((seg) => {
      if (seg.kind === 'text') return seg.text
      if (seg.directive.type !== 'cite') return ''
      const where = [sourceTitle(seg.directive.sourceId), seg.directive.section].filter(Boolean).join(', ')
      return where ? `(${where})` : ''
    })
    .join('')
    .replace(/[ \t]+$/gm, '')
    .trim()
}

interface MessageProps {
  m: ThreadMessage
  isLast: boolean
  ladder: boolean
  canMoreHelp: boolean
  onMoreHelp: () => void
  /** Set on a failed reply: puts the message it answered back in the box. */
  onRetry?: () => void
}

function MessageView({ m, isLast, ladder, canMoreHelp, onMoreHelp, onRetry }: MessageProps): JSX.Element {
  const study = useStudy()
  const [copied, setCopied] = useState(false)
  if (m.role === 'user') return <UserMessage text={m.text} />
  const copy = async () => {
    if (!(await copyText(plainReply(m.text, study.sourceTitle)))) return
    setCopied(true)
    setTimeout(() => setCopied(false), 1200)
  }
  return (
    <div className={`msg tutor ${m.error ? 'error' : ''}`} data-message-id={m.id} data-testid="tutor-message">
      {m.text && <RichText text={m.text} />}
      {m.widget && <Widget message={m} />}
      {m.text && !m.error && (
        <div className={`msg-actions ${isLast ? 'last' : ''}`}>
          <button className="icon-btn" title={copied ? 'Copied' : 'Copy'} aria-label={copied ? 'Copied' : 'Copy reply'} onClick={() => void copy()} data-testid="copy-reply">
            <Icon name={copied ? 'check' : 'copy'} size={14} />
          </button>
          {ladder && m.rung && !m.widget && (
            <span className="rung-tag" title="Help ladder: the tutor gives as little help as you need">
              {RUNG_LABELS[m.rung]}
            </span>
          )}
          {isLast && canMoreHelp && (
            <button className="link-btn" onClick={onMoreHelp} data-testid="more-help">
              <Icon name="lifebuoy" size={13} /> More help
            </button>
          )}
        </div>
      )}
      {m.error && onRetry && (
        <div className="msg-actions last">
          <button className="link-btn" onClick={onRetry} title="Put your message back in the box to send it again" data-testid="retry-reply">
            <Icon name="refresh" size={13} /> Try again
          </button>
        </div>
      )}
    </div>
  )
}
