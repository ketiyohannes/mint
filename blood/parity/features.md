# mint feature inventory and parity oracles

Base: \`ketiyohannes/mint\` main @ \`714e277e6\`. Scout pass, read-only. **Evidence level: static-only** (rg and file views). I ran nothing and launched nothing.

Columns: **Source** gives file:line under \`src/\` unless the path says otherwise; \`R/\` = \`src/renderer/src/\`, \`M/\` = \`src/main/\`, \`S/\` = \`src/shared/\`. **State** is where the feature persists: \`settings.json\`, \`secrets.json\`, a class file \`classes/<id>/state/<key>.json\`, \`class.json\`, \`windows.json\` (popout bounds), \`ls:<key>\` (renderer localStorage), or \`-\` (in memory only). **Test today**: \`flow:N\` is a line in \`tests/e2e/flow.spec.ts\`; \`u:<file> "<it>"\` is a unit test in \`tests/unit\`; \`none\` means no automated check. \`live\` marks tests that run only with \`MINT_LIVE*\` set.

Totals: 77 \`MintApi\` methods and 6 event channels (\`S/api.ts:36-197\`); 325 \`data-testid\` sites (309 unique ids); 2 e2e tests (\`flow:91\`, \`flow:1136\`) with 44 \`shot()\` screens; 32 unit files with 319 \`it\` blocks, 13 of them live-only (\`live-harness\`, \`modes.live\`, \`codex.live\`).

## 1. Feature table

### A. App shell, windows, lifecycle (main process)

| ID | Feature | Behaviour | Source | State | Test today | Edge cases to keep |
|---|---|---|---|---|---|---|
| F-001 | Single instance | A second launch quits itself. The first restores and focuses its window, or recreates the window on macOS if it was closed. | M/index.ts:36-37, 358-376 | OS lock in userData | none (the lock is off under MINT_E2E, index.ts:36) | A copy that lost the lock must not start the core (index.ts:360). Dev and installed profiles hold separate locks. |
| F-002 | Profiles | A source build uses \`mint-dev\`; MINT_USER_DATA, MINT_DATA_DIR and MINT_DEV_PROFILE=0 override it. The dev window title is "mint (dev)". | M/index.ts:27-33, 46-47, 146, 162 | userData path | none | The page \`<title>\` must not overwrite the dev marker. |
| F-003 | Main window chrome | 1440×920, minimum 1040×680. macOS: hiddenInset with traffic lights at (16,18). Windows: hidden title bar with a 51 px overlay in theme colours. Linux: default chrome. | M/index.ts:96-103, 140-160, 214-223 | - | none (the harness sets the viewport, harness.ts:48) | **The main window's size and position are not remembered**; only popouts restore bounds. |
| F-004 | No-flash theming of windows | The window background and nativeTheme follow the saved palette before first paint. Under System, an OS light/dark switch repaints the chrome. | M/index.ts:104-133, 327-343 | settings.json:theme | flow:164-200 (watcher across reload); u:core-logic "stored theme at start-up", "core theme hook" | A first run or an unreadable settings file falls back to system (index.ts:336). |
| F-005 | macOS stay-alive | Closing every window keeps the app running; Dock activate or a relaunch reopens a window. | M/index.ts:346-348, 368-372, 378-380 | - | none | Popouts close with the main window (index.ts:220-221). |
| F-006 | Graceful quit | Quit waits up to 3 s for the core: pending exports are written and the agent process stops. Then a staged update applies. | M/index.ts:382-398 | class exports | u:hardening "writes exports still waiting on their timer" | Quit must never hang. |
| F-007 | Start failure | A failed start shows "mint could not start" and exits with code 1. | M/index.ts:351-356 | - | none | Example: a data folder mint may not write. |
| F-008 | Menus and context menus | macOS gets Electron's default app menu; Windows and Linux have no menu bar (\`removeMenu\`). **There are no custom context menus anywhere.** Spellcheck is on, but no menu offers its suggestions. | M/index.ts:158, 164-165 | - | none | Edit shortcuts (copy, paste, undo) still work in the page without a menu. |
| F-009 | DevTools | F12 in source builds; View → Toggle Developer Tools from the macOS default menu. | M/index.ts:170-177 | - | none | Dev only. |
| F-010 | Navigation lock | App windows never navigate away. \`window.open\` and model-text links open http(s) in the system browser. | M/index.ts:179-186; R/components/RichText.tsx:45-50 | - | none | Only http(s) is allowed out (app.ts:250). |
| F-011 | Permissions | Only fullscreen (video) and clipboard writes from an app window's main frame are granted. | M/index.ts:244-259 | - | flow:301 (copy, but the clipboard is stubbed) | Frames (diagram, video) may not write the clipboard. |
| F-012 | YouTube embed referrer | A Referer header is set so the nocookie player will play. | M/index.ts:260-263 | - | none | |
| F-013 | Lesson in its own window | The dock moves into a separate window (pop-out) and comes back with one click; a half-written answer moves with it. | M/windows.ts:77-115; R/views/study/LessonDock.tsx:325; R/views/study/LessonWindow.tsx:48 | windows.json; main popout state | u:windows (7); flow:674-728 | The dock button closes the window it lives in (flow:721). |
| F-014 | Panel in its own window | The panel pops out, and the main window's toggle brings it back. | R/views/Workspace.tsx:818-826, 689-694 | windows.json | flow:686-735 | \`panel-dock\` (put back from inside the panel window) is untested. |
| F-015 | Popout follow, restore, close | Popouts show the main window's class and close with it. They reopen at saved bounds unless those are off every screen (80 px margin). | M/windows.ts:92-130, 157-161; M/index.ts:285-289 | windows.json | u:windows "follows the class…", "reopens a window where it was left…", "remembers both places…" | Bounds are saved on close; when both windows close together, both places are kept. |
| F-016 | Cross-window messages | Typed \`WindowMessage\`s (command, quote, reveal-lesson, open source/tab, settings) go to every window and are trimmed to known fields. A main window that is elsewhere switches class first. | M/windows.ts:49-75; R/lib/windows.ts:35-66; R/App.tsx:68-76; R/state/app.tsx:116-130 | - | u:windows "passes on only messages it understands…"; flow:681, 691, 702 | A message held for another class (\`holdForClass\`). |
| F-017 | Popout error recovery | A popout whose class fails to load attaches back. Each popout and lesson has its own ErrorBoundary. | R/Popout.tsx:25, 37; R/views/study/LessonWindow.tsx:53 | - | none | |
| F-018 | Window drag regions | Headers drag the window; the sidebar-show button must come after every drag area in the DOM. | R/App.tsx:165-180 | - | flow:1101-1110 | Real clicks (not synthetic ones) would drag instead. |

### B. Data, security, harnesses

| ID | Feature | Behaviour | Source | State | Test today | Edge cases to keep |
|---|---|---|---|---|---|---|
| F-020 | Class folders | Each class is a /teach folder: \`class.json\`, \`state/*.json\` (17 keys), \`sources/<sid>/{doc.json,content.md,original.*}\`. Writes are atomic; a corrupt file is set aside and mint starts afresh. | M/store/classRepo.ts:48-79, 112-160; M/store/fsutil.ts | class folder | u:fsutil (6); u:core-services "writes a /teach-style workspace folder" | On Windows, waits out briefly locked files. A deleted class folder is never recreated (u:hardening "cannot bring a deleted class folder back"). |
| F-021 | /teach exports | MISSION, CURRICULUM, RESOURCES, GLOSSARY, CONTENTS (simple), COURSE (quick), learning-records/, notes/, reference/ are written on a timer. | M/store/exports.ts; M/services/kernel.ts:159-181 | class folder | u:core-services "writes a /teach-style workspace folder"; u:hardening quitting | Exports are cancelled when a class is removed (classes.ts:163). |
| F-022 | Encrypted API key | The Anthropic key is encrypted with safeStorage, held decrypted in a cache, and forgotten on change. If secure storage is unavailable, saving fails with a plain message. | M/store/settingsStore.ts:61-162; M/index.ts:53-65 | secrets.json | u:core-services "stores settings and encrypted secrets"; u:hardening 288, 322 | A locked keychain reads as "no key" and is not cached. Retired keys are dropped (u:core-logic "forgets the OpenAI key"). |
| F-023 | Settings store | Known keys only; overlapping updates apply in order; unknown themes and fonts sanitize to defaults. | M/store/settingsStore.ts:46-58, 166-190 | settings.json | u:core-logic "settings store" (3), "settings store themes"; u:hardening "settings store under concurrent use" | |
| F-024 | Safe network fetch | http(s) only, private and loopback IPs blocked on every hop, at most 5 redirects, 25 MB cap while streaming, 20 s timeout. | M/sources/net.ts:5-60 | - | u:sources-net (13) | DNS answers are re-checked. |
| F-025 | Sandboxes | Diagrams and learner code run in opaque-origin iframes on \`mint-sandbox:\` with a strict CSP and no network. Path traversal is rejected. | M/diagramProtocol.ts; resources/diagram-sandbox/*; R/components/DiagramFrame.tsx:149 | - | u:diagramProtocol (8); u:diagramSandboxPath (5) | Oversized messages are rejected. |
| F-026 | Browser tab isolation | The \`<webview>\` uses its own persistent partition, no preload, no permissions, popups open in the same tab, http(s) only. | M/index.ts:187-197, 225-242; R/views/BrowserPanel.tsx:94-99 | partition \`persist:mint-browser\` | none | |
| F-027 | IPC contract | Every handler validates its arguments. Errors prefixed \`mint:\` reach the learner; anything else shows "Something went wrong". | S/api.ts:199-230; M/app.ts:76-259 | - | u:hardening "rejects input of the wrong shape…"; u:windows "refuses parts and classes…" | |
| F-028 | Claude harness | Agent SDK with a tool allowlist, file reads confined to the class folder, web search only on trusted domains; the user's own Claude settings are not loaded. | M/agents/claude.ts | - | live: u:live-harness (6), u:modes.live (2); u:modes "appends a tool-disabled policy…" | No non-live runtime test of the hook. |
| F-029 | Codex harness | app-server JSON-RPC, ephemeral read-only threads, approvals declined, abort, timeouts, restart after a crash, a .cmd shim on Windows. | M/agents/codex/* | - | u:codex (18), u:codex-jsonrpc (15); live: u:codex.live (5) | Missing binary is "unavailable"; logged out is "auth". |
| F-030 | Demo harness | Offline scripted answers for every job; this is what the tests run on. | M/agents/demo.ts; M/jobs/demo.ts | - | all e2e; most unit | Every state-changing job needs a demo answer (CLAUDE.md). |
| F-031 | Model output guarded | Every job has a zod schema, and code checks the result again (curriculum repair, quiz/exercise clipping, diagram clamping). | M/jobs/schemas.ts; M/learning/curriculum.ts; M/services/chat.ts:440-470 | - | u:core-logic "curriculum validation", "structured-output schemas", "diagram sanitizing"; u:modes "checked by code" | |
| F-032 | Test hooks | MINT_E2E, _SHOW, _EXECUTABLE, _FIXTURES (URL→file map), _PICK, MINT_SHOTS, MINT_UPDATE_FEED/_APPLICATIONS. | CONTRIBUTING.md:71-85; M/index.ts:20, 292-296, 314 | - | harness.ts | A port needs equivalents to stay testable. |

### C. Settings

| ID | Feature | Behaviour | Source | State | Test today | Edge cases to keep |
|---|---|---|---|---|---|---|
| F-040 | Harness choice | Radio cards for Claude, Codex and Demo; default Claude. | R/views/SettingsView.tsx:186-200 | settings.json:provider | flow:96, 1130 | |
| F-041 | Test connection | Runs a check and shows ✓ or ✕ with a message, for the provider shown only. | SettingsView.tsx:201-210; M/app.ts:90 | - | flow:96 (Demo) | Spinner while testing; the button is disabled meanwhile. |
| F-042 | Anthropic key field | Password field with a "saved" placeholder, Save and Remove; toast "Key saved securely." | SettingsView.tsx:212-245 | secrets.json | none (UI) | Empty input keeps Save disabled. |
| F-043 | Model select (Settings) | Per-harness list from the harness, refresh, custom id (saved on blur), "harness default". | R/components/ModelPicker.tsx:204-261 | settings.json:claudeModel/codexModel | u:core-services "lists models per harness…"; UI none | List error shows "Could not list models: …". |
| F-044 | Tutor style | Teach (full explanation) or Coach (help ladder); default Teach. | SettingsView.tsx:255-269 | settings.json:tutorStyle | flow:1120-1131 | Coach only applies in course mode (threads.ts:127-129). |
| F-045 | 14 palettes and System | System, plus 7 light (Light, Paper, Sepia, Mint, Slate, Rose, Solarized) and 7 dark (Dark, Midnight, Espresso, Nord, Forest, Dusk, Rosé Pine); default Light. | S/appearance.ts:66-684; SettingsView.tsx:285-316 | settings.json:theme; ls:mint.theme, mint.themePref, mint.palette | flow:124-163 (all 14 present; 7 applied); u:core-logic "appearance registry" (4 incl. WCAG AA in every palette) | A bare legacy polarity reads as System (u:core-logic). |
| F-046 | System status | "Follows your system (currently Dark)" shows only while System is chosen. | SettingsView.tsx:306-309 | - | flow:131-137 | Any concrete palette pins nativeTheme. |
| F-047 | Reading fonts | Geist, Inter, Atkinson, Newsreader, Literata, System. | S/appearance.ts:713-720 | settings.json:font; ls:mint.font | flow:138 (Newsreader only); u:core-logic 325 | Bundled variable fonts. |
| F-048 | Code fonts | Geist Mono, JetBrains Mono, Fira Code, System. | S/appearance.ts:722-727 | settings.json:monoFont; ls:mint.monoFont | flow:138 (JetBrains only) | |
| F-049 | Text size | Small 0.92, Default 1, Large 1.12, Extra large 1.24. | S/appearance.ts:729-734 | settings.json:fontSize; ls:mint.fontSize | flow:138 (lg only) | |
| F-050 | Appearance sample and reset | A live sample of prose and code; Reset is disabled at defaults. | SettingsView.tsx:271-284, 380-387 | settings.json | flow:124, 138, 202 | |
| F-051 | Quick theme popover | The sidebar foot opens light and dark palettes plus System. It stays open to compare, its foot opens Appearance in Settings, Escape closes only the popover, and moving focus away closes it. | R/components/ThemePopover.tsx:20-110 | settings.json:theme | flow:238-279, 702 | \`quick-theme-system\` itself is untested. |
| F-052 | Default trusted domains | A folded list of chips with remove buttons. Add normalizes the input; invalid or duplicate entries show an alert. New classes copy the list. | SettingsView.tsx:390-437; M/store/settingsStore.ts:13; S/links.ts | settings.json:trustedDomains; class.json | flow:106-123 (add errors only); u:core-logic "trusted domain input" | Removing a chip is untested. |
| F-053 | Where lessons show | Over the chat (dock) or in a Study tab. | SettingsView.tsx:439-466 | settings.json:lessonView | flow:1075-1095 | Study tab is course only. |
| F-054 | Study depth | Quick / Standard / Thorough (default), with a hint that spells out the steps. | SettingsView.tsx:467-486; S/depth.ts:11-43 | settings.json:studyDepth | flow:522-537; u:core-services "gives lessons fewer checks…" | An open lesson changes at once and keeps steps already opened. |
| F-055 | Data folder | Shows the path and opens it in Finder or Explorer. | SettingsView.tsx:487-496; M/app.ts openDataDir | - | none | |
| F-056 | Shortcuts list | Grouped list, written in each platform's key notation. | SettingsView.tsx:499-514; R/lib/shortcuts.ts:88-140 | - | flow:218-222 | |
| F-057 | Updates card | Version, status text for all 8 states, Check / Download and install / Restart to update, What's new notes, progress bar. | SettingsView.tsx:523-610 | - | flow:102-105 (disabled state only) | |
| F-058 | Leaving Settings | Escape (not while typing) or Back (shown only while the sidebar is hidden) returns to the previous route. | R/App.tsx:33-40, 60-63, 100; SettingsView.tsx:172-177 | - | flow:210-217, 259-268, 938-941 | Escape inside a popover is consumed first. |
| F-059 | Radio-group keys | Arrows move and select, Home/End jump; only the checked radio is in the tab order. | SettingsView.tsx:15-54 | - | none | Disabled radios are skipped. |
| F-060 | Settings deep links | Opens scrolled to Appearance or Shortcuts. | SettingsView.tsx:73-84; R/state/app.tsx:11 | - | flow:250 (Appearance) | ⌘/ to Shortcuts is untested. |

### D. Sidebar, classes, global UI

| ID | Feature | Behaviour | Source | State | Test today | Edge cases to keep |
|---|---|---|---|---|---|---|
| F-070 | Class list | Newest created first, never reshuffled. Mode icon, busy spinner, reviews-due count. | R/components/Sidebar.tsx:55-118; R/state/app.tsx:64-73 | class.json | flow:224 onward | The reviews-due badge is untested. |
| F-071 | Chat list | The active class's general chats, newest activity first, with relative time; "No chats yet" when empty. | Sidebar.tsx:36, 87-113 | state/threads.json | flow:280, 1057 | |
| F-072 | Sidebar hide/show | Button or ⌘B (not inside rich text); persisted; the show button carries an update dot. | R/App.tsx:27-29, 47-51, 170-180 | ls:mint.sidebar | flow:210, 1096-1118 | |
| F-073 | New class menu | Five kinds: course from folder, class from links, course without materials, simple class, quick course. Escape returns focus to +. | Sidebar.tsx:140-189; R/lib/newClass.tsx:11-73 | class.json | flow:1030, 1143-1150, 1152, 1208, 1276 | |
| F-074 | Open folder | Native picker for files and folders with readable-type filters. | Sidebar.tsx:49; M/index.ts:313-323 | - | flow:224 (via MINT_E2E_PICK) | A cancelled dialog returns []. |
| F-075 | Welcome screen | Shown when there are no classes: five start buttons; blank while classes load. | R/App.tsx:118-163 | - | flow:96 (open folder), 1152 (links) | welcome-new-class, -simple, -quick are untested. |
| F-076 | Reopen last class | Launch opens the last class shown. | R/App.tsx:81-88; R/state/app.tsx:36, 132-135 | ls:mint.lastClass | flow reloads (implicit) | Falls back to the first class. |
| F-077 | Delete class | From the sidebar row or the class menu, after a confirm. Drafts, reading positions, quick-course position and browser page go with it, and the next class opens. | R/lib/deleteClass.ts:14-34; Sidebar.tsx:83; Workspace.tsx:1333-1340 | class folder; ls cleanup | flow:1057-1073, 1199-1206; u:core-services "removes sources and classes cleanly" | The confirm-cancel branch is untested (flow:94 auto-accepts). |
| F-078 | Delete chat | Confirm; clears its draft; an open chat falls back to a new one. | Sidebar.tsx:95-108 | threads.json; ls:mint.draft.* | flow:1057-1066 | |
| F-079 | New chat button | One per class row. | Sidebar.tsx:74-82 | - | flow:553 | |
| F-080 | Rename class | Class menu → "Class name" field, submitted on Enter. | R/views/Workspace.tsx:1295-1309, 752 | class.json:title | **none** | Blank or unchanged names are ignored. |
| F-081 | Change mode | Class menu: Course ↔ Simple; a quick course offers no mode. | Workspace.tsx:1310-1332; M/services/classes.ts:139-160 | class.json:mode | flow:1264-1275, 1315-1319; u:modes "can become a course and go back" | |
| F-082 | Class gone or failing | A class deleted elsewhere falls back to the next. A load error shows Retry. | R/App.tsx:90-93, 106-112 | - | none | |
| F-083 | Activity line | Shows background jobs ("Planning your curriculum…"). | R/components/Activity.tsx | - | none | |
| F-084 | Toasts | Info stays 4 s, errors 9 s, at most 3 kept, dismissable, \`aria-live\`. Background import notices arrive as error toasts. | R/state/app.tsx:55-62, 93-95; R/components/Toasts.tsx | - | flow:1183 (toast-error); u:setup "validates input and reports background import failures as notices" | |
| F-085 | Error boundaries | Each class, popout and lesson has its own; "Something went wrong in …". | R/components/ErrorBoundary.tsx; R/App.tsx:103 | - | none | Console errors fail e2e, so crashes would surface there. |

### E. Class creation and materials

| ID | Feature | Behaviour | Source | State | Test today | Edge cases to keep |
|---|---|---|---|---|---|---|
| F-090 | Course from a folder | The class opens at once and imports in the background. Folder walk: natural order, skips hidden and build dirs, depth 4, 60 files, 100 MB per file; pdf/md/markdown/txt/html/htm/docx. | M/services/setup.ts:44-91; M/sources/expand.ts:4-34; M/sources/index.ts:21-55 | sources/ | flow:224; u:setup "folder expansion", "creates the class at once…"; u:hardening "folder expansion at the file limit" | The intake waits for the import (u:hardening "holds the intake…"). |
| F-091 | Course without materials | The intake runs, then trusted sources are proposed in the chat. | M/services/setup.ts:55-61; R/components/Proposals.tsx | state/proposals.json | flow:1030-1044; u:setup "without materials it names the class…" | |
| F-092 | Class from links | Dialog accepts links in any shape (max 25), course or simple mode. Enter adds, Shift+Enter breaks a line, Escape closes before anything behind it. | R/components/LinksDialog.tsx; S/links.ts:2 | sources/ | flow:1152-1172; u:links "starts a class from links alone…" | links-close and links-mode toggle are untested. |
| F-093 | Simple class / quick course creation | Simple picks files; quick asks for a description. | R/lib/newClass.tsx:22-73 | class.json:mode | flow:1208, 1276 | |
| F-094 | Class naming | Name comes from the folder, then the first link's title, then the goal; otherwise unnamed. | M/services/setup.ts:53-54, 93-100 | class.json:title | flow:1171; u:links 211 | |
| F-095 | Add materials (UI entry points) | Sources bar + and link buttons, empty-state buttons, and the composer menu (Add materials… / Add links…). | Workspace.tsx:936-941, 1232-1259; R/views/chat/Composer.tsx:260-283; R/views/ContentsPanel.tsx:50-53 | sources/ | flow:1183-1197 (links only) | add-files, reader-add, action-add-materials and contents-add are untested. |
| F-096 | Drag and drop | Files, folders or a browser link dropped on the reader are imported. Drags that start in the reader are ignored. | Workspace.tsx:956-980; src/preload/index.ts (pathForFile) | sources/ | **none** | Drop zone highlight; uri-list links. |
| F-097 | Links typed into the chat box | Offered as material ("Add" or "Do not add"); the box keeps the question. | Composer.tsx:65-75, 188-200 | sources/ | flow:1174-1182 | composer-skip-links is untested. Not offered in quick mode. |
| F-098 | Duplicate link guard | "\"X\" is already in this class." | M/services/sources.ts:83-93 | - | flow:1183-1190; u:links "adds several links at once…" | YouTube is matched by videoId. |
| F-099 | Shared-link resolution | Google Doc → docx, Slides → pdf, Sheets → csv (keeps gid), Drive file → download, arXiv abs → pdf, GitHub blob → raw, gist → raw, Dropbox → dl=1. Private Google or Dropbox files get a how-to-share message. | M/sources/links.ts:18-98 | - | u:links (shared links, 6 tests) | |
| F-100 | YouTube videos and playlists | Transcript in 60-90 s sections, mobile caption fallback, captions only from youtube.com, timeouts. A playlist imports up to 30 videos with a notice when cut. | M/sources/youtube.ts:9-53, 300-367; M/services/sources.ts:94-107 | sources/ | u:sources-youtube (9), u:youtube-captions (8), u:links "playlists" | No transcript gives a placeholder source. |
| F-101 | Paste a transcript | For a video with no transcript; accepts timestamped or untimed text up to 2 M chars. | R/views/study/Reader.tsx:250-262; M/services/sources.ts:166-180 | sources/<sid> | u:sources-youtube "transcriptFromText"; UI none | Only a video's text may be replaced. |
| F-102 | File importers | PDF: one section per page, de-hyphenation, password and no-text errors. HTML via Readability. Markdown: headings, front matter, setext. Plain text. DOCX headings. | M/sources/*.ts | sources/<sid> | u:sources (27), u:sources-index (7) | **A PDF with no text layer is rejected** (pdf.ts:117). |
| F-103 | Add the page the Browser shows | Reads the rendered HTML (signed in, after scripts). Videos, documents and empty pages fall back to the address. | R/views/BrowserPanel.tsx:236-251; M/services/sources.ts:111-133 | sources/ | u:links "adds the page the Browser tab shows…"; UI none | 6 M char cap. |
| F-104 | Remove a source | Bin in the Sources bar, after a confirm; proposals pointing at it become rejected. | Workspace.tsx:942-954; M/services/sources.ts:156-161 | sources/, proposals.json | u:core-services "removes sources and classes cleanly"; UI none | |
| F-105 | Trusted-source proposals | Find with an optional focus, checkboxes, Import N, Preview (opens externally), Dismiss the rest. A new domain shows a warning and is added to the class list on approval; failed imports can be approved again. | R/components/Proposals.tsx:16-128; M/services/sources.ts:185-267 | proposals.json; class.json:trustedDomains | flow:1030-1043 (approve one); u:core-services "imports approved trusted sources only from allowlisted domains"; u:hardening "an import cut off by quitting" | find-trusted, Preview and Dismiss are untested in the UI. |
| F-106 | Gap badge | A topic with no sources shows "Find sources" while independence is at level 1 or below, and a research hint from level 2. | R/views/LessonsPanel.tsx:254-282 | proposals.json | none | |

### F. Main chat and widgets

| ID | Feature | Behaviour | Source | State | Test today | Edge cases to keep |
|---|---|---|---|---|---|---|
| F-110 | New-chat hero | Centred prompt; placeholder and chips depend on mode and stage (intake chips, tool chips, first contents items, quick examples). | R/views/chat/ChatView.tsx:277-293, 310-320, 336-400, 492-495 | - | flow:224, 1222 (hero-chip), 1276 | |
| F-111 | Composer basics | Enter sends, Shift+Enter breaks a line, the box grows with the text; Send is disabled when empty. | Composer.tsx:99-107, 246-252, 309 | - | flow \`say()\` (flow:86) | IME Enter is ignored. |
| F-112 | Stop a reply | Stop button or Escape cancels; text already written is kept, marked "_Stopped._". | Composer.tsx:233-237, 305; M/services/threads.ts:23-50; M/services/chat.ts:164-170 | threads.json | u:stop (2); u:core-services "stops a reply mid-stream…"; **UI none** | Stopping /plan only stops waiting for it. |
| F-113 | Streaming reply | Shows the job label until text arrives, then streams. | ChatView.tsx:114-157, 432-441 | - | implicit in flow | A call that outlives its view must not steer the app (ChatView.tsx:67). |
| F-114 | Failed reply → retry | A failed reply offers Retry, which puts the message back in the box. | ChatView.tsx:266-276, 548, 584 | - | **none** | |
| F-115 | Chat drafts and recall | Unsent text is kept per chat across reloads; ↑ in an empty box brings back the last message. | R/lib/drafts.ts; ChatView.tsx:87-112; Composer.tsx:241-245 | ls:mint.draft.<class>.<thread\|new> | flow:307-321 | A draft moves along when a new chat becomes real. |
| F-116 | Copy reply | Plain text; citation chips become "(Source, section)" and other chips are dropped. | ChatView.tsx:528-570 | - | flow:301-306 | |
| F-117 | Copy code block | A Copy button on each fenced block. | R/lib/markdown.ts:67-68, 108; RichText.tsx:19-30 | - | u:markdown-render "gives each code block a copy button…"; UI none | |
| F-118 | Jump to latest | A pill appears when scrolled up; new text sticks to the bottom otherwise. | ChatView.tsx:249-255, 410-416, 446-450 | - | flow:406-411 | |
| F-119 | Reply selection toolbar | Selecting text in a reply offers Chat (quote) or Side chat; the toolbar follows scrolling. | ChatView.tsx:221-247, 455-477 | - | flow:307 (Side chat) | quote-in-chat is untested. |
| F-120 | Quote into the main chat | The quote shows as a removable composer chip; the message carries the quote and its source. | Composer.tsx:176-186; ChatView.tsx:159-178; S/quote.ts | threads.json | flow:482-503, 691-700, 1304-1310; u:quote (4) | A slash tool sent with a quote takes the passage as its focus. |
| F-121 | Slash tools | /lesson [topic], /quiz [focus], /code [focus] [python\|js], /diagram <what>, /plan [change]. Menu with ↑/↓, Tab/Enter completes, Escape hides. Lesson and plan appear only in a course. | Composer.tsx:10-26, 135-176, 217-237; M/services/chat.ts:136-212 | threads.json | flow:339-352, 943-948, 1227-1231; u:setup "runs tools as widgets…" | Simple and quick refuse lesson and plan with a message (chat.ts:147-152). |
| F-122 | "/" from anywhere | Focuses the prompt box and opens the tools list unless you are typing somewhere. | Composer.tsx:85-97 | - | flow:269-279, 943-948 | |
| F-123 | Actions menu | Add materials, Add links, Start the next lesson, Quiz me, Code exercise, Diagram…. | Composer.tsx:255-300 | - | flow:339 (code), 1192, 1227-1237 | Diagram and Add materials are untested. |
| F-124 | Tool call chip | A sent slash command shows as a chip, not as a message. | ChatView.tsx:497-509 | - | none | |
| F-125 | Intake questions | 2-4 cards (goal, background, time, style). Number keys pick, ←/→ move, "Other" free text, Skip, Submit; single choice advances by itself. Typing a message instead answers the open questions. | R/views/chat/QuestionsWidget.tsx:15-169; M/services/chat.ts:263-390 | diagnostic.json; class.json:intake | flow:280-295; u:setup "answers the first message with…", "typing instead of picking…" | Empty answers are never sent. questions-next and Enter-to-submit are untested. |
| F-126 | Plan widget | Milestones with status dots and "N/M done", plus Start the next lesson. | R/views/chat/Widget.tsx:124-161 | - | flow:294 (visible) | plan-start is untested. |
| F-127 | Quiz | Answer every question, then see the score, right/wrong and explanations; KaTeX in options. | R/views/chat/QuizWidget.tsx; M/services/chat.ts:109-117, 440-470 | threads.json widget | flow:339-352 | A quiz can be answered only once. |
| F-128 | Code exercise | JS or Python (local Pyodide) tests run offline; 5 s per run, 400 output lines. Hint, Reset to starter, Submit → the tutor reviews; unsent code is kept. | R/views/chat/CodeWidget.tsx; R/lib/codeRunner.ts; resources/diagram-sandbox/runner.js | ls:mint.code.<msg>; threads.json | flow:353-405; u:diagramProtocol "code runner" | Messages for infinite loops, a runner that does not respond, and Pyodide load timeouts. code-reset is untested. |
| F-129 | Larger code editor | Opens over the app (⌘⇧E). Escape or a click beside it puts it back; the same CodeMirror instance keeps caret and undo. | R/components/Expandable.tsx:76-104; CodeWidget.tsx:68-75 | - | flow:361-405, 750-772 | Escape is left to CodeMirror while an autocomplete or panel is open. |
| F-130 | Diagrams | p5 or three.js sketch with labelled sliders; clicking a part opens a side chat. Up to 2 automatic repairs; tutor directives highlight parts and set sliders. | R/views/chat/DiagramWidget.tsx; R/components/DiagramFrame.tsx; S/diagramProtocol.ts | explorables.json | flow:387-405; u:diagramGeometry (18); u:core-services "builds, repairs (bounded) and keeps diagrams"; live | |
| F-131 | Tutor offer chips | "▸ Quiz me / Code exercise / Draw it" inside replies run that tool. | R/lib/markdown.ts:121-126 | - | u:core-logic "tutor offers"; UI none | |
| F-132 | Citations | A chip jumps to the exact quote or page, flashes it, and seeks a video. | markdown.ts:127-133; R/views/study/Reader.tsx:94-141; PdfView.tsx:241-285 | - | flow:466-469 | A jump is honoured once per request. |
| F-133 | Lesson and course pointers | The chat keeps a card pointing at the open lesson or the quick course. | Widget.tsx:59-100 | - | flow:516, 1286, 1311 | open-lesson is untested. |
| F-134 | Help ladder (Coach) | Rungs: pointer → guiding question → hint → full explanation. More help climbs one rung; the start rung follows independence. Course mode only. | M/services/threads.ts:120-147; ChatView.tsx:259-260, 571; ThreadView.tsx:224 | threads.json:rung; helpEvents.json | flow:1120-1131; u:core-services "answers Ask threads on the help ladder…"; u:core-logic independence | Not at rung 4. Each new question starts again at the default rung. |
| F-135 | Model picker pill | In the composer: provider and model menu, refresh, custom id, "Switch harness in Settings…"; Demo says it has no models. | ModelPicker.tsx:76-202 | settings.json | flow:230-237 (Demo only) | model-option and model-custom are untested. |
| F-136 | Tutors see the study box | Chat and side-chat tutors receive the open lesson's unsent answer. | ChatView.tsx:172-175; R/views/study/drafts.ts:59-110 | ls:mint.checkDrafts | flow:553-561; u:teach "lets the tutor in a lesson chat see the study box…"; u:check-drafts | |
| F-137 | Rich text renderer | Markdown, KaTeX, coloured code in 19 languages, \`\`\`array grids; sanitized (no model class/id/style). | R/components/RichText.tsx; R/lib/markdown.ts:70-150; R/lib/codeLanguages.ts | - | u:markdown (7), u:markdown-render (6), u:answer "code languages"; flow:538, 1296 | Streaming fences are left alone; "$5" is not treated as math. |

### G. Side chats, reader, annotations

| ID | Feature | Behaviour | Source | State | Test today | Edge cases to keep |
|---|---|---|---|---|---|---|
| F-140 | Side chat popover | Non-modal and draggable. Expand to large and back; minimize (or Escape) keeps it as a sticky; delete; save to notes; back to the parent thread. A follow-up on a follow-up stays in that thread. | R/views/study/Popovers.tsx:12-205; ThreadView.tsx; M/services/threads.ts:53-89 | threads.json:pinned | flow:307-337, 434-470 | popover-save-note and delete are untested. |
| F-141 | Sources tab | Source chips with Page/Text toggle for PDFs; non-PDFs show text. | Workspace.tsx:882-911 | - | flow:412, 482 | view-page is untested. |
| F-142 | PDF page view | Lazy pages; dark pages (follows the theme until set by hand); page box with type-a-number; zoom steps 50-300% and fit width; ⌘/Ctrl scroll or pinch; far bitmaps are freed. | R/views/study/PdfView.tsx:38-512; Workspace.tsx:364-380 | ls:mint.pdfPages | flow:412-444 | The text layer stays aligned while zooming. |
| F-143 | Reading position | Each source reopens where it was left, per view (200 kept). | R/views/study/position.ts; Reader.tsx:83-92; PdfView.tsx:241-270 | ls:mint.readingPositions | **none** | A pending citation jump wins over the saved place. |
| F-144 | Selection toolbar | Chat, Side chat, Note, Highlight, Diagram, Term, Search. Placed above the selection (below if no room); goes away on scroll. | Popovers.tsx:399-446; Workspace.tsx:1150-1193 | - | flow:434-508 | sel-diagram is untested. |
| F-145 | Highlights | CSS Highlight API on PDF pages; marks in text view. | PdfView.tsx:199-230; Reader.tsx:58-81 | annotations.json | flow:472-473; u:hardening "stores an annotation only on real blocks…" | |
| F-146 | Sticky notes on passages | Write, ⌘Enter saves, Escape closes, delete. | Popovers.tsx:225-290; Workspace.tsx:1159-1171 | annotations.json | flow:474-479 (click save) | Note delete and ⌘Enter are untested. |
| F-147 | Show/hide stickies | Toggles pins and their underlines. | Workspace.tsx:924-935 | - | none | |
| F-148 | Glossary term from a selection | The learner defines the term; the tutor checks it against the sources. | Popovers.tsx:300-370; M/services/notebook.ts | glossary.json | flow:497-502; u:core-services "checks learner-written glossary terms…" | A short selection becomes the term name. |
| F-149 | Glossary list | Folded list in the Lessons tab with a "where you met it" chip. | LessonsPanel.tsx:222-252 | glossary.json | none | |
| F-150 | Video reader | nocookie embed with cue-time ▶ buttons that seek. | Reader.tsx:238-277 | - | none | |
| F-151 | Open original | External link to the source URL. | Reader.tsx:222-234 | - | none | |
| F-152 | Search the web from a selection | Opens the Browser tab on a Google search, always a search even for strings that look like addresses. | Workspace.tsx:1187-1192; BrowserPanel.tsx:173-180 | - | flow:504-508 | |

### H. Panel and layout

| ID | Feature | Behaviour | Source | State | Test today | Edge cases to keep |
|---|---|---|---|---|---|---|
| F-160 | Panel tabs | Sources, Lessons (Contents or Course by mode), Study (tab mode only), Browser, Notes. | Workspace.tsx:63-93, 790-810 | ls:mint.panel | flow throughout | Sources, Browser, Study, Course and Notes stay mounted (Workspace.tsx:880, 1030, 1069, 1094). |
| F-161 | Split panel | A second tab side by side or stacked. The divider moves with arrows along its axis (5%); Home evens it. Picking the split's tab swaps the halves. | Workspace.tsx:177-216, 343-353, 828-875 | ls:mint.split | flow:879-917 | A narrow panel widens when a split opens. |
| F-162 | Swap sides | The chat and panel swap places. | Workspace.tsx:181-183, 735 | ls:mint.swapped | flow:919-926 | |
| F-163 | Toggle panel | ⌘\\ or a button; a panel in its own window comes back instead. | Workspace.tsx:689-715, 741 | ls:mint.panel | flow:919-937 | |
| F-164 | Panel width | Drag, double-click reset, arrows 24 px, Home; clamped to 340 / 420 min. | Workspace.tsx:95-106, 182-198, 300-341 | ls:mint.panelWidth | flow:949-992 | The reported range stays valid on small windows. |
| F-165 | Small windows | The panel gives way to the chat, the PDF refits, and the answer and chat boxes use width rather than height. | styles.css; Workspace.tsx:197-198 | - | flow:632-643, 793 | |
| F-166 | Shell never scrolls | Only panes scroll. | styles.css | - | flow:46-60 \`expectShellInPlace\` | |

### I. Browser tab

| ID | Feature | Behaviour | Source | State | Test today | Edge cases to keep |
|---|---|---|---|---|---|---|
| F-170 | Browser | Back, Forward, Reload/Stop. The address takes a URL, a bare domain, or a Google search; Escape restores it. Open in the system browser; Add to class (disabled on Google pages). Each class reopens its last page. | R/views/BrowserPanel.tsx:7-256 | ls:mint.browser.pages | flow:504-508 (search address only) | Webview methods throw before dom-ready (BrowserPanel.tsx:79-80, 162-171). |

### J. Lessons (course mode)

| ID | Feature | Behaviour | Source | State | Test today | Edge cases to keep |
|---|---|---|---|---|---|---|
| F-180 | Lessons tab plan | Milestones with mastered counts, status dots (progress ring), independence badge with its reason, reviews due, the next topic scrolled into view. Buttons: Start / Continue / Resume / Review; locked rows show prerequisites; "review in N days". | LessonsPanel.tsx:21-220 | curriculum.json; progress.json | flow:510-515, 831-833 | start-review is untested. |
| F-181 | Revise the plan | "Change the plan…" input with Apply or Refresh. | LessonsPanel.tsx:59-70, 196-213 | curriculum.json | u:setup (/plan), u:hardening "keeps the progress of a topic a re-plan dropped…"; UI none | Concurrent plans share one run (setup.ts:113-119). |
| F-182 | Remove a lesson | Confirm (warns progress is lost); later revisions leave it out. | LessonsPanel.tsx:52-57; M/services/intake.ts:88-110 | curriculum.json; progress.json; sessions.json | flow:1045-1056; u:links "removes a lesson from the plan…", "drops a part of the plan left with no lessons…" | |
| F-183 | No plan yet | Plan curriculum button, or "Planning…" status. | LessonsPanel.tsx:72-93 | - | none | |
| F-184 | Legacy pending plan | Use it / Discard. | LessonsPanel.tsx:122-134 | curriculumProposals.json | none | Old data only. |
| F-185 | Lesson dock | Over whichever chat shows. Fold by button, ⌘L or double-click on the grip. Drag the bar to float anywhere (a drag is not a click). Drop near the top or press the pin to dock. Resize sides and height; dragging below the minimum folds it. Chat padding clears the dock. | R/views/study/LessonDock.tsx:12-390 | ls:mint.lessonDock.{folded,height,place,width,dockedWidth} | flow:510-672 | It never floats over the window-drag head (flow:595). |
| F-186 | Lesson steps | Brief → Read → Explain → Apply → Distinguish → Wrap (fewer at lighter depths). Step buttons and Next; End session after a confirm. | R/views/study/SessionPanel.tsx:38-131; M/services/sessions.ts:98-138, 232-241 | sessions.json | flow:540-830; u:core-services "runs the session loop to mastery…" | Wrap needs at least one attempt. Ending a lesson with no attempts deletes it. |
| F-187 | Brief | Today's win, why it matters, readings that open in the panel, questions; formulas render as in chat. | SessionPanel.tsx:134-178; sessions.ts:59-83 | sessions.json | flow:538-546 | Readings that point at unknown sources are dropped. |
| F-188 | Check answers | Text plus code blocks in 19 languages: a fence typed on its own line then Enter starts a block; the last language is remembered; blocks expand. A retry keeps the answer, and the judge sees earlier tries. Readings appear after the first try. ⌘Enter checks. 12 000 chars max. | R/views/study/Answer.tsx; SessionPanel.tsx:180-262; sessions.ts:140-180 | ls:mint.answerLanguage; sessions.json | flow:626-830; u:answer (6); u:code-checks; u:teach "judges a retry…", "asks for code…" | Empty answer shows a message. Explain hides readings until a first try. |
| F-189 | Check drafts | Per lesson and check, survive restarts (30 lessons kept); cleared on pass or when the lesson ends. | R/views/study/drafts.ts | ls:mint.checkDrafts | u:check-drafts (2); flow:553, 674, 719, 796 | Shared across windows via localStorage. |
| F-190 | Wrap-up | Summary, check pills, learning records and earned terms to accept, Finish session. | SessionPanel.tsx:270-352; sessions.ts:113-124, 183-230 | records.json; glossary.json; progress.json | flow:822-830 | Up to 4 records and 5 terms; known terms are skipped. |
| F-191 | Close and resume | Closing keeps the lesson in progress; Resume opens it over the chat you are in. A lesson that was dropped from the plan starts the next one instead. | Workspace.tsx:491-505; sessions.ts:243-264 | class.json:openLessonId | flow:617-625, 796-804 | |
| F-192 | Study tab mode | The open lesson shows in a tab, with pop-out, Dock instead, Resume, Start. | R/views/study/StudyTab.tsx; Workspace.tsx:1030-1050 | settings.json:lessonView | flow:1075-1095 (to-dock only) | study-popout, study-resume, study-start, study-elsewhere and study-bring-back are untested. |
| F-193 | Mastery and spaced review | A topic is mastered when its required checks pass. Reviews come at 1, 3, 7, 14, 30 and 60 days; a failed review resets the stage. | M/learning/engine.ts:22-119 | progress.json | u:core-logic "learning engine" (4) | A mastered topic stays mastered at a deeper setting. |
| F-194 | Independence | Levels 0-3 from the last 20 asks and 12 checks; at least 5 pieces of evidence first. Sets the default rung. | engine.ts:121-191 | independenceHistory.json | u:core-logic 155, 217 | |
| F-195 | Named lesson | "/lesson x" that matches nothing is an error, not the next lesson. | M/services/chat.ts:394-407 | - | u:hardening "a named lesson that matches nothing…" | |

### K. Simple and quick modes

| ID | Feature | Behaviour | Source | State | Test today | Edge cases to keep |
|---|---|---|---|---|---|---|
| F-200 | Contents list | Lists what the material contains in reading order. Each item has source chips and an explained dot. Explain opens a chat of its own once, and later opens that chat again. Refresh rewrites the list; empty and listing states. | R/views/ContentsPanel.tsx; M/services/contents.ts | contents.json; threads.json:itemId | flow:1199-1275; u:modes "a simple class" (8) | Chats survive a rewrite. Nothing to list once the material is gone. |
| F-201 | Quick course length | Auto, 5 min, 20 min, 1 h or 3 h; clamped to 3-240. | ChatView.tsx:366-390; S/mode.ts:18-26 | - | flow:1280-1281 (20 min) | Auto is untested. |
| F-202 | Quick course reader | Written part by part with streaming and pending states. TOC jumps, reading position per class, quote to chat. Stop, and "Write the rest" after a stop or failure. | R/views/QuickCoursePanel.tsx; M/services/quick.ts; M/learning/quick.ts | quickCourse.json; ls:mint.quickCourse.position | flow:1276-1313; u:modes "a quick class" (7) | Raw tool-call markup is rejected and retried. course-stop and course-resume are untested in the UI. |

### L. Notes

| ID | Feature | Behaviour | Source | State | Test today | Edge cases to keep |
|---|---|---|---|---|---|---|
| F-210 | Notes list | Rows with plain previews (formulas drawn) and search. The clear button or Escape clears first; focus returns to the box. | R/views/notes/NotesPanel.tsx:47-170 | notes.json | flow:858-878 | |
| F-211 | Note editor | TipTap. Title, Enter into the body, autosave with a status. Toolbar: undo/redo, H1-H3, bold, italic, underline, strike, highlight, inline code, sub/superscript, bullets, numbers, checklist, quote, code block, formula, divider, link, align left/centre/right, clear formatting. Confirm before leaving unsaved changes or deleting. | NotesPanel.tsx:172-446 | notes.json; notes/*.md | flow:836-857 (bold, checklist, typed formula, Saved) | Saves run one at a time; a blank new note is not kept. |
| F-212 | Formulas in notes | Type $…$ or $$…$$, click to edit the LaTeX. | R/views/notes/mathNode.tsx | notes.json | flow:846-850; u:markdown-render "markdownToNoteHtml" | note-math-input is untested. |
| F-213 | Links in notes | Paste and Enter; ⌘ or Ctrl click opens. | NotesPanel.tsx:195-200, 358-438 | notes.json | none | |
| F-214 | Side chat to note | "Save to your notes", once per side chat. | Popovers.tsx:142-150; notebook.ts:117 | notes.json | none (UI) | |

### M. Focus timer

| ID | Feature | Behaviour | Source | State | Test today | Edge cases to keep |
|---|---|---|---|---|---|---|
| F-220 | Focus pill and menu | Phase, clock, rounds. Start / Pause / Resume, Skip, Reset. Today's blocks and minutes. Steppers: focus 5-120 in steps of 5, short break 1-30, long break 5-60, long break after 2-8 blocks. | R/components/FocusTimer.tsx:86-243; S/focus.ts:21-66 | settings.json:focus; ls:mint.focus.state, mint.focus.today | flow:994-1028; u:focus (5) | Skip, autostart and sound toggles are untested. |
| F-221 | Block end | Toast; chime via WebAudio (primed on the Start click); a system Notification when the window is not focused. No chime or notice if the block ended more than 60 s ago. | FocusTimer.tsx:8-9, 49-84; R/lib/focusTimer.ts:88-105 | - | flow:1015-1024 (toast only) | Notifications may be unavailable. |
| F-222 | Persistence | The timer keeps running across views, reloads and restarts. | R/lib/focusTimer.ts:9-80 | ls:mint.focus.* | flow:1012-1014 | |

### N. Updates

| ID | Feature | Behaviour | Source | State | Test today | Edge cases to keep |
|---|---|---|---|---|---|---|
| F-230 | Background check and sidebar row | "Update mint" → "Downloading N%" → "Restart to update". | R/components/Sidebar.tsx:191-219; M/updater.ts:120-188 | - | none | Off in tests and in dev builds (index.ts:273). |
| F-231 | Download, verify, install | macOS: zip with SHA-512, codesign and version checks, then a bundle swap. It installs into /Applications or ~/Applications, asking for admin when needed. Windows installs a zip build in place; Linux uses the AppImage. Applied on quit too. | M/updater.ts:190-400 | staged bundle | none | A stalled download fails instead of hanging. |
| F-232 | What's new | GitHub HTML notes become plain text, capped at 2000 chars. | SettingsView.tsx:571-601; updater releaseNotes | - | u:updater (2) | |

### O. Keyboard shortcuts (one row each; defined in \`R/lib/shortcuts.ts:20-38\`)

| ID | Keys (mac / other) | Behaviour | Source | Test today | Edge cases to keep |
|---|---|---|---|---|---|
| F-240 | ⌘B / Ctrl+B | Toggle the sidebar. | R/App.tsx:47-51 | flow:1115-1118 | Inside rich text it means bold. |
| F-241 | ⌘N | New chat in the open (or last) class. | App.tsx:52-56 | flow:930 | |
| F-242 | ⌃Tab | Next chat. | Workspace.tsx:705-711 | flow:932 | Wraps around. |
| F-243 | ⌃⇧Tab | Previous chat. | Workspace.tsx:705-711 | **none** | |
| F-244 | ⌘\\ | Toggle the panel. | Workspace.tsx:701-704 | flow:934-936 | |
| F-245 | ⌘, | Settings. | App.tsx:57-59 | flow:938 | |
| F-246 | ⌘/ | Settings scrolled to Shortcuts. | App.tsx:57-59 | **none** | Matched by \`code\` for keyboard layouts. |
| F-247 | ⌘L | Fold or unfold the lesson. | LessonDock.tsx:331 | flow:569 | |
| F-248 | ⌘↵ | Run an exercise's tests. | R/components/CodeEditor.tsx:72, 112 | flow:372 | Overrides the CodeMirror default. |
| F-249 | ⌘⇧E | Open code in the larger editor, or put it back. | CodeWidget.tsx:68-75; Answer.tsx:222 | flow:385 | |
| F-250 | ⌘↵ | Check the answer (also from inside code). | SessionPanel.tsx:258 | flow:648, 807 | |
| F-251 | ⌘↵ | Save a sticky note. | Popovers.tsx:275 | **none** | |
| F-252 | ⌘B / ⌘I / ⌘U | Note formatting. | TipTap; NotesPanel.tsx:384-386 | **none** (toolbar click only) | |
| F-253 | ⌘Z / ⌘⇧Z | Undo and redo in notes. | NotesPanel.tsx:375-376 | **none** (CodeMirror undo is flow:381-384) | Windows redo is Ctrl+Y in CodeMirror (flow:382). |
| F-254 | Esc | Leave Settings, close a menu, keep a side chat as a sticky, stop a reply, close dialogs; layered so the innermost wins. | App.tsx:60; Popovers.tsx:128; Composer.tsx:233; LinksDialog.tsx:35-41; ThemePopover.tsx:23-27 | flow:259, 269, 322, 940, 1149, 1196 (stop-reply Esc untested) | Never during IME composition. |
| F-255 | / ↵ ⇧↵ ↑ | Chat keys: open tools, send, new line, recall the last message. | Composer.tsx:85-97, 217-252 | flow:307, 943 | Tool list ↑/↓ is untested. |
| F-256 | 1-9 ← → ↵ | Intake question keys. | QuestionsWidget.tsx:80-100 | flow:288 (number only) | |
| F-257 | Tab | Indent in code. | CodeEditor.tsx | **none** | |
| F-258 | ⌘ scroll / pinch | Zoom a PDF. | PdfView.tsx:162-195 | flow:438-441 | A mouse wheel step is damped. |
| F-259 | ⌘ click | Open a link in a note. | NotesPanel.tsx:195-200 | **none** | |
| F-260 | Arrows / Home / double-click | Splitter, split divider, dock sides. | Workspace.tsx:300-353; LessonDock.tsx:282-288 | flow:887-899, 949-992, 571, 671 | |
| F-261 | Arrows / Home / End in radio groups | Settings choices. | SettingsView.tsx:15-49 | **none** | |
| F-262 | F12 | DevTools (source builds only). | M/index.ts:170-177 | none | |

### P. Accessibility and states

| ID | Feature | Behaviour | Source | State | Test today | Edge cases to keep |
|---|---|---|---|---|---|---|
| F-270 | ARIA structure | 194 role/aria attributes: 8 radiogroups, 7 dialogs, 2 tablists, 4 separators (splitters), a toolbar, listbox/option (tools list), menu/menuitemradio (model), status and alert regions, aria-live toasts, aria-current/pressed/expanded/haspopup, labels on icon buttons. | rg over R/ (\`role=\|aria-\`) | - | Indirect only: flow uses getByRole for heading, dialog "Actions", button "Origin", "Less focus" | No axe or a11y scan. |
| F-271 | Focus management | Menus return focus to their opener; slash goes to the box; the new note title is focused; the code window takes the caret. | Sidebar.tsx:147-151; ModelPicker.tsx:94-98; FocusTimer.tsx:107-110; NotesPanel.tsx:191-200 | - | flow:269, 361-368, 863-870 | |
| F-272 | Focus-visible rings | Visible focus on controls, segments, tabs, splitters. | styles.css:224-235, 1026, 1518, 2513 | - | none | |
| F-273 | IME safety | Shortcuts and Enter ignore composition (isComposing, keyCode 229). | shortcuts.ts:67-75; many handlers | - | none | |
| F-274 | Reduced motion | **Not handled**: no \`prefers-reduced-motion\` in styles.css. | styles.css | - | none | A gap to decide on, not to copy. |
| F-275 | Empty states | No classes (welcome), no chats, no sources (per mode), no plan, no notes, nothing to list, quick course before writing. | App.tsx:118-163; Sidebar.tsx:111, 117; Workspace.tsx:1232-1259; LessonsPanel.tsx:72-93; QuickCoursePanel.tsx \`course-empty\` | - | flow:96, 1276 (course-empty) | |
| F-276 | Loading states | App and class spinners, "Asking Claude for its models…", "Preparing your brief…", import status in the empty reader, contents "listing", PDF loading. | App.tsx:113-120; ModelPicker.tsx:163-167; SessionPanel.tsx:137; Workspace.tsx:987 | - | implicit | |
| F-277 | Error states | Error boundaries, class Retry, failed reply Retry, update error text, code-run errors and timeouts, PDF errors (password, no text, not a PDF), import notices, test-connection ✕. | see F-085, F-082, F-114, F-057, F-128, F-102, F-084, F-041 | - | partial: u:sources, u:hardening; flow only for domain and duplicate-link errors | |
| F-278 | Offline behaviour | Demo runs fully offline. Code runs offline (bundled Pyodide). Network imports fail with plain messages and timeouts; the model list shows its error; YouTube calls are bounded. | M/sources/net.ts; resources/diagram-sandbox/pyodide; M/sources/youtube.ts:15-27 | - | u:sources-net, u:youtube-captions "calls are bounded"; e2e network is fixture-mapped | No e2e "network down" scenario. |

## 2. flow.spec.ts steps, in order

Both tests run on the Demo harness with a fresh data folder (\`harness.ts:18-58\`), auto-accept every \`confirm\` (flow:94, 1139), and fail on any console or page error (flow:1133, 1321).

| Step | Lines | What it does | Features proven |
|---|---|---|---|
| S-01 | 91-105 | Launch with the materials folder pick; Settings → Demo, Test connection; version and disabled update status | F-032, F-040, F-041, F-057, F-075 |
| S-02 | 106-123 | Appearance above domains; domain list folds; invalid and duplicate domains | F-052 |
| S-03 | 124-163 | All 14 palettes and System; System status; apply 7 palettes, font, mono, size, sample | F-045-F-050 |
| S-04 | 164-209 | Reload paints the saved palette from the start; reset to defaults | F-004, F-045, F-050 |
| S-05 | 210-223 | Back button when the sidebar is hidden; shortcuts list | F-058, F-072, F-056 |
| S-06 | 224-237 | Open a folder: class, hero, source tabs; model pill (Demo) | F-074, F-090, F-110, F-135 |
| S-07 | 238-279 | Quick theme popover; its foot opens Appearance; Escape layering; "/" closes it | F-051, F-060, F-254, F-122 |
| S-08 | 280-296 | Intake questions (number key, Other, Submit), then the plan widget | F-125, F-126 |
| S-09 | 297-306 | Teach-style reply; no More help; Copy reply | F-044, F-116, F-134 (negative) |
| S-10 | 307-338 | Draft survives reload; ↑ recall; side chat from a reply; expand and shrink | F-115, F-119, F-140 |
| S-11 | 339-405 | /quiz via the menu; code exercise via actions; run, larger editor, ⌘↵, Escape, undo/redo, ⌘⇧E, submit and review; diagram part opens a side chat | F-121, F-123, F-127, F-128, F-129, F-130, F-248, F-249 |
| S-12 | 406-411 | Jump to latest | F-118 |
| S-13 | 412-481 | PDF page view, dark pages, page box, zoom (buttons and Ctrl+wheel); side chat on a selection with citation flash; minimize to pin; highlight; sticky note | F-141, F-142, F-132, F-140, F-144, F-145, F-146, F-258 |
| S-14 | 482-503 | Quote a PDF passage into the main chat; text view; glossary term | F-120, F-148 |
| S-15 | 504-509 | Search the web from a selection | F-152, F-170 (address only) |
| S-16 | 510-537 | Start a lesson from Lessons; dock; reading opens; study depth changes the open lesson | F-180, F-185, F-186, F-054 |
| S-17 | 538-561 | Brief formulas; dock padding; new chat sees the lesson and the draft | F-137, F-187, F-136, F-189 |
| S-18 | 562-616 | Fold (button, ⌘L, double-click); drag to float; survives reload; re-dock by drop or pin | F-185, F-247 |
| S-19 | 617-655 | Close and Resume; retry keeps the answer; small window; readings after a try; ⌘↵ | F-191, F-188, F-165, F-250 |
| S-20 | 656-736 | Dock width; scrollbars; lesson popout with its draft; panel popout; reading and quote routing across windows; theme repaint across windows; dock back; panel back | F-013, F-014, F-015, F-016, F-163 |
| S-21 | 737-830 | Code in answers: add, language, expand, Done, fence + Enter, remove, last language remembered; kept off screen; ⌘↵; distinguish; wrap; finish | F-188, F-129, F-190, F-186 |
| S-22 | 831-834 | Milestone progress 1/3 | F-180 |
| S-23 | 835-878 | Notes: new, title Enter, bold, $math$, checklist, Saved; list preview; search and clear | F-210, F-211, F-212 |
| S-24 | 879-918 | Split: open, arrows/Home, sources in the split, stacked, swap halves, close | F-161, F-260 |
| S-25 | 919-927 | Swap sides; hide the panel | F-162, F-163 |
| S-26 | 928-948 | ⌘N, ⌃Tab, ⌘\\ ×2, ⌘, then Esc; "/" from the chat body | F-241, F-242, F-244, F-245, F-254, F-122 |
| S-27 | 949-993 | Splitter double-click reset, arrows, Home, range on a small window | F-164, F-260 |
| S-28 | 994-1029 | Focus timer: stepper, start, pause, reload keeps it, forced block end shows a toast and starts the break, today's count, reset | F-220, F-221 (toast only), F-222 |
| S-29 | 1030-1044 | Course without materials: hero, named from the goal, Skip intake, approve a proposal, plan | F-073, F-091, F-105, F-125 (skip) |
| S-30 | 1045-1056 | Remove a lesson | F-182 |
| S-31 | 1057-1074 | Delete a chat from the sidebar; delete a class from the class menu | F-078, F-077 |
| S-32 | 1075-1095 | Lessons in a Study tab; the dock sends it there and back | F-053, F-192 |
| S-33 | 1096-1119 | Sidebar fold, persisted; drag-region order; ⌘B | F-072, F-018, F-240 |
| S-34 | 1120-1133 | Coach style: More help on the ladder; back to Teach and Demo | F-044, F-134 |
| S-35 | 1136-1151 | Second test: new class menu lists Simple and Quick; Escape | F-073 |
| S-36 | 1152-1173 | Class from links via the menu: links pasted in a sentence, GitHub blob as a file, simple mode, named after the first link | F-092, F-099, F-094 |
| S-37 | 1174-1198 | Link in the chat box offered as material; add from Sources (duplicate shows an error toast); from the composer menu; Escape | F-097, F-098, F-095, F-084 |
| S-38 | 1199-1207 | Contents refresh; delete a class from its sidebar row; welcome returns | F-200, F-077, F-075 |
| S-39 | 1208-1238 | Simple class: no intake, Contents tab, no Study tab, hero chips; no /lesson in tools or actions | F-093, F-200, F-110, F-121 |
| S-40 | 1239-1263 | Explain items in their own chats once; the source chip opens the passage | F-200, F-132 |
| S-41 | 1264-1275 | Mode → Course and back | F-081 |
| S-42 | 1276-1300 | Quick course at 20 min: course card, title, 3 parts, done, code and KaTeX | F-201, F-202, F-133, F-137 |
| S-43 | 1301-1314 | TOC jump; quote a course passage to chat; card reopens the course | F-202, F-120, F-133 |
| S-44 | 1315-1321 | A quick course's menu has no mode; no console errors | F-081 |

## 3. Features with no automated test

UI-level means a unit test covers the logic but nothing drives the control.

- **No test at all:** F-001, F-002, F-003 (main window bounds not kept), F-005, F-007, F-008, F-009, F-010, F-012, F-017, F-026, F-055, F-059, F-071 (reviews badge), F-080 rename, F-082, F-083, F-085, F-096 drag and drop, F-106 gap badge, F-114 retry reply, F-124 tool chip, F-143 reading position, F-147 stickies toggle, F-149 glossary list, F-150 video reader, F-151 open original, F-183, F-184, F-213, F-214, F-230, F-231, F-243, F-246, F-251, F-252, F-253, F-257, F-259, F-261, F-262, F-272, F-273, F-274.
- **Logic is unit-tested, the UI is not driven:** F-042 key field, F-043 model select, F-101 paste transcript, F-103 add page from the Browser, F-104 remove source, F-112 stop a reply, F-117 copy code, F-131 offer chips, F-181 revise plan, F-193 review sessions (\`start-review\`), F-202 Stop and Write the rest.
- **Partly tested:** F-052 (remove chip), F-057 (only the "disabled" state), F-075 (three welcome buttons), F-095 (add files, reader-add, contents-add), F-097 (skip), F-105 (Find, Preview, Dismiss), F-119 (quote-in-chat), F-123 (diagram, add materials), F-125 (←/→, Enter, questions-next), F-126 (plan-start), F-128 (code-reset), F-133 (open-lesson), F-135 (real model list, custom id), F-140 (save to notes, delete), F-144 (sel-diagram), F-146 (⌘↵, delete), F-170 (navigation, add, open external), F-192 (Study tab popout, resume, start), F-201 (auto length), F-211 (most toolbar buttons, delete, unsaved confirm), F-212 (math input), F-220 (skip, autostart, sound), F-221 (chime, notification, the 60 s late rule), F-254 (Escape stops a reply), F-255 (tool list arrows), F-277, F-278.
- **Never exercised in tests:** confirm → Cancel branches (both tests auto-accept), \`panel-dock\`, \`view-page\`, \`retry-class\`, \`activity\`, \`links-close\`, \`links-mode\` toggle.
- **Structural gaps in the suite:** two monolithic tests, so one early failure hides everything after it. No visual baselines (\`shot()\` only saves PNGs; there is no \`toHaveScreenshot\`). No a11y scan. CI runs e2e on Linux only; mac and Windows run e2e only at release (\`.github/workflows/ci.yml:21,43\`, \`release.yml:36-44\`).

## 4. README vs code

**The README claims what the code does not do**

1. "Scanned PDFs show their pages but need OCR" (README.md:153). \`M/sources/pdf.ts:117\` throws "This PDF has no selectable text…" and the source is never stored, so there are no pages to show (u:sources "rejects PDFs without selectable text").
2. The README's own Tests paragraph says the e2e covers "web search". It only checks that the Browser address becomes a Google search URL (flow:504-508); no page load or Add to class is checked.
3. The UI copy points to a "Library" that does not exist: \`M/sources/youtube.ts:4\` ("Paste one from the Library") and \`M/services/sources.ts:221\` ("add domains in the Library"). The real places are the Sources tab transcript box and Settings → Default trusted domains.
4. "Each is tested end to end on CI" (README.md:151) holds only for release runs; per-push CI is Linux only (ci.yml:21).

**The code does what the README does not mention**

1. Shared-link coverage beyond Docs and Slides: Google Sheets as CSV, Drive files, Dropbox, gists (links.ts:18-76).
2. Glossary terms defined by the learner from a selection, the glossary list, and learning-record and term acceptance at wrap-up (F-148, F-149, F-190).
3. Sticky notes and highlights on passages, the show/hide stickies toggle, and saving a side chat to notes (F-145-F-147, F-214).
4. The independence badge, gap badges, and per-topic trusted-source search (F-106, F-180).
5. Class rename, pasting a transcript, Preview of proposals with a new-domain warning, the code-block Copy button, diagrams from a selection (F-080, F-101, F-105, F-117, F-144).
6. Popout window bounds are remembered while **main window bounds are not** (F-003, F-015).
7. API methods with no UI caller (16 of 77): \`classes.create\`, \`classes.activate\`, \`intake.startDiagnostic\`, \`intake.submitDiagnostic\`, \`intake.skipDiagnostic\`, \`intake.proposeCurriculum\`, \`sessions.start\` (the UI goes through \`chat.command('lesson')\`, Workspace.tsx:1089), \`notes.draftReference\`, \`notes.review\`, \`glossary.update\`, \`glossary.remove\`, \`records.supersede\`, \`diagrams.create\`, \`diagrams.setKept\`, \`diagrams.remove\`, \`system.platform\`. Some (diagnostic, propose/resolve) run inside main. A port has to decide whether to keep them as API, build UI for them, or drop them.
8. No reduced-motion support, no context menus, and spellcheck without a way to pick suggestions (F-008, F-274).

## 5. Compact parity matrix (oracle groups)

Each group is one parity gate. Today's oracle is what a port must match; the third column is what is missing to make it a complete oracle.

| Group | Features | Today's oracle | Missing for a full oracle |
|---|---|---|---|
| P1 Core logic | F-020-F-024, F-031, F-099-F-102, F-193-F-195, F-200, F-202 | 32 unit files (Demo, no Electron) | none; these port as behaviour fixtures |
| P2 Harnesses | F-028-F-030 | u:codex*, u:live-* | a non-live Claude runtime test |
| P3 Settings and appearance | F-040-F-060 | flow S-01-S-07; u:core-logic appearance | key/model UI, radio keys, ⌘/ |
| P4 Shell and sidebar | F-070-F-085, F-240-F-246 | flow S-05, S-26, S-31, S-33, S-38 | rename, error/retry, Ctrl+Shift+Tab |
| P5 Materials | F-090-F-106 | flow S-06, S-29, S-36-S-38; u:links, u:sources* | drag and drop, remove source, add page, transcript |
| P6 Chat and widgets | F-110-F-137 | flow S-08-S-12, S-34 | stop, retry, offer chips, tools list keys |
| P7 Reader and annotations | F-140-F-152 | flow S-13-S-15, S-40 | reading position, video, stickies toggle |
| P8 Layout and windows | F-013-F-018, F-160-F-166 | flow S-20, S-24-S-27; u:windows | single instance, main bounds, panel-dock |
| P9 Lessons | F-180-F-192 | flow S-16-S-22, S-30, S-32; u:core-services | review sessions, Study tab buttons, revise plan |
| P10 Notes and timer | F-210-F-222 | flow S-23, S-28; u:focus | toolbar, links, chime and notification |
| P11 Updates and lifecycle | F-001-F-012, F-230-F-232 | u:updater (notes), u:hardening (quit) | the whole update flow; quit and activate |
| P12 Accessibility and states | F-254-F-261, F-270-F-278 | indirect | a11y scan, reduced motion, offline e2e |

## 6. Not covered by this pass

- Nothing was run: no \`npm run check\`, no e2e, no app launch. Everything above is static-only.
- I did not read the prompts and pedagogy rules in \`M/jobs/*\` and \`M/pedagogy/teach/SKILL.md\` in detail, so tutor wording and behaviour inside a turn are not inventoried; \`u:teach\` is their oracle.
- \`styles.css\` (~2500 lines): only searched for focus and reduced motion; no responsive breakpoint list.
- Fixture contents (\`tests/fixtures/e2e/fixtures.json\`) and \`scripts/\` (release, icon, e2e runner flags) were not inventoried.
- Windows- and Linux-only behaviour (title bar overlay, AppImage and Windows updater paths) was noted, not traced.
- Blood was not investigated, as the brief asked.
