# Overseer for agents

Dense reference for coding agents (and humans) changing Overseer. It favors completeness over brevity. The user-facing overview is [README.md](README.md); keep that one short and put detail here.

Contents: [Runtime model](#runtime-model) · [The 50 ms rule](#the-50-ms-rule-read-this-first) · [Files](#files) · [State](#state) · [Flows](#flows) · [Behavior reference](#behavior-reference) · [Developing](#developing) · [Known limitations](#known-limitations)

## Runtime model

Overseer is a Tern plugin written in Luau. `plugin.toml` declares two entry points:

- `host.luau` runs in Tern's host and renders the `overseer.new-worktree` block: the New worktree page, in a tab of its own, for New worktree and Create sub-worktree. `input.luau` is its Unicode-aware text editing. It also loads `settings.luau`, the `overseer.settings` block: the Settings tab.
- `window.luau` runs once per Tern window. It owns the Projects panel (a canvas that follows you between tabs), event hooks, the background job tracker, coordination relays, the operation log, the Carly export, and Visualize PR's progress canvas and page.

Three pieces run inside omp, not Tern, and share only Git config and files in the repository's Git directory with the plugin. They make up `omp/`, the omp plugin package `overseer-omp`: `omp/overseer-rails/index.ts` (a TypeScript omp extension, declared in `omp/package.json`), `omp/rules/overseer-worktrees.md` (an omp TTSR rule) and `omp/skills/overseer-subworktree/` (a skill whose script is plain Bash). `omplink.luau` links the package into omp on every load (`omp plugin link`), so agents reach the script at the stable `~/.omp/plugins/node_modules/overseer-omp/skills/overseer-subworktree/overseer-subworktree` wherever Tern installed the plugin. It re-links only when the link leads elsewhere, keeps a disabled package disabled, and then removes the old hand-made `~/.omp/agent` symlinks, only those pointing into an Overseer checkout.

Tern APIs are typed in the definitions Tern generates: `/Applications/Tern.app/Contents/MacOS/tern plugin types <dir>` writes `tern.d.luau`. Read it before using an API you haven't used here.

## The 50 ms rule (read this first)

Tern gives **every window-half callback 50 ms**. Tern's docs say native calls (the `cx` API, `tern.kv`, `tern.fs`, starting a process) don't count and allow 500 ms of wall time with them, but **measured on Tern 0.9.26 they count**: a callback looping on `cx.session:panes()`, `tern.kv.get`, `tern.kv.set`, `tern.fs.exists` or `tern.ui.node` is cut short at 50 ms like pure Lua. Budget wall time, natives included. A callback past the limit is cut short (`pcall` doesn't help, and its `tern.kv` writes can be lost) and Tern **pauses that hook**: 5 s, doubling for each repeat within 10 minutes of the last pause's end, up to 5 minutes. Timers, process results and fetches that come due during a pause wait for it to end; they aren't dropped. Up to 2.6.0 a draw took 35–55 ms in a busy window (17 worktrees, 20 tabs, many agents), nearly all in `render`: `tern.ui.node` converts the whole subtree it's given on every call, so a nested panel paid for each node once per ancestor. `view.luau` now builds its nodes as the same plain `{k, p, c}` tables in Lua (keep it that way; only leaves like `tern.ui.span` stay native). In a 16-worktree, 32-tab test panel that took render from 7.3 to 0.6 ms and a whole draw from 11.6 to 4.8 ms, most of what's left being `cx.canvas:set`. A callback the Mac's sleep interrupts runs over too: overnight logs show a trip at each dark wake, and pauses staying at 5 minutes until morning.

`budget.luau` owns this:

- **Work runs in timer callbacks; every other hook only queues it.** Clicks (`canvas_action`), commands, and tab, pane, focus and agent events call `separately(label, fn)`, `followSoon()` or `followFrom(cx)`, and return. A paused `canvas_action` hook would swallow every click until the pause ends, so it must stay too small to trip. `budget.later(label, ms, fn)` is the only way to start a timer: it labels the callback so a timer pause names it. The exception is a click that shows a session or pane that is already open: `userAction`'s `now` runs it in the click hook, because a 0 ms timer fired up to 240 ms late in a busy window (measured on Tern 1.0.2). The switch takes a few ms and its draw is still queued.
- **A timer pause doesn't freeze the panel.** While the timer hook is paused (`timerPaused()`, from `pausedUntil`, which the `budget` event keeps per hook), `userAction` runs clicks and commands in their own hook instead of queuing them, `followFrom` moves the panel from the tab, pane and focus events themselves, and `redraw` draws at once (the first request per callback; later ones wait for the queued draw). Jobs finish from their watchers' process results (see Tick). The New worktree page asks the window through links instead (`tern-overseer:create?…`, `tern-overseer:close`): the window's `tern.route.link` handler runs in the link hook and acts through `userAction` too. Rename is Tern's own prompt (`cx:prompt`), whose answer comes in the `await` hook. Without this a click waited out the pause, up to 5 minutes, and seemed to do nothing.
- **`cx.canvas:set` with a `view` costs by the size of the whole view**, whatever changed in it (its keyed `set` hasn't been measured) (measured on Tern 1.0.4, alternating the variants: the same time for one changed label, all of them or none). A 24-worktree panel went from 13.3 to 10.4 ms when its 18 handoffs went from 13 nodes to 8 each; the rows' menus are about a fifth of it, and the length of keys doesn't matter. In a busy window it took 30 ms, so once it took `HEAVY_SET_MS`, `draw` gives it a callback of its own from then on (`heavy`, `showing`; a newer draw replaces one that hasn't run). Judging by the last draw alone let a 49 ms one through in 2.27.0. Timings swing 3 to 5 times with the Mac's clock speed: compare variants only by alternating them in one run.
- **Pauses are logged.** The `budget` event logs `Overseer: Tern paused its <hook> hook for N s after a callback (<label>) ran over 50 ms` and, when the hook resumes, runs `followSoon` to catch the panel up.
- **Make every step safe to cut short.** A callback that's cut short leaves its in-memory state behind and can lose its kv writes. So write the record that says "done" last: `checkJobs` takes a job off the books before deleting its receipt. In-memory "waiting for a result" marks (`entry.loading`, `prLoading`, `linksLoading`, `spinning`) hold when they were set (`claim`/`release`); one with no result 30 s after it was set, or after the process hook's last pause, counts as lost (`lost`), so the next refresh starts again and logs `refresh lost`. Before 2.6.3 a listing result cut short left `loading` set until a reload: no new worktrees, no PR updates, ↻ doing nothing.
- There is **one panel per window**, so a draw costs the same however many sessions are open.
- **Start processes only through `wt.spawn`** (except the wake process, `awake.luau`'s `caffeinate` child and the job watchers, which `unload` must kill, so they keep `tern.process.spawn`'s handle). It starts the process right away and hands the result, or a failure to start, to the caller with a `cx`, logging errors in the callback under the command's name.

Tern runs a window's plugin timers only when something wakes the window: a plugin event, a process's output, a `tern ctl` command. A window that sits idle runs none, the end of a timer pause doesn't wake it (measured on Tern 0.9.28: a 1 s timer chain stood still for a minute after a 5 s pause until the next event), and typing in a terminal seems not to either. So Overseer keeps a wake process (`startWake`: a `/bin/sh` loop printing a line every 5 s, whose `stdout` callback does nothing).

When debugging an overrun, read the log: `exceeded its budget; paused … hook="timer"` is followed by Overseer's line naming the callback that ran over.

## Files

| File | What lives there |
|---|---|
| `store.luau` | Reading Overseer's kv records: `records`, the project registry (`projects`, `projectById`) and session bindings (`boundSession`). |
| `agents.luau` | Agents and panes in this window: their states (`agentActivity`, `listAgents`, `setState`) and a worktree's rows (`tabRows`). |
| `rails.luau` | Families of worktrees: who owns whom (`owners`), the overseer session (`leadOf`), the coordination relays (`tell`, `flushRails`, `onAgentChange`, `deliverMail`) and briefs (`startBriefs`). `init` gives it the window's cache and functions. |
|`ended.luau`|When each agent last finished a turn (kv `agents-ended`), its short form (`label`), and reading it once from omp's session file for panes without a record (`backfill`).|
|`lineage.luau`|Keeps sub-worktrees under a parent that changes branch (`check`, `follow`, after each listing).|
|`adopt.luau`|Sessions something else started on another machine's Tern in a remote project's worktree: finding them (`find`), and listing and binding their worktrees (`sync`, from the tick).|
|`sort.luau`|The order of a project's worktrees (`order`) and its choices (`MODES`): by name, newest (`entry.created`, read by `wt.created` only for a project sorted by it) or last activity.|
|`picker.luau`|Adding a project (`pickProject`): which machine, when Tern is connected to others, then the folder picker or that machine's repositories.|
|`remote.luau`|Projects on another machine: `ssh://<destination>/<path>` paths (`split`, `join`), the ssh commands (`argv`), the Tern host a project is on (`find`, `connected`, `enter`) and how often one is listed (`listed`, `due`).|
| `window.luau` | Model building (`model`), drawing (`draw`/`redraw`), the following panel (`slot`, `pin`, `follow`, `followSoon`, `togglePanel`), session binding (`ensureSession`, `openWorktree`), the New worktree page's tab and links (`openNewWorktree`, `closePage`, `createFromPage`), Rename's prompt, background jobs (`launchCreation`, `watchJob`, `checkJobs`, `jobFinished`), ticket links (`ticketOf`, `ticketFor`), Linear workspace lookup, Visualize PR (`visualizePr`: progress canvas, then the page in a browser block), the Carly export, hooks and the 750 ms `tick`. |
| `budget.luau` | Living with the 50 ms rule: `later` (labelled timer callbacks), `process` (process results with logged errors), and `describe` (the log line for a `budget` event). |
| `worktrunk.luau` | Every external command: `git worktree list` and the `git status` scan (`list`, `scan_status`), validation, the creation and removal command lines, `git` status, `gh pr list`/`gh pr view`/`gh pr diff`, `linear auth whoami`. Commands are argv arrays started by `spawn`; `find_executable` checks Homebrew, `/usr/local/bin`, `~/.bun/bin` and `~/.local/bin`. |
| `visualize.luau` | Visualize PR: the prompt, the read-only omp run, the PR Lens CLI's validate and render (pinned version, run by omp's own Bun), the local page and its cache. |
| `view.luau` | Pure render: model → Tern UI node tree (rows, badges, tab rows, confirm strips, menus, the notice toast), and the operation log's table (`operationLog`). Actions are Tern's own kinds (`button`, `buttons`, `badge`, `card`, `empty`, `shimmer`, `toast`, `table`, menu rows); no HTML buttons. Its local `ui` builds `node`, `el`, `button` and `card` as plain `{k, p, c}` tables, the shape `tern.ui`'s return, without `tern.ui.node`'s per-call subtree conversion ([the 50 ms rule](#the-50-ms-rule-read-this-first)); row keys' hex paths are cached. |
| `worktree-operation.sh` | The helper that runs Worktrunk in a visible terminal and writes an atomic completion receipt: mode `create` (a new branch from the base), `switch` (an existing branch, first making a local branch tracking the chosen remote one), `pull-request` (`wt switch pr:<n>`), and the `remove` modes. |
| `host.luau`, `input.luau` | The New worktree page block (sources **New branch**, **Existing branch**, **Pull request**) and its text input. |
| `styles.css`, `icons.css` | Panel layout and status marks only: Tern's kinds draw buttons, badges, cards and menus themselves. The canvas has no `font` prop, so `styles.css` sets the panel in the UI face (`--sans`) and branches and paths back in `--mono`. `icons.css` is **generated** by `icons/generate-css.py` (plugin stylesheets can't load files, so icons are embedded as data URIs). |
| `skills/pr-lens/` | The pr-lens skill, vendored unchanged: its rules and references are what omp reads to write the graph document. |
| `omp/package.json` | Makes `omp/` the omp plugin package `overseer-omp`; declares the extension. Keep its `version` in step with `plugin.toml`. |
| `omp/skills/overseer-subworktree/` | The omp skill and script for creating worktrees: sub-worktrees of the worktree the script runs in (optionally with a brief for their own session), top-level ones otherwise. |
| `omp/rules/overseer-worktrees.md` | The omp TTSR rule that redirects raw worktree-creating commands to that skill. |
| `omp/overseer-rails/index.ts` | The omp extension behind [coordination](#coordination): family summary before each prompt, the notes board, the `overseer_family` tool and its mailbox. |
| `omplink.luau` | Links `omp/` into omp each time the plugin loads, and removes the old hand-made symlinks; logs to the operation log. |
| `oplog.luau` | The operation log (`ops.log`), reading an operation's terminal, and spotting a creation's step, questions and warnings in it. |
| `settings.luau` | The Settings tab (block `overseer.settings`, opened in a tab by the header's cog or **Overseer Settings** in the palette): General (Ice Box, Delete merged branches, Pull request number), each project's base branch, Linear workspace and agent coordination, Integrations (whether `gh` and `linear` are installed and signed in, with Install and Connect), and Help & Diagnostics (the guide, the changelog read from `CHANGELOG.md`, the operation log, and diagnostics to copy). It runs in Tern's daemon, whose processes get the Dock's minimal PATH, so it finds CLIs with `wt.find_executable` like the panel does. Tern keeps a block's scroll position between pages, so `openPage` draws the log and changelog short first, which brings them back to the top, and fills them in 30 ms later. |
| `prefs.luau` | Settings shared by both halves: kv `settings` (defaults filled in, wrong types ignored), `settings-rev` (bumped on every change made from Settings; the window's tick watches it to refresh and redraw), and `SETUP`, the Install and Connect commands the window runs in a terminal for the Settings tab (kv `setup-request`). |
| `pulls.luau` | A worktree's other open pull requests (`others`) and the list a click on their count opens (`items`). |
| `managed.luau` | Which worktrees the panel lists (`select`): the ones Overseer created, noted by `finish` when a creation job ends, sub-worktrees linked under them, and the ones you added or took out (`show`). |
| `windows.luau` | Sharing between Tern windows, each running its own Overseer: every window's running agents (kv `agent-panes`; `publish`, `others`), and which window starts a brief (`briefElsewhere`). |
| `cleanup.luau` | **Clean up merged worktrees…**: the search (`open`), picking, and the deletions it starts two at a time from the tick (`pump`), each through `beginRemoval` with its own checks. |
|`groups.luau`|Project groups: reading them (`items`), moving projects and groups (`within`, `drop`, `join`), and their menus' questions (`choose`, `askName`).|
|`gone.luau`|Closes the session of a worktree removed outside Overseer once nothing in it is worth reading (`sweep`, from the tick).|
| `blanks.luau` | Canvas panes with nothing in them (`check`): still loading after a start, or lost with the session daemon. `follow` waits for the first kind and replaces the panel when it's the second. |
| `companion.luau` | Brings another plugin's panel docked right under the Projects panel along when it moves to another tab (`under`, `dock`). Only the plugins in `OWNERS`. |
| `awake.luau` | Keeps the Mac awake with `/usr/bin/caffeinate -i -s -w $PPID` (idle sleep and lid-closed sleep while plugged in, tied to Tern's PID) across modes **Off**, **While agents work** (`auto`), and **On**, with exponential retry backoff on unexpected exit. |
| `tests/test_worktree_operation.py`, `tests/test_subworktree.py` | Real Git/Worktrunk tests for the helper and the sub-worktree script. |

## State

Tern's plugin KV (`~/Library/Application Support/Tern/plugin-data/overseer/kv.json`), via `tern.kv`:

| Key | Shape | Notes |
|---|---|---|
|`projects`|`[{id, name, path, base, linear?, host?, sort?, group?}]`|In the panel's order, which dragging a project changes. `group` is its group's name; a group has no record of its own (see Project groups). `id` is the repository's shared Git directory, so linked checkouts dedupe. `linear` overrides the CLI workspace. `sort` is `"created"` or `"recent"` (none: by name). `host = {name, address}` is the remote host it's on; its `id`, `path` and worktree paths are then `ssh://<name>/<path>`, in every record.|
| `worktree-names` | `{[projectId]: {[path]: name}}` | Display names. Removed when Overseer deletes the worktree, or when a refresh finds it gone. |
| `sessions` | `{[path]: {id, host, project}}` | Worktree → Tern session binding. A refresh drops bindings of gone worktrees whose session is closed. |
| `parent-homes` | `{[projectId]: {[branch]: path}}` | The worktree each branch with sub-worktrees was last out in; see Sub-worktrees. |
| `icebox` | `{[projectId]: {[path]: true}}` | Parked worktrees. `show-icebox` is the header toggle. |
| `folded` | `{[projectId]: {[path]: true}}` | Collapsed worktrees: only the line with their name shows. |
| `created-worktrees` | `{[projectId]: {paths = {[path]: true}, pending = {[branch]: succeeded}, hidden = {[path]: true}, imported}}` | The worktrees the panel lists (see `managed.luau`). `pending` holds finished creations until a listing gives their path; `hidden` holds what you removed from the panel; `imported` says creations from before this record were read from `ops.log`. |
|`groups-folded`|`{[name]: true}`|Collapsed project groups.|
| `jobs` | `{[id]: {kind = "create" \| "remove", project, receipt, pane, …}}` | Running creations and deletions; creations also carry `branch`, `displayName?`, `parent?` (the branch a sub-worktree goes under), `source?` (`"branch"` or `"pr"`; none for a new branch), `track?` (the remote branch an existing branch's local one is made from), `pr?` (the pull request's number) and `agentPrompt?`. Persisted so a plugin reload doesn't lose them. |
| `panel-open`, `panel-share` | `boolean`, `number` | Whether you want the Projects panel shown (the shortcut sets it), and its width as a share of the tab. |
| `agents-finished` | `{[paneId]: "done" \| "failed"}` | Agent turns that ended while their tab wasn't shown. Cleared when the tab is shown, the agent starts again, or the pane closes. |
|`agents-ended`|`{[paneId]: seconds}`|When each pane's agent last finished a turn, shown on its row while it isn't working or waiting. Kept across restarts; dropped after 30 days once the pane is gone.|
| `rails` | `{queue, unread, sentAt, checkin, told}` | Coordination relays; see [Flows](#flows). |
| `coordination-migrated` | `{[projectId]: true}` | Repositories already settled by the 2.4.0 opt-in migration (or switched by hand), so it runs once each. |
| `agent-panes` | `{["w" .. windowKey]: {at, panes = {[paneId]: worktreePath}}}` | Each window's running agents, published every minute and on agent start/exit, so other windows leave alone a lead or brief one of them holds. Records older than 330 s count as gone. |
| `settings`, `settings-rev` | `{icebox, deleteBranches, prLabel}`, `number` | Overseer's settings, and a counter Settings bumps on every change it makes (see `prefs.luau`). |
| `setup-request` | `{run, window, at}` | An Install or Connect clicked in Settings, for the window to run in a terminal (`runSetup`). |
| `keep-awake` | `"auto" \| "on"` (nil for `"off"`) | Keep Mac awake mode, shared across windows and Settings (see `prefs.luau`, `awake.luau`). |

Beside the kv store, `ops.log` in the plugin data directory is the operation log: one JSON line per creation, deletion, brief, relay and gone worktree (start, finish, duration, outcome, first warning), newest last, capped at 256 KB. The **Show Overseer's operation log** command (`showLog`) opens its newest 200 entries (`oplog.recent`) as a table in a glimpse canvas (`how = "glimpse"`: over the shown tab, gone at the next click outside it). The same entries go to Tern's log, at info for routine starts and finishes and warn for failures, warnings and "needs you".

Shared with agents through Git config (Worktrunk's per-branch variables): `overseer-parent` (sub-worktree links) and `overseer-lead` (the pane id of a worktree's overseer session).

Read from the repository's local Git config: `overseer.worktree-path`, a Worktrunk path template for the worktrees Overseer creates there. `worktree-operation.sh` passes it on as `WORKTRUNK_WORKTREE_PATH`; every other Worktrunk run, the `overseer-subworktree` script's included, keeps Worktrunk's own setting.

Files under `tern.plugin.data`: `creation-<id>.status` and `removal-<id>.status` receipts written by the helper, and the Visualize PR pages, `pr-lens/<project>-<pr>-<headsha>/` (`index.html`, the SVGs, `manifest.json`, `drawn.graph.json`), with a `.work` directory beside each while it's being made.

In-memory only: the per-project `cache` (worktrees, PRs, gone paths with open sessions, loading/error flags), `rendered` signatures per panel pane, the panel's pane and last tab, the Linear default workspace, each PR's Visualize PR canvas or page (`diagrams`).

## Flows

**Refresh.** `refresh` runs `git worktree list --porcelain -z` per project (`wt.list`), which takes milliseconds, keeps the worktrees `managed.select` picks (`entry.worktrees`; only `reconcileGone` sees the whole listing) and draws their rows right away. A sub-worktree an agent made shows once its `overseer-parent` link has been read, at the latest one listing later. `wt.scan_status` then runs `git status` in each listed worktree, at most four at a time, and redraws once all have answered; until then a row keeps its last status if its commit and branch are unchanged. A newer listing cancels the scan, and a periodic refresh waits for a running one. A failed `git status` marks the row **Unknown**. `refresh` runs `refreshLinks` beside the listing (`git config --get-regexp`, since `wt config state get` costs over a second of CPU in a large repository; it keeps the `overseer-parent` vars as `entry.parents` and `overseer-lead` as `entry.leads`; a failed read keeps the last links), then, after a successful listing, `refreshPullRequests` (one `gh api graphql` search per GitHub project, at most every 2 minutes, immediately after ↻ or a worktree set change). An open panel refreshes every 15 s from `tick`, a hidden one every 60 s so the coordination relays keep working, and never more often than 20 times the slowest last listing and scan (`listingCost`, up to 2 minutes): reading every worktree's status costs seconds of CPU in a monorepo. Every step reports to the operation log (`op` `refresh`) only when its state changes: `track` writes `failed` when a step (worktree listing, sub-worktree links, coordination setting, GitHub PR lookup) starts failing or fails differently and `recovered` when it works again; `watchListings` (each tick) writes `stale` once a project has gone 3 minutes without a listing, saying whether `git worktree list` is unanswered, failing or not being started, and the next listing writes `fresh`; `claim` writes `lost` when it takes over a mark whose result never came. The tick itself writes `tick late` when it runs after a gap of a minute or more not spent with the Mac asleep (`reportGap` subtracts the last sleep, read with `sysctl kern.sleeptime kern.waketime`), noting a timer pause in between.

**Tick.** `tick` runs every 750 ms while the window is awake (the wake process sees to that at least every 5 s) and queues its next run first, so an error can't stop it. Tern never drops the chain: across 50 ms and 500 ms overruns and repeated pauses, the next tick runs once the window wakes. What can't wait for a tick has its own trigger. Each job has a watcher (`watchJob`: a `tern.process.spawn`ed `/bin/sh` loop that ends once the receipt exists, or the helper's PID in `<receipt>.pid` is gone), started with the job and again on load for jobs in kv `jobs`, killed when `checkJobs` takes the job off the books and in `unload`; its exit runs `checkJobs` through `userAction`. The tick's own `checkJobs` is the backstop (a helper that died without a receipt). The panel follows from events (`followFrom`). Up to 2.6.2 the process clock also restarted ticks it thought lost and ran `checkJobs` and `follow` every 5 s while timers were paused; the chains were only asleep, and that work tripped the process hook, which delivers every `wt` and `gh` result. Only its waking was needed. The tick draws only every 5 s (`followSoon(quiet)`); events draw at once. `snapshot(cx)` fetches panes and tabs once per callback for `model`, and builds the agent list from them (`agentBlocks`; see Agent status).

**Coordination.** Opt-in per repository: `overseer.coordination=true` in the repository's shared Git config (`wt.coordination` / `wt.set_coordination`, read beside the links on every refresh into `entry.coordination`). Off, Overseer queues and delivers nothing, drops what was queued, hides **Make overseer session**, **N new**, check-ins and the **Overseer** badge, and the extension stays silent. Turning it on goes through a confirmation card; turning it off doesn't. In 2.4.0, `railsAfterSwitch` keeps it on, once per repository (kv `coordination-migrated`), where coordination was in use before it became opt-in (an `overseer-lead` var or `rails` records for one of its worktrees). Three parts, one shared vocabulary (the `overseer-parent`/`overseer-lead` branch variables and `<git-common-dir>/overseer/`):

- *The omp extension* (`omp/overseer-rails/index.ts`) runs in each interactive omp session in a Tern pane (subagents and the advisor are headless and skip it), and only while `git config --bool overseer.coordination` says `true` (cached like the family). `before_agent_start` reads the family from git config (`worktrunk.state.<branch>.vars.*`, milliseconds where `wt` takes ~0.4 s), diffs each relative's branch tip against what this session last saw (kept as `overseer-rails.seen` session entries, so it survives resume), adds the latest note from the board, and flags files both branches change against `origin/HEAD`. Notes are lines in `<git-common-dir>/overseer/notes.jsonl` (appended once per turn; compacted to the newest 80 past 256 KiB). `overseer_family` action `message` writes one JSON file per recipient branch into `<git-common-dir>/overseer/outbox/` (temp file, then rename) and returns at once; it never waits for a reply.
- *Overseer's relays* (`rails.luau`): `onAgentChange` (from `agent_state`/`agent_finished`) records check-ins and relays a sub-worktree's lead going waiting or failed, and remembers a finished turn so `noticeFinished` relays it once its PR is known (once per PR and head commit, within 15 minutes). `noticeMoves` compares each listing's head commits with the last: a parent that moved notifies children containing its old tip when that tip isn't on the base branch. `deliverMail` (every tick) reads each coordinating repository's outbox, queues each message for the recipient branch's worktree with who sent it, and deletes the file (unreadable or undeliverable ones are logged and deleted too). `tell` queues per worktree; `flushRails` hands the queue to the worktree's lead (`leadOf`: `overseer-lead` while its agent runs in this window, else the worktree's only agent in any window when it's in this one, any CLI) with `cx.agents:ask`, at most once a minute per pane unless the message is marked urgent (agent mail), three attempts. `syncLeads` keeps `overseer-lead` true for worktrees in a family, one `wt config state vars set` at a time (parallel ones fail on Git's config lock). Every Tern window runs its own Overseer and sees only its own panes, so each publishes its running agents (kv `agent-panes`, `windows.publish`) and `syncLeads` leaves a lead running in another window (`windows.others`) to that window. Before 2.10.1 a window with no agent in a worktree cleared the lead another window had set, and the two overwrote each other.
- *Briefs*: `overseer-subworktree --brief` writes `overseer-brief.from` (the `TERN_PANE` it ran in and the time) and then `overseer-brief.md` into the new worktree's private Git directory. `startBriefs` (after each listing) starts it in the window holding that pane; another window skips it while the pane's agent runs there (`agent-panes`), and takes it only after 150 s, or at once when there's no `.from`. It renames the brief to `overseer-brief.started.md` (so a refresh can't start it twice) and runs `tern new session|tab … --window <this window> -- omp @<file>` without switching you away, binding a new session to the worktree. Before 2.10.1 briefs started in whichever window listed them first, often one you weren't looking at, so the sub-worktree's session never showed in your panel.

Kept in kv `rails` (times are `os.time()` seconds): `queue`, `unread`, `sentAt`, `checkin`, `told`. `reconcileGone` drops gone worktrees' records; rate marks expire after a minute.

**Sub-worktrees.** `owners(entry, pending)` maps each worktree to the top of its `overseer-parent` chain among the listed worktrees (a link past the listing stops there, a cycle or a primary checkout as child stays on top); `pending` adds the `parent` of creations still running, so a sub-worktree nests before its link is saved. `model` puts owned worktrees in their owner's `children` (Ice Box ones last; an iced owner parks them; folding is kv `folded`; each is marked `owned`) with `childAgent` the most urgent agent among them; the view wraps the owner's group and a `c` column of its sub-worktrees (folded, only the active one) in a `t<hex>` lineage column, which draws the tree lines (`styles.css`), and path recovery (`w<hex>.row`, matched at the id's end) works unchanged. Rows mark the active worktree `active` rather than Tern's `pick`, whose accent bar would sit among those lines. A link names the parent's branch, so `Lineage.follow` (after each local listing) remembers which worktree has that branch out (kv `parent-homes`); once no worktree has it and that one is on another branch, it writes the new branch to the links, one at a time. A detached parent (a rebase), a branch now out elsewhere and a removed parent change nothing. **Move under…** offers only top-level worktrees (`cx:pick`), and both it and **Make top-level** go through `setParent`: an optimistic `entry.parents` update, `wt config state vars set|clear`, then `refreshLinks`. **Create sub-worktree…** (top-level, non-primary worktrees with a branch) opens the form in mode `child`; `createWorktree` records the worktree's branch as the job's `parent`, the creation runs like any other (from the project's base branch), and `applyCreated` links it with `setParent` once Git lists it. Deleting an owner opens the `delete-family` confirmation; **Delete all** queues one `beginRemoval` per sub-worktree with `keepIfDirty` (a dirty one is kept with a toast instead of asking) and then the owner's own.

**Gone worktrees.** After each successful listing, `reconcileGone` treats a recorded path that isn't listed, isn't being deleted and isn't on disk as removed outside Overseer. It drops the path's `worktree-names`, `icebox` and `folded` entries. If the path's bound session is still open it goes in `entry.gone`, and `model` adds it as a `gone` row (`goneNode` in the view: click switches to the session, the menu offers only **Close session**). Otherwise the binding is dropped, once the session has been missing for 30 s (`Gone.closed`): until its `window_start`, a window lists one placeholder instead of its sessions, and the first tick, overdue since the plugin loaded, runs about 0.1 s before that. A reload fires no `window_start`, so it can't be waited for. A session with an agent, or with anything to read, is never closed automatically: an agent that removes its own worktree would be killed before you read its reply. `Gone.sweep` (every 5 s from the tick, this machine's sessions only) closes one that for 30 s has held only empty shells, isn't the one shown and isn't locked. Empty means at the prompt, no `PaneInfo.last`, and at most two written lines on the screen and in the scrollback (`cx.session:read`); `last` alone won't do, as Tern forgets it when the window restarts. The wait is for a restored shell, which sits at its prompt before Tern runs its agent again.

**Projects on another machine.** A remote worktree's path is `ssh://<destination>/<path there>` everywhere, so records kept by path never mix two machines (the same path can exist on both), and `worktrunk.luau`'s `git` runs such a path's command through `Remote.argv`: `ssh` with `BatchMode` and one shared connection per host (`ControlPersist`, socket `~/.ssh/overseer-%C`), about 0.16 s a command after the first. The destination is the host's name in Tern. Nothing runs or is installed there but `git`; `gh` runs here with the origin URL read there. Besides looking, a worktree can be deleted (see Delete). The menus leave out what Worktrunk, the helper or files here would have to do (creating, clean-up, moving under another worktree, coordination, Visualize PR), and `Rails` is skipped for these projects. `refresh` leaves a project alone unless Tern is connected to its host, and otherwise lists it at its own pace (`Remote.listed`: every 30 s to 2 min, after failures 1 to 10 min), since every login may ask an ssh agent for approval; ↻ and the host connecting (`Remote.signature`, watched by the tick) list it at once. A remote path counts as gone from its listing alone. `ensureSession` shows the project's host first (`Remote.enter`), because `cx.sessions:create` creates on the shown host; so do `goLocal`'s callers for tabs that must be here. Test without a remote machine: `tern ctl remote loopback me@devbox` attaches a staged host, and a fake `ssh` in a copy of the plugin runs the commands here.

**Programs elsewhere.** Tern calls an agent working only while it answers a prompt: a turn its own background task woke it for, and a job it started with `nohup`, both show as idle (seen with Claude Code in Tern's chat, Tern 1.0.4 here and 0.9.9 there). So after each listing of a remote project `wt.programs` reads that machine's processes in one ssh command (0.4 s): a program belongs to a worktree when it runs in it, was given a path in it, or carries the `TERN_PANE` of a block whose shell or agent runs in it, which `nohup` and another directory don't change. `parse_programs` leaves out shells, agents, what agents start themselves (MCP servers), small tools such as `tail`, and a listed program's children. The result is `entry.programs`; `model` shows an agent that's idle or done as `running`, and the row's tooltip lists the commands. It needs `/proc`; elsewhere only a path in the command tells. Up to 2 minutes old, as the listing is.

**Handoffs in Tern.** A session started on an attached machine without a window (`tern new session --cwd <worktree> -- claude` over SSH) shows in `cx.sessions:list()` here at once, with its panes and their directories, if it was started in the window key this one is attached to. `Adopt.sync` (every 5 s from the tick, only while a remote host is connected) looks for a session on a remote project's host that no worktree is bound to and that runs an agent in one of the listed worktrees, not the primary checkout; Tern counts any command a pane was started with as an agent block, so a bare `sleep` counts and a login shell doesn't. The worktree is bound to it (kv `sessions`) and, unless it's listed already or you took it out, kept in `created-worktrees`. A worktree that has an open session keeps that one. A directory no listing has asks for one new listing per session, as the worktree may be newer than the last. Such a session has one block, and Tern leaves you in an empty session without a tab once it closes, so on `pane_closed` `leaveEmptied` ends a remote worktree's shown session that has nothing but the panel left and shows the session before it (`visits`).

**The following panel.** Tern panes belong to one tab, and plugins can't add a window-level sidebar, so the window keeps exactly one Projects slot and moves it into whichever tab is shown, left of everything and full height, except the Settings and New worktree tabs, which get the whole tab (`pageTab`). `slot` finds it: the navigator canvas, adopting what a reload left open and closing any extra (and any `overseer.form` pane an Overseer 2 layout brought back). `pin` moves it with `move_to_tab` (or `unpark`) then `move(…, "left")` and steers the split ratio to the remembered share, since Tern resizes in cells and hidden tabs measure differently. `followSoon` queues `follow` on `focus`, `tab_created`, `tab_closed`, `pane_created`, `pane_closed`, `session_ended` (a session another window or `tern kill session` ended fires no `pane_closed` here), `window_start` and every `tick`. Moves work across sessions, but not across hosts (`move_to_tab` refuses, measured on Tern 1.0.4), so each host you visit gets a panel of its own (`slots`, `panelTabs`, by host id); `slot` is the shown host's, and hiding or closing one closes them all (`hidePanels`). The Usage Panel (plugin `usage-panel`) docked right under it moves in the same callback (`companion.luau`): a block that joins a tab after the tab's first frame slides in. Edge cases:

- **Last terminal in a tab closed:** the panel would be left alone, so `follow` parks it; the tab closes as Tern would have, and the next shown tab (or new tab) takes the panel back.
- **Overseer closes a session:** `closeManagedSession` switches away and calls `follow` first, so the panel leaves before the session closes.
- **Tern closes the panel's tab or session:** the panel dies with it. If you wanted it (`panel-open`) and its last tab is gone, `follow` opens a fresh one in the shown tab. If its tab is still there, you closed the panel yourself, and it stays closed until the shortcut.

**Create.** **+**, **Create sub-worktree…** or the **Create worktree** command → `openNewWorktree` opens the page (`overseer.new-worktree`, args: project id, then a sub-worktree's parent path, branch and label) in a new tab, replacing any other page, and remembers the tab you came from (in memory). The page's segmented control picks the source (`state.source`):

- **New branch** (the default): the page checks the name itself (`wt.validate`, in the host, where Overseer's timers can't hold it up): the base branch exists, and the name is neither a local branch nor a branch on any remote (given a remote branch's name, `wt switch --create` only warns and makes an unrelated branch from the base).
- **Existing branch**: a list (`wt.branch_choices`: `git remote`, one `git for-each-ref` over `refs/heads/` and `refs/remotes/` newest commit first, and `git worktree list`) of local branches without a worktree and remote branches with no local branch of that name, filtered by what you type. Read from local refs only: nothing is fetched. On submit `wt.resolve_branch` reads them again and takes the picked row, else the typed name: a local branch, a remote branch (`origin/x`), or a bare name on exactly one remote. A remote branch comes back with `track`.
- **Pull request**: the repository's open PRs (`wt.pull_request_choices`: `gh pr list --repo <origin>`, newest 100), filtered by number, title, branch or author; a number, `#n` or the PR's URL also works. On submit `wt.resolve_pull_request` (`gh pr view`) refuses a PR that isn't open or already has a worktree, and works out the local branch `wt switch pr:<n>` will use (`pull_request_branch`): the head branch name, or for a fork's PR whose name is a local branch not configured for it (`branch.<name>.merge` isn't `refs/pull/<n>/head`), `<fork owner>/<name>`, as Worktrunk 0.81 does. Worktrunk fetches the branch itself, a fork's through `refs/pull/<n>/head` with its push remote set to the fork.

Then the page opens `tern-overseer:create?project=…&branch=…&name=…&parent=…&parentBranch=…&source=…&track=…&pr=…` (the last three only for an existing branch or PR) → the window's link handler, only for links opened from a page's own pane, runs `createFromPage`: `launchCreation` opens a background tab running `worktree-operation.sh` (`wt.creation_command` picks its mode from the job's `source`; Git checks files out with 8 workers unless `checkout.workers` is set) and records a job, then `closePage` shows the tab you came from and closes the page (a refusal goes back to the page as a `retry` event). Cancel and Esc open `tern-overseer:close`. The page saves nothing; one Tern restores after a restart opens blank. Carly's `ticket_worktree` goes straight to `launchCreation`. Then `trackCreations` (on `tick`) reads the tab's last lines: the newest `◎ Running` step for the row, a question on the last line (Worktrunk's `[y/N]`) or 60 s without output for **Needs you?**; `model` shows the job as a **Creating** row, right away if Worktrunk doesn't list the worktree yet (under its parent for a sub-worktree) → `checkJobs` reads the receipt → `jobFinished` scans the tab's output for warnings (`oplog.warnings`: Worktrunk's ▲/✗ marks and `warn:`/`error:` labels, not its echo of hook commands or its approval header), closes the tab on success, and writes the outcome to `ops.log` → toast, apply the display name and sub-worktree link by branch (`applyCreated`), and for ticket worktrees `startTicketAgent` opens the session and calls `cx.agents:start({command = "omp", prompt = …})`. Creation succeeded means `wt` exited 0; hook warnings are only logged.

**Delete.** `beginRemoval`: `wt.validate_removal` (repository identity and branch from `git worktree list --porcelain -z`, tens of ms; `wt list` took over a second in a large repository) while the row shows **Checking**, then `wt.local_changes` (`git status --porcelain=v1 -z --no-renames` plus `git diff HEAD --numstat`, first 200 entries) → clean: removal job right away. Dirty: the changes fill the confirmation; **Force delete** reruns `beginRemoval` with `force`, which skips the changes, and the helper runs in `force-remove` mode (`wt remove --force`, no cleanliness check). Both modes pass `--no-delete-branch`; with the `deleteBranches` setting on, `launch` picks `remove-with-branch` / `force-remove-with-branch` instead, which leave it out so Worktrunk deletes the branch if it's merged (never `-D`). The helper sets `GIT_NO_LAZY_FETCH`: in a partial clone, Worktrunk's merge check downloaded old files one by one, for minutes. That check can also end `wt` in an error (exit 5) after the worktree is gone; the helper then reports success, as long as the path is gone and Git no longer lists it. A branch Worktrunk kept is checked once more after the removal (`wt.delete_merged_branch`): Overseer deletes it when a pull request into the project's base branch merged with all of its commits, squash merges included. `wt` moves the directory to `<git-common-dir>/wt/trash` and deletes it there in the background, at macOS's lowest priority, so a busy Mac can take long to empty it; a worktree on another volume than the Git directory can't be moved, so the helper passes `--foreground` for it. Either way: removal job in a background tab → receipt → close the worktree's session only if the directory is gone, then drop its name, binding and Ice Box entry. Cancelling during a check never starts a deletion (`removalChecks`).

*On another machine* (`launchRemote`) there's no helper, tab or kv job, and no Worktrunk hooks: `wt.remove_remote` runs `git worktree remove` there over ssh, and `removalChecks[path].running` marks the row until it's done (a plugin reload forgets it; Git goes on). After the changes, `wt.programs` (see Programs elsewhere) looks for what still runs for it, and shows that for confirmation (`delete-running` when there are no changes): deleting it would pull the files from under a `nohup` job. With `deleteBranches`, `wt.delete_merged_branch` also deletes a branch the primary checkout's branch, or its remote one, has all commits of, as Worktrunk does here. The project's `base` isn't used: it's a guess from when the project was added.

**Clean up.** `Cleanup.open` narrows the project's worktrees down, cheapest check first: `git worktree list` (a branch, not locked, prunable or being deleted, no open session), one GitHub request for all branches (`wt.merged_pull_requests`), `lsof` for the directories programs run in (`wt.working_directories`), then per worktree `git merge-base --is-ancestor` against the merged heads and `git status --ignored` (`wt.finished`). Whatever can't be read leaves the worktree out. Sizes (`du`) fill in afterwards. Nothing is ticked at first. The run is in memory, so a reload ends the deletions that haven't started.

**Agent status.** `cx.agents:list()` costs 7–20 ms (it returns every agent's last reply), too much for each draw, so `agentBlocks` builds the list from the pane list (`kind == "agent"`, 0.1 ms) and a per-pane state kept by the `agent_state` hook. It reads the full list (`listAgents`) only for an agent block no event has covered yet (one open before a reload); the tick rereads it every 30 s in a callback of its own, not a draw, to catch a missed event. A pane the list doesn't report counts as no agent. `onAgentChange` reads it once per state change for the last reply it quotes. `agentActivity` maps each state: `waiting_input` → waiting, `working` → working, otherwise the pane's `agents-finished` mark (done or failed). An `agent_finished` event with result `done` or `failed` sets that mark unless the agent's tab is shown; `agent_state` back to working or waiting clears it, and `markSeen` (after every `follow`) clears marks whose tab is shown or whose pane is gone. For agent CLIs in plain terminals (`omp`, `pi`, `claude`, `codex`, `opencode`, `gemini`, `aider`, `amp`, `cursor-agent`, `crush`, `goose`) it uses the pane's `busy` flag (working only). Per session and tab the state that most needs you wins: waiting, then failed, then done, then working.

**Links.** Ticket and PR icons send `link=<url>`. `cx:open` puts a URL in a split beside the focused pane whatever `how` says (a pull request in Tern's `github` block, other pages in a `browser` one), so `openLink` moves the new pane into a tab of its own. When the shown tab already has a GitHub block, Tern opens the pull request in that one.

**Several pull requests.** `refreshPullRequests` also gets your open ones (`entry.mine`, in the same request) and each worktree's earlier branches (`entry.visited`: `wt.visited` reads `git reflog`'s `checkout: moving from … to …` lines, one shell for all worktrees, over ssh for a remote project). `Pulls.others` matches the two by branch name, leaving out the one the row's icon shows and branches another listed worktree has checked out. Git forgets reflog entries after 90 days by default (30 for commits no longer reachable), and a branch pushed without being checked out isn't in it.

**Toast buttons.** `cx:toast` can't carry a button; a `toast` node in a view can (`action`, `label`, Tern 0.9.14), and its click arrives as an ordinary `canvas_action`, split at `=` into `act` and `value` like any click. So `notify(cx, level, text, sub, button)` puts the toast in the Projects panel: it sets the in-memory `notice` (`{n, at, text, sub, tone, action, label}`) and redraws; `model` passes it on for `NOTICE_KEEP_S` (6 s, past the toast's own 5.2 s) and the view draws it under key `notice<n>`, so each is a new toast. When the panel isn't in the shown tab, `notify` falls back to `cx:toast` with the button's `hint` appended to `sub`. Buttons: **Open** on Worktree created (`open-branch=<branch>:<project id>`; `openBranch` finds the path, since the job only knows the branch; none for ticket worktrees, which open themselves), **Answer** on Needs you and **Show** on a failed creation or deletion (`tab=<pane>`, the setup tab; none when the helper's tab is gone), **Close session** when a deletion left its session open (`close-session=<path>`), and **Undo** on Project removed (`restore-project=<id>`, from `removedProjects`, in memory, back at its old position).

**Remove project.** Drops the project from `projects` and its in-memory cache; refuses while a creation or deletion runs for it. `worktree-names`, `icebox`, `folded` and `sessions` stay, so adding the repository again brings them back.

**Project groups.** A project's `group` names its group, which exists as long as a project is in it, so there are no empty groups and nothing to clean up. `Groups.items` turns the flat list into the panel's: each group where its first project stands, among the projects in none. Every change goes through it and writes the list back in that order. Tern drops a dragged node only outside its own `drag` container; within it the node can only change places. So each run of groups, and each run of projects in none, is a container of its own (`run<n>`), as is each group's `projects`; a new place in the same one arrives as `move-item` (`Groups.within`). Everything else is a drop (`Groups.drop`): on a project (`drop-project`, before or after it, in its group), on a group's header (`drop-group`, first in it), on the strip above a group (`drop-above`, in none, or between two groups), or on the rest of the panel below them all (`rest`, `drop-last`). A dragged group let go anywhere on another one takes its place. Between containers there must be no dead space: a project's old place closes once it's over a `drop` node, which moves everything below up, and over nothing it opens again. So `rest` fills the panel and the space between projects is their padding, not a gap. `drop` is only set while there are groups. Folded, a group's projects aren't built at all, and its header shows the most urgent agent state in it (`Agents.urgent`); so does a collapsed project's (`foldedMark`).

**Ticket links.** `ticketOf` takes the first uppercase `ABC-123` in the branch (`%f[%w](%u[%u%d]*%-%d+)%f[%W]`), so `chore/stage-1` doesn't count. The workspace is `project.linear`, else the slug from `linear auth whoami` (looked up once; ↻ retries a failure). URL: `https://linear.app/<workspace>/issue/<id>`.

**Visualize PR.** `visualize.diagrams`: `wt.pull_request_meta` (`gh pr view --json …`, with base and head commits) and `wt.pull_request_diff` (`gh pr diff > file`) write the PR into `pr-lens/<key>.work/`. `omp -p --no-session --no-extensions --no-skills --no-title --tools=read,grep,glob "<prompt>"` runs in the worktree with a 10-minute timeout: the prompt points it at the vendored `skills/pr-lens/` rules, the PR files and the checkout, gives it the `provenance` from GitHub's metadata, and asks for one PR Lens graph document (`schemaVersion` 0.1.1) in a fenced JSON block. Overseer validates it with the PR Lens CLI (`@coldtea/pr-lens-cli`, pinned in `CLI`) and, if it fails, sends the failures back to omp once. The CLI runs on omp's own runtime: omp is a compiled Bun executable, and `BUN_BE_BUN=1 omp x --bun <package>` makes it act as `bun x`, so no Node.js or separate Bun is needed (the package is fetched from npm on first use, then cached). Then `pr-lens render --theme both` (with the worktree's `.github/pr-lens.yml` if it has one, else `--no-config`) writes the SVGs, and `page` builds `index.html`: the PR's title, summary and numbers, the walkthrough with its steps in words, then each view. `visualizePr` shows progress on a canvas, then opens the page in a browser block in the canvas's place (`cx.browser:call{op = "open", how = "over"}`; `cx:open` would show a `file://` URL in the editor) and closes the canvas. Nothing is published: never `canvas push`. The read-only guarantee is omp's tool allow-list. Keep it that way: never add shell, edit or write tools, and never let it call `gh`; Overseer runs the CLI itself.

**Carly.** `tern.carly.export("ticket_worktree", …)` validates the id, resolves the project (argument by name or path, else the current session's project), validates the branch and starts creation. It replies once creation *starts* (setup can outlast Carly's 120 s limit). `tern.carly.context` tells Carly the registered project names.

## Behavior reference

What the user sees, precisely. README.md summarizes this; when behavior changes, update both.

### The panel

1. **Show Projects:** <kbd>⌘</kbd><kbd>⌥</kbd><kbd>⇧</kbd><kbd>P</kbd>, or **Show or hide Projects** in the command palette. Press it again while the panel has focus to hide it.
2. **Add a repo:** **+** in the panel's header opens the folder picker. With Tern connected to remote hosts it first asks which machine, and lists a remote one's repositories (up to three folders deep in the home directory; **Type a path…** for others). A remote project shows its host in place of its own **+**, and **Offline** while Tern isn't connected to it (click to connect). The cog beside **Projects** opens Settings. The coffee button after **↻** toggles **Keep Mac awake** (**On** / **Off** on click, or **On** / **While agents work** / **Off** on right-click; works while focused on remote Tern sessions too).
3. **Open a worktree:** click anywhere on its card. Its session opens, and the panel comes with it.
4. **New worktree:** **+** next to a project opens the New worktree page in a tab of its own. Pick where it starts, type, and if you like add a display name; **Create worktree** (or ↵) takes you back where you were. The row appears straight away as **Creating** and becomes a normal row when setup is done. **Cancel** or Esc closes the page.
   - **New branch** (the default) makes a branch from the project's base branch. It refuses a name that's already a branch here or on a remote.
   - **Existing branch** lists your branches without a worktree and remote branches you don't have locally, newest first; type to filter, ↑↓ to pick. A remote branch gets a local branch tracking it. Overseer doesn't fetch, so fetch a newly pushed branch first.
   - **Pull request** lists the repository's open pull requests (with the GitHub CLI); type a number, title, branch or author, or paste the PR's link. Worktrunk fetches its branch, a fork's too, so you can review it, run it, and push to it.
5. **Reorder and group projects:** drag a project, by its name or anywhere in it, above or below another. A click still collapses or opens as before. **Move to group…** on its menu puts it in a group, a new one or one you have; a project is in one group at most, on whichever machine it is. A group stands anywhere among the projects: click its name to collapse it, and drag it by its name. Drag a project onto a group's name or between its projects to add it, and next to a project outside or onto the empty space below to take it out. A group ends with its last project. A collapsed project or group shows the state of the agent in it that most needs you beside its name.
6. **Everything else is a right-click away** (see [the menus](#the-menus)).

The panel stays on the left of whichever tab you're looking at, across every session, and keeps the width you give it. Each project is a local Git repository, each worktree Overseer created is a row, and its open panes are listed under it, one row each, so both sides of a split show. In the worktree you're in, click a pane's row to jump to it; in any other, its rows open the worktree; hover a worktree row for its branch, path, uncommitted changes and PR.

| You see | It means |
|---|---|
| ● small, grey | A session is open, with nothing going on |
| ◔ turning ring | An agent is working |
| ● pulsing amber · red | Setup is creating the worktree · it's being deleted |
| ? in an amber circle | An agent is waiting for your answer |
| ✓ in a green circle · ! in a red one | An agent finished · failed while you were elsewhere (clears when you open its tab) |
| ○ hollow | No session yet; click to open one |
| **✱** amber | Uncommitted changes |
| **Unknown** | Git couldn't read the worktree's status |
| **Conflicts** | A merge or rebase is stuck |
| **Creating** | Setup is running; the row says how long and which step |
| **Needs you?** | Setup is asking a question, or has printed nothing for a minute; click to see it |
| ⌄ · › | Click to collapse the worktree to its name's line, hiding the line below it, its panes' rows and its sub-worktrees · expand it. A number beside it counts the sub-worktrees |
| **2 new** | Overseer messages for this worktree's agent since you last looked |
| **Worktree gone** | Removed outside Overseer; its session is still open |
| **+4** · **1 PR** | The worktree has several PRs: its branch's, in whose state color the count shows, and your open ones from branches it had checked out, or a second one of its branch. It stands in for the PR icon and number · its own branch has none and another has one. Click for a list by target branch; picking one opens it |
| PR icon · Linear logo | The PR's state · the ticket the branch names (`feat/ENG-123-…`). With **Pull request number** on in Settings, a **PR#1234** label in the PR's state color comes first |
| 🧊 | Parked in the Ice Box |
| **Working** · **Waiting** on a pane's row | That pane's agent is working · is waiting for your answer |
| **Done** · **Failed** on a pane's row | That pane's agent turn ended while you were elsewhere |
|**5m** · **2h** · **5d** on a pane's row|How long ago that pane's agent last finished (hover for the time). Not shown while it works or waits|
| **Overseer** on a pane's row | The session Overseer's [coordination](#coordination) messages go to (coordination on) |

A tab you named keeps that name in its row, unless it is split; then each row has its pane's title. Names leave out what the row already says: a GitHub pull request tab reads `#123 <title>`, without its author and repository. Hover a pane's row for its full name.

### The menus

| On a worktree | |
|---|---|
| **Visualize PR** | PR Lens diagrams of the branch's pull request ([below](#visualize-a-pr)) |
| **Rename…** | Changes the row's label in a prompt; the branch stays as it is. Blank goes back to the branch name |
| **Create sub-worktree…** | The New worktree page for a worktree nested under this one: a new branch from the project's base branch, an existing branch, or a pull request. Not on the primary checkout or on a sub-worktree |
| **Add to Ice Box** | Parks the worktree at the bottom; 🧊 in the header shows or hides parked ones |
| **Move under…** · **Make top-level** | Makes it a [sub-worktree](#sub-worktrees) of another, or undoes that |
| **Remove from Projects** | Takes it off the panel; the worktree, its branch and its session stay. **Undo** on its notification, or **Add existing worktree…**, lists it again |
| **Close session** | Stops its programs and closes its tabs at once; the files stay. A creation or deletion running in one of its tabs moves to the session you land in |
| **Delete worktree** | Removes a clean worktree at once. With uncommitted or untracked changes it first lists them, like `git status --short`, and asks you to **Force delete**. Branches are kept unless **Delete merged branches** is on in Settings, and then only a branch goes that Worktrunk finds merged, or whose pull request into the base branch is merged with all of its commits; the session closes once the directory is gone. A worktree with sub-worktrees asks whether they go too. |

| On a project | |
|---|---|
| **Add existing worktree…** | Lists a worktree made outside Overseer, picked from the ones the panel doesn't show |
| **Clean up merged worktrees…** | Lists the worktrees whose work is done, by folder and with their size, and deletes the ones you tick. Includes worktrees made outside Overseer. Listed: the branch has a merged pull request with all of its commits and none open, no uncommitted or untracked files, no open session, no program running in the directory, not locked. **.env** marks one with an ignored `.env` file, which would be lost |
| **Project settings…** | Opens Settings: the project's base branch (where new worktrees start from), Linear workspace (where ticket links point) and agent coordination |
|**Sort by name** · **newest** · **last activity**|The order of the project's worktrees; sessions keep their place in theirs. Name: the one the row shows. Newest: the one made last on top. Last activity: agents at work or waiting first, then the most recently finished, a sub-worktree's counting for its owner too. The primary checkout stays on top, creations in progress next and the Ice Box last|
|**Move to group…**|Puts the project in a group: one you have, a **New group…**, or **No group**|
| **Remove project…** | Stops showing it. The repository, worktrees and sessions stay, and adding it again brings back its names and Ice Box. **Undo** on its notification puts it back right away. |

|On a group||
|---|---|
|**Rename group…**|Changes its name; two groups can't share one|
|**Ungroup**|Takes the group apart; its projects stay where they are|

On an agent's row, **Make overseer session** picks which of a worktree's agents gets Overseer's messages.

The panel lists the worktrees you create with **+**, **Create sub-worktree…** or a ticket, and the sub-worktrees agents make under them. The primary checkout and worktrees made outside Overseer aren't listed, and Overseer leaves them alone, until you pick one with **Add existing worktree…** on the project's menu. In a project on another machine, a worktree with a session something else started there is listed too (Handoffs in Tern). On its first run with this rule, Overseer finds the worktrees it created earlier in its operation log.

A worktree removed outside Overseer (`wt remove`, `wt merge`, `git worktree remove`) shows as **Worktree gone** while its session is still open, so you can read what its agent last said. Its menu offers only **Close session**. A session with only empty terminals closes by itself within a minute, unless you're in it, and the row goes with it.

### Start work from a ticket

Ask Tern's assistant, Carly:

> Create an overseer worktree for ENG-123

Overseer creates `feature/ENG-123` from the project's base branch and opens its session. Then it starts omp with:

> *Please read ticket ENG-123 to understand your task and ask any questions you have before we start*

The project is the one you're in, or name it: *"…for ENG-123 in api"*. If the branch already exists, Carly tells you instead.

### Sub-worktrees

A task's worktree can own the worktrees of its sub-tasks. When an agent splits a job into one branch per fix, the fixes sit under the task instead of scattering through the list:

```text
● Space/Website Fixxer  ⌄ 3
  feature/space-website-lurker
  │ ○ fix/website-coingecko-caps
  │ ○ fix/website-drain-on-term ✱
  │ ○ fix/website-logging-levels
```

- **Agents make them.** With the [omp integration](#omp-integration), an agent in a task's worktree creates the worktrees of its sub-tasks as sub-worktrees, and by default hands each one a brief so a fresh agent starts on it there, in a session of its own. For branches it works on one after another, the skill has it reuse a worktree instead, and remove the ones it made once their work is done. Work started from the primary checkout, or unrelated to the task, gets an ordinary top-level worktree.
- **You make them** with **Create sub-worktree…** on a worktree's menu: the same page as **+**, and the new worktree lands under it.
- **You arrange them** with **Move under…** and **Make top-level**.
- **Each is a full worktree**, with its own session, menu, PR and ticket. Nesting is one level deep.
- **Fold them** with the chevron beside the owner's name, which folds the owner's own panes too. Folded, the number beside it takes the color of the sub-worktree agent that most needs you; the sub-worktree you're in always shows.
- **Deleting the owner asks.** **Delete only this** moves its sub-worktrees to the top level; **Delete all** also removes the ones without uncommitted changes and keeps the rest. Parking the owner in the Ice Box parks them too.

The hierarchy lives in Git config (Worktrunk's per-branch `overseer-parent` variable), so `wt`, agents and every Overseer install see the same tree. Branches stay independent: nesting groups the panel, not Git history.

### Coordination

Off until you turn it on, per repository: **Turn on agent coordination…** on the project's right-click menu (with a confirmation card), **Turn off agent coordination** to stop. Once on, the agents of a task and its sub-worktrees stay aware of each other, whichever side is doing the work:

- **Overseer wakes the task's agent** when a sub-worktree's agent is waiting for an answer, its turn failed, or it finished with a pull request open. A sub-worktree built on its parent's branch hears when that branch moves, so it can rebase. These reach any agent CLI Tern runs.
- **Before each prompt**, an omp agent hears what changed in its family since it last looked: new commits, files both branches touch, and what the others are working on or just finished.
- **omp agents message each other** with the `overseer_family` tool; Overseer delivers the message, and an answer comes back later as a new message.
- **The panel shows it:** **N new** counts Overseer's messages since you last opened that session, and a sub-worktree's row says when its agent last checked in.

Messages inform; they never act. Overseer decides when to send its own from Tern's agent states and Git, never from what an agent wrote, and sends a session at most one a minute (agents' messages go at once). Each worktree has one **overseer session** that receives them: its only agent, or the one you pick with **Make overseer session**. Nothing extra to install: the messages travel through Tern and files in the repository's Git directory.

### Visualize a PR

Overseer fetches the PR's metadata and full diff from GitHub, then has omp draw it with [PR Lens](https://prlens.dev): an architecture view of what changed with its unchanged neighbours, a data flow when the change has a sequence worth following, and a walkthrough of the change step by step. The local checkout only adds surrounding context. omp writes the diagrams' description; the PR Lens CLI checks it (omp gets one try to fix what it gets wrong) and draws it on this Mac, and the page opens in a browser tab, in light or dark with your system. It takes two or three minutes, and unchanged PRs reopen instantly from a cache. omp runs the PR Lens CLI itself, so there's nothing else to install; the first run downloads the CLI from npm.

It's **read-only by construction**: omp runs with only read/grep/glob tools and no shell, so it can't push, comment or edit anything, and nothing is uploaded to PR Lens.

### omp integration

With [omp](https://omp.sh) installed, there's nothing to set up: each time Overseer loads, it links its omp half into omp. That half is `omp/`, an omp plugin package named `overseer-omp`:

| Piece | What it does |
|---|---|
| `overseer-subworktree` skill | Teaches agents to create worktrees only for work that runs in parallel, and the right way: sub-worktrees for their task's sub-tasks, top-level worktrees otherwise|
| `overseer-worktrees` rule | Stops an agent that types a raw `git worktree add` or `wt switch --create` and points it at the skill |
| `overseer-rails` extension | Keeps the agents of a worktree family informed, when [coordination](#coordination) is on |

They load in omp sessions started after the link (`/new` restarts one); `omp plugin list` shows it. `omp plugin disable overseer-omp` turns them off, and Overseer leaves it that way. Overseer also removes the symlinks into `~/.omp/agent` that earlier versions had you make, so omp doesn't load them twice. Using omp without Tern? Link it yourself: `omp plugin link "$PWD/omp"`.

### Architecture

- **Worktrunk owns the worktrees.** Overseer calls `wt` and never passes `--yes` or `--no-hooks`, and passes `--force` only after you confirm the listed changes. Your hooks and approval prompts run in a background tab you can open from the row.
- **Tern owns the sessions.** Overseer remembers which session belongs to which worktree and switches between them.
- **Git config holds the hierarchy.** Sub-worktree links (`overseer-parent`) and each worktree's overseer session (`overseer-lead`) are Worktrunk branch variables that agents read too.
- **The panel follows you.** Tern plugins can't pin a sidebar to the window, so Overseer keeps one Projects panel per window and moves it into whichever tab you're on.
- **Everything else is a read.** PR badges, ticket links, agent status and change counts come from `gh`, `linear`, `git` and Tern's own agent state.

### Safety

- New branch and Existing branch never fetch, pull, or check out anything in your primary checkout. Pull request has Worktrunk fetch that pull request's branch, and nothing else; your primary checkout's files stay as they are.
- Deletion rechecks the repository and branch right before it runs, and cleanliness too unless you confirmed a force delete. It keeps the branch, unless **Delete merged branches** is on and the branch is merged (as Worktrunk finds, or by a merged pull request into the base branch that has all of its commits); an unmerged branch is never deleted. The primary checkout can't be deleted.
- Ignored files are removed with a deleted worktree's directory, so copy out anything you need first.
- Branch names and paths are passed as arguments, never as shell text.
- What agents say to each other is information only. Nothing Overseer does (creating, deleting, merging, approving) is triggered by an agent's message.

### Troubleshooting

- **Overseer uses a lot of CPU in a large repository.** It runs `git status` in every listed worktree. Let Git watch the files instead of reading them all: `git config core.fsmonitor true` and `git config core.untrackedCache true` in the repository. In a repository of 124,000 files that took a status from 1.7 s to 0.2 s, and its CPU time from 2.8 s to 0.15 s. Git keeps one small watcher process per worktree in use, which ends when the worktree is deleted. A new worktree is slow until something runs a plain `git status` in it, which fills Git's cache; Overseer's own runs never write to the index, so they can't get in an agent's way.
- **A new worktree seems stuck.** Its row says what setup is doing. **Needs you?** means setup is asking a question, often a Worktrunk hook approval, or has printed nothing for a minute. Click the row, or **Answer** on its notification, to open its setup tab.
- **What did Overseer just do?** **Show Overseer's operation log** in the command palette shows every creation, deletion, brief and coordination message, newest first, with when it happened, where, how long it took and how it ended; entries that went wrong have a red dot, and hovering a row shows the full detail. The full file is `ops.log` in Overseer's data directory, and the same entries are in Tern's log (`~/Library/Logs/Tern/tern.log`; search for `Overseer:`).
- **The panel froze for a few seconds.** Tern pauses a plugin's timers when one of its callbacks runs too long (5 s, doubling on repeats up to 5 minutes). Overseer logs `Tern paused its … hook`; meanwhile your clicks, commands, the New worktree page and Rename still work, the panel still follows you between tabs, creations and deletions still finish, and the rest catches up when the pause ends. A draw that comes close logs `slow draw` with where its time went.
- **New worktrees or PR changes don't show up.** Look in the operation log for `refresh` entries: `stale` (no listing for 3 minutes, and why: `git worktree list` unanswered, failing, or not started), `failed`/`recovered` (a listing, link read or GitHub PR lookup that errors), `lost` (a result that never came back, started again after 30 s). A `tick late` entry means Overseer's timers didn't run for that long while the Mac was awake. None of these means the refresh ran normally.
- **Agents aren't coordinating.** Check that coordination is on for the repository (`git config --get overseer.coordination` prints `true`; the project's menu shows **Turn off agent coordination**), that `omp plugin list` shows `overseer-omp`, and that the agents' sessions started after Overseer linked it (`/new` restarts one). With several agents in a worktree, pick one with **Make overseer session**. Agents' messages that never arrived show in the operation log as `message` entries (`undeliverable`, `unreadable`), deliveries as `relay`.

## Developing

To work on Overseer, use a checkout linked into Tern instead of the installed copy (Tern then reloads the plugin whenever a file in the checkout changes):

```sh
tern plugin remove overseer   # if it was installed with `tern plugin install`
git clone https://github.com/swkang-ridi/overseer.git && cd overseer
tern plugin link "$PWD"
```

Check that the Luau sources load and run their tests (a few seconds; needs `brew install luau`):

```sh
python3 -B tests/test_luau.py
```

Run the helper's tests (they use temporary repos, config and approvals):

```sh
python3 -B tests/test_worktree_operation.py -v
python3 -B tests/test_subworktree.py -v
bash -n worktree-operation.sh omp/skills/overseer-subworktree/overseer-subworktree
```

Check the worktree rule fires on the commands it should, and only those:

```sh
omp ttsr test --rule omp/rules/overseer-worktrees.md --source tool --tool bash 'wt switch --create fix/x --no-cd'
omp ttsr test --rule omp/rules/overseer-worktrees.md --source tool --tool bash 'wt switch fix/existing'
```

The extension's pure helpers (`familyFromConfig`, `parseNotes`, `latestNote`, `compactNotes`, `writeMailbox`, `promptNote`, …) are exported, so `bun` can import them for a quick check; end to end, turn coordination on in a test repository (`git config overseer.coordination true`), start an omp session in a Tern pane with `omp -e omp/overseer-rails/index.ts`, and watch `<git-common-dir>/overseer/` and the operation log.

Smoke-test UI changes in an **isolated Tern window** so your real sessions are untouched:

```sh
D=$(mktemp -d); mkdir -p "$D/config"
TERN_CONFIG_DIR="$D/config" tern plugin link "$PWD"
TERN_CONFIG_DIR="$D/config" TERN_DAEMON_SOCKET="$D/daemon.sock" \
  /Applications/Tern.app/Contents/MacOS/tern --control "$D/desktop.sock"
```

Drive it with `tern ctl --control "$D/desktop.sock" …`:

- `ready`, `palette Projects`, `key Enter`, `click X Y [right]`, `shot NAME` (screenshots land in `target/shots/tern/live/`)
- `tree "[data-role=overseer\.worktreeRow]"` returns node rects and text
- `a11y` returns menu items and their bounds
- `carly lua "…"` runs Lua with a window `cx`, and `state` shows the result under `.carly.last_tool`

Seed projects by writing `$D/config/plugin-data/overseer/kv.json` before launch.

Other conventions:

- Editing any file in a linked plugin reloads it in every running Tern. Develop in a separate checkout linked into an isolated window so your everyday Overseer isn't reloaded mid-edit.
- Luau allows 200 local variables in one function, a file's top level included, and past that the plugin doesn't load. `window.luau` has hit it before, so put new code in a module of its own; `tests/test_luau.py` fails before Tern would.
- Turn on the pre-push check once per clone: `git config core.hooksPath .githooks`. It runs `tests/test_luau.py`.
- After changing an icon, run `python3 icons/generate-css.py`.
- Bump `version` in `plugin.toml` for user-visible changes and add an entry to [`CHANGELOG.md`](CHANGELOG.md). A change to how the panel or its state is structured is a major version.
- Keep external commands in `worktrunk.luau` as argv arrays. Shell is only used where a redirect is needed, with arguments as `$0…$n`.
- Start every selector in `styles.css` (and `icons/generate-css.py`'s `REGION`) with `.sf-main`, the view's region: since Tern 0.9.55 its base view sheet is `@scope (.sf-region)`, and a scoped rule beats an unscoped plugin rule of equal specificity, so a bare `[data-role=…]` loses to classes like `.gap-none` that Tern puts on every row and column. A block's root node can carry its role on the region itself, so page roots also need the compound `.sf-main[data-role=…]`.

## Known limitations

- macOS only (paths, Tern desktop). The folder picker falls back to Tern's own on other hosts.
- Visualize PR fails on PRs whose diff exceeds GitHub's 20,000-line API limit (`gh pr diff` returns HTTP 406). The tab shows the error.
- The panel moves into each tab you switch to, so every switch animates briefly and resizes the terminals in both tabs (full-screen programs redraw). In a tab split top-and-bottom it sits beside the top half.
- A plugin reload during a Visualize PR run, including the one Tern does when you edit a file in a linked plugin, ends the run and leaves its tab on the progress message. Run it again.
- On a remote host Overseer only shows worktrees and opens their sessions; it doesn't create or delete them. A worktree's session there is found again by Tern's session and host ids, so connecting to several hosts in another order can leave it unlinked: a click then opens a new one.
- Multiple Tern windows work but haven't been exhaustively tested together.
- A project you're dragging springs back if the panel redraws with new contents mid-drag (an agent's state, a row's `5m`); drag it again. Tern cancels a drag when anything inside the `drag` container changes, a partial `canvas:set` (`set`) too, and tells the plugin nothing until the release, so Overseer can't hold its draws. A busy panel changed 4 times in 200 s.
- Coordination runs on one machine: the mailbox and notes live in the repository's Git directory. Overseer's wake-ups and briefs reach any agent CLI; the family summary, notes and agent-to-agent messages need omp.
- Agents' messages don't wait for an answer; a reply arrives later as a new message.
- Only a worktree's overseer session is wired to its parent: another agent in the same sub-worktree that gets stuck doesn't wake the parent, though an omp one's notes still reach the family.
- **Needs you?** is read from the setup tab's output, so a setup step that prints nothing for a minute trips it too.
- The worktree rule fires at most once per omp session; after that the agent relies on the skill it read.
