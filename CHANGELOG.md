# Changelog

What changed in each Overseer release, newest first. Settings › Help & Diagnostics › Changelog shows the same.

## 2.38.0 (2026-12-28)

### Changed

- **Agents make fewer worktrees.** The omp skill and rule now have an agent reuse a worktree for branches it works on one after another, such as the same change for `main` and a staging branch, instead of making one per pull request. It creates one only for work that runs at the same time, and removes the ones it made once their work is done. Applies to omp sessions started after the update

## 2.37.1 (2026-12-28)

### Fixed

- A deleted worktree counts as deleted when only Worktrunk's check of its branch failed, as it can in a partial clone. Until now Overseer said **Worktree deletion failed** and left the **Delete:** tab open. The branch is kept unless its pull request into the base branch is merged

## 2.37.0 (2026-12-27)

### Added

- **A collapsed project shows its agents' state** beside its name, as a collapsed group does: a turning ring while one works, or the mark of the one that most needs you

### Changed

- **Groups go anywhere**: drag a group by its name between any projects, even when it's the only one. Groups no longer stand above the other projects; a new one stands where its first project was, and **Ungroup** and **No group** leave projects where they are

## 2.36.0 (2026-12-27)

### Added

- **Project groups**: put projects under a name of your own with **Move to group…** on a project's right-click menu, or drag them in and out. Groups stand above the other projects and can be dragged into another order. Fold one with its chevron: its name then shows the state of the agent in it that most needs you. Right-click a group to rename or ungroup it

## 2.35.2 (2026-12-27)

### Fixed

- A **Worktree gone** row goes away by itself, with its session, when that session holds only empty terminals. One with an agent, or with anything to read in a terminal, stays until you close it
- A **Worktree gone** row no longer disappears when Tern restarts, leaving its session open but out of the panel

## 2.35.1 (2026-12-27)

### Changed

- A worktree with several pull requests shows only their count, **+4**, in the color of its own branch's one, in place of that one's number and icon. Click it to list them all

## 2.35.0 (2026-12-27)

### Added

- **All of a worktree's pull requests**: when you moved from branch to branch in one worktree, **+3** beside its PR icon counts your other open pull requests from there. Click it to list them, by the branch they go into, and open one. A worktree whose own branch has no pull request shows **1 PR** instead

### Fixed

- A pull request opened from the panel gets a tab of its own again; Tern's GitHub view split the tab you were in

## 2.34.0 (2026-12-27)

### Added

- **Reorder projects by dragging**: press on a project's name, or anywhere in the project, and drag it above or below another. The order stays after a restart, and Settings lists projects in it too

## 2.33.1 (2026-12-26)

### Changed

- A collapsed worktree shows only its name's line; its directory or branch, on the second line, folds away too. Worktrees without a session can be collapsed as well

## 2.33.0 (2026-12-26)

### Added

- **Collapse a worktree** with the chevron beside its name: its sessions' rows and its sub-worktrees fold away, leaving one row whose mark still shows what its agent is doing. The sub-worktree you're in stays in view. Collapsed worktrees stay collapsed after a restart

## 2.32.0 (2026-12-26)

### Added

- **Delete worktree** for worktrees on another machine. With uncommitted changes it lists them and asks, as here; it also lists programs still running in the worktree, such as a training started with `nohup`, before pulling the files from under them. **Delete merged branches** applies there too
- **A job left running on another machine shows.** A worktree whose agent finished its turn but left a program running, such as a training started with `nohup`, has the working mark and **Running** until it ends. Its tooltip names the command and how long it has run

### Changed

- **Agents give each sub-worktree they create a session of its own**, started with a brief, instead of working there from their own session. You see each sub-task's progress under its worktree and can answer it there. They still work there themselves for small changes, or when you ask them to

### Fixed

- Sub-worktrees stay under their parent when it changes branch. They moved to the top level, as the link names the parent's branch

## 2.31.0 (2026-12-26)

### Removed

- **Worktrees from Orca no longer show.** The panel lists what runs in Tern: worktrees you create or add, and work started on another machine's Tern. With them go their conversation tab and the copy a click opened. Nothing changes in Orca, and **Add existing worktree…** still lists one of its worktrees

### Fixed

- Closing the last block of a session on another machine takes you back to the session you came from, instead of leaving an empty window without the panel

## 2.30.0 (2026-12-26)

### Added

- **Work started on another machine's Tern shows by itself.** When a script or an agent starts a session there with a command, such as `tern new session … -- claude`, in a worktree of one of your remote projects, the worktree joins the panel within seconds. Clicking it opens that session, with its agent still at work. **Remove from Projects** keeps it out

## 2.29.0 (2026-12-26)

### Added

- **Go on with a finished handoff in Tern.** Clicking one opens a copy of its conversation in its agent's own block, in a session of its worktree on that machine: Tern's chat for Claude Code and Codex, omp's block for omp. The original stays in Orca as it was, and what you say to the copy doesn't reach it. One still at work, or waiting for you, shows its conversation as before; there **Continue in Tern** makes the copy once it's done. **Read the conversation** on the row's menu shows it for any. Closing the copy takes you back to where you were

### Changed

- A handoff's row keeps its task's name once its worktree has a session

## 2.28.0 (2026-12-26)

### Added

- **Read a handoff's conversation in Tern.** Clicking work handed off to Orca opens a tab with what its agent said, at its latest reply, and keeps it up to date while you look. **Reply…** sends the agent a message, **Open in Orca** goes to the agent itself, as a click did before; **Show in Orca** on the row's menu does too. Reading one clears its **Done**

### Fixed

- A big panel could still be drawn in one piece, close to Tern's 50 ms limit, when the draw before it happened to be quick

## 2.27.0 (2026-12-26)

### Changed

- Work handed off to Orca takes one row instead of a card with the worktree's name twice and the agent below: the agent's title, when it finished and its state, with the worktree's name under it. Sorted by name, it goes by that title

### Fixed

- A panel with many worktrees came close to Tern's 50 ms limit at every draw, past which Tern pauses its updates. A big draw is now split in two, and handoffs cost less to draw

## 2.26.0 (2026-12-26)

### Added

- **Sort a project's worktrees** from its right-click menu: **by name**, **by newest** (the one made last on top), or **by last activity** (agents at work or waiting first, then the ones that finished last). Each project keeps its own order. Sessions keep their place in their worktree, and sub-worktrees stay under their owner

### Changed

- By default worktrees are in the order of the names you see, a display name included. Before, a renamed worktree kept its branch's place

## 2.25.0 (2026-12-26)

### Added

- **Work handed off to [Orca](https://onorca.dev) on another machine shows in the panel.** When a remote project's host is also an Orca environment of the same name, its worktrees with an agent at work, waiting, or finished in the last 3 days are listed without being added, each with the agent's title, state and when it finished. A click shows the agent in Orca; **Open a session in Tern** on the menu opens a terminal in the worktree instead. **Remove from Projects** keeps one out

## 2.24.0 (2026-12-26)

### Added

- A session's row shows how long ago its agent last finished: **5m**, **2h**, **5d**. Hover it for the date and time. omp sessions from before this version have it too, read from their session files

## 2.23.0 (2026-12-26)

### Added

- **Projects on another machine.** With Tern connected to a remote host, **Add project** also offers that host and lists the repositories there. The panel shows the worktrees you add with their branch, uncommitted changes, pull request and agents, and a click opens a session in the worktree on that machine. It needs nothing but `git` there: Overseer reads over `ssh`, and looks pull requests up with this Mac's GitHub CLI. While the host isn't connected the project says **Offline** and its worktrees stay listed. Creating and deleting worktrees there isn't supported yet
- The Projects panel also shows in sessions on a remote host

### Changed

- From a session on a remote host, creating or deleting a local worktree and opening Settings switch to this Mac instead of refusing

## 2.22.2 (2026-12-24)

### Fixed

- After a restart the Projects panel could stay an empty **Canvas**, or show no worktrees: when Tern's session daemon starts over, it can lose what the panel showed or bring back something older. Overseer now draws the panel again, and replaces one that stays empty for 5 seconds
- Starting Tern no longer opens a second Projects panel for a moment while the saved one is still loading

## 2.22.1 (2026-12-23)

### Fixed

- With **Delete merged branches** on, deleting a worktree of a partial clone (`--filter=blob:none`) could take minutes, or fail when the remote couldn't be reached: finding out whether the branch is merged made Git download old files one by one. The deletion no longer downloads anything
- **Delete merged branches** also recognizes a branch whose pull request into the project's base branch is merged with all of its commits, squash merges included. Overseer asks GitHub once the worktree is gone

## 2.22.0 (2026-12-23)

### Added

- **Clean up merged worktrees…** on a project's menu finds the worktrees whose work is done, wherever they were made: their pull request is merged with all of their commits, and they have no uncommitted or untracked files, open session or running program. It lists them by folder with their size, marks those with an ignored `.env` file, and deletes the ones you tick

### Changed

- A new worktree's first statuses are fast: Overseer runs `git status` in it once, which saves what later ones need

## 2.21.0 (2026-12-23)

### Changed

- A click anywhere on another worktree's card, its panes' rows included, opens that worktree where you left it. Only the worktree you're in lets you pick one of its panes

## 2.20.0 (2026-12-23)

### Changed

- Each worktree in the panel sits on a faint card with its panes, so the list is easier to scan. Sub-worktrees share their parent's card

## 2.19.0 (2026-12-23)

### Changed

- Working agents stand out. A worktree whose agent is working, and that agent's pane, show a turning ring in the accent colour and a **Working** label; before, it was the green dot of an open session with a faint pulse
- An open session with nothing going on is a small grey dot, so colour in the list means something is happening
- A pane whose agent waits for your answer says **Waiting**

## 2.18.1 (2026-12-23)

### Fixed

- The Usage Panel docked under Projects stays in place when you switch sessions. It used to slide up from the bottom each time, because it joined the shown tab a moment after Projects; now Projects brings it along

## 2.18.0 (2026-12-23)

### Changed

Measured in a repository of 124,000 files:

- Deleting a worktree takes 7 s instead of 23 s: Worktrunk moves the directory to its trash in the Git directory and deletes it in the background at low priority, so its disk space comes back later, once the Mac isn't busy
- Creating one takes 9 s instead of 22 s: Git writes its files 8 at a time. Your own `checkout.workers` setting wins
- An open panel uses far less CPU. Each refresh, every 15 s, read the sub-worktree links with `wt config state get`, 1.5 s of CPU; it now reads them from Git config in about 0.01 s

## 2.17.1 (2026-12-23)

### Fixed

- PR icons and numbers, the New worktree page's pull requests and **Visualize PR** work in a repository whose origin uses an SSH host alias, such as `git@github.com-work:owner/repo.git`. Overseer took it for a repository outside GitHub

## 2.17.0 (2026-12-23)

### Added

- **Add existing worktree…** on a project's menu lists a worktree made outside Overseer in the panel. **Remove from Projects** on a worktree's menu takes any worktree off it again, with **Undo**; its files, branch and session stay

### Fixed

- Deleting a worktree, or closing its session, no longer waits for another worktree's creation or deletion whose tab happens to be in that session: the tab moves to the session you land in and goes on
- The operation log keeps a failed operation's whole message. It used to stop where the terminal wrapped the line

## 2.16.0 (2026-12-23)

### Changed

- `window.luau` is split into modules, which leaves room under Luau's limit on local variables that had stopped Overseer from loading. A check before each push now catches that, and undefined names
- Troubleshooting says how to make status checks in a large repository about eight times faster with Git's own file watcher

## 2.15.1 (2026-12-23)

### Fixed

- Reopening the Projects panel in a tab with something on its right could make the panel up to 60% wide, and it kept that width

## 2.15.0 (2026-12-23)

### Removed

- The hourly check for a newer Overseer, and the **Update** button it showed. Update with `tern plugin install github.com/swkang-ridi/overseer --force`

## 2.14.0 (2026-12-23)

### Added

- A repository can keep the worktrees Overseer creates in a directory of their own: set `overseer.worktree-path` in its local Git config to a Worktrunk path template, such as `/path/to/worktrees/{{ branch | sanitize }}`. Worktrees made outside Overseer still follow Worktrunk's setting

### Changed

- The Projects panel lists only the worktrees Overseer created and the sub-worktrees agents made under them. The primary checkout and worktrees made elsewhere no longer show, and Overseer runs no `git status` in them. Worktrees you created with Overseer before this version are found in its operation log
- **Update** installs from this fork, `github.com/swkang-ridi/overseer`, instead of `github.com/mmnavarr/overseer`

## 2.13.0 (2026-12-23)

### Changed

- Worktrees show up without waiting for their status. The list comes from `git worktree list`, and `git status` fills in the uncommitted-changes and conflict marks afterwards. A worktree whose status can't be read says **Unknown** instead of failing the whole project's list
- The Projects panel lists every pane of a split tab, each with its own agent state. Before, a split showed only one of them. **Make overseer session** picks a pane too
- A worktree's tooltip no longer shows line counts or commits ahead and behind, which came from `wt list`

### Fixed

- Clicking a worktree or pane that is already open switches at once. The switch used to wait for a timer that Tern could run up to about 240 ms late in a busy window

## 2.12.2 (2026-12-14)

### Fixed

- **Update** failed with a parse error when your login shell is Nushell or fish: its command used POSIX shell syntax. It now runs through `/bin/sh` whatever your shell is

## 2.12.1 (2026-12-14)

### Fixed

- On Tern 0.9.55 the Projects panel lost its spacing: the status dot, name and ✱ ran together, rows no longer stretched to the panel's edge (badges and PR icons sat beside the name instead of at the right), and the New worktree page filled the whole tab instead of a centered column. Tern now lets its own base styles win over a plugin's equally specific ones; Overseer's styles are now more specific, so they apply on Tern 0.9.55 and on earlier versions alike

## 2.12.0 (2026-12-11)

### Added

- Adding a project works on Linux, where macOS's folder picker doesn't exist: **+**, **Add your first project** and the **Add project** command open Tern's own picker instead, listing the folders of one directory at a time with **Use this folder**, **Type a path…** and **..** to walk the tree. macOS keeps the native dialog

## 2.11.0 (2026-12-02)

### Added

- A coffee button after **↻** in the Projects header (and **Keep Mac awake** in Settings › General) keeps your Mac awake with `caffeinate -i -s` (including with the lid closed while plugged in) for running agents and remote Tern sessions. Click to toggle **On** / **Off**, or right-click to choose **On**, **While agents work**, or **Off**

### Changed

- The Ice Box toggle in the Projects header uses a 12px outline cube icon matching the other toolbar buttons instead of an oversized emoji label

## 2.10.1 (2026-12-02)

### Fixed

- With more than one Tern window open, a sub-worktree's brief starts its omp session in the window of the agent that asked for it. Before, whichever window listed it first started it, often one you weren't looking at, so the session never showed in your Projects panel
- With more than one Tern window open, the windows no longer fight over a worktree's overseer session: a window with no agent in the worktree cleared the session another window had just set, so agents read **no overseer session** and messages went undelivered. Each window now shares which agents it runs, and leaves the others' alone
- Overseer saves overseer sessions one at a time; several at once failed on Git's config lock

## 2.10.0 (2026-12-01)

### Added

- The New worktree page starts a worktree from one of three places: **New branch** (as before), **Existing branch** (your branches without a worktree, and remote branches you don't have locally, newest first; a remote one gets a local branch tracking it, and nothing is fetched) or **Pull request** (the repository's open pull requests; Worktrunk fetches the branch, a fork's too). Type to filter, ↑↓ to pick. **Create sub-worktree…** offers all three

### Fixed

- **New branch** refuses a name that's already a branch on a remote. Before, Worktrunk only warned and made an unrelated branch of that name from the base branch

## 2.9.0 (2026-12-01)

### Changed

- **Visualize PR** draws the pull request with [PR Lens](https://prlens.dev) instead of writing a Markdown outline: an architecture view with the unchanged code around the change, a data flow when there's a sequence to follow, and a walkthrough. omp writes the diagrams' description from the PR's diff, the PR Lens CLI checks and draws it on your Mac, and the page opens in a browser tab. Nothing is published, and nothing new to install: omp runs the CLI itself

## 2.8.0 (2026-12-01)

### Added

- **Pull request number** in Settings › General, off by default. On, a worktree row shows its PR's number as a label (**PR#1234**, in the PR's state color) before the PR icon; clicking it opens the PR

### Changed

- A row's PR icon now comes before its Linear icon

### Fixed

- Ticket and pull request icons sit at the right edge of their worktree row again, and the row's badges with them. After a Tern update (seen on 0.9.41) a row was only as wide as its text, so they ended up mid-panel

## 2.7.0 (2026-11-27)

### Added

- **Delete merged branches** in Settings › General, off by default. On, **Delete worktree** also deletes the worktree's branch when Worktrunk finds it merged into the default branch; unmerged branches are still kept

## 2.6.3 (2026-11-20)

### Fixed

- New worktrees, pull request badges and ↻ no longer stop updating until Overseer reloads. A refresh whose result Tern cut short on a busy Mac left its project marked as loading for good; Overseer now starts it again after 30 s

### Changed

- Overseer is lighter on Tern while its timers are paused: each creation and deletion has a watcher that finishes it the moment its setup tab does, the panel follows you straight from tab and focus changes, and the background clock only wakes Overseer's timers. It used to finish jobs and move the panel every 5 s during a pause, which tripped the hook that delivers every `wt` and `gh` result

### Added

- The operation log says when refreshing goes wrong: `refresh failed` and `recovered` for a listing, link read or GitHub lookup that errors, `refresh stale` when a project has had no listing for 3 minutes (and why), and `tick late` when Overseer's timers didn't run for a minute or more while the Mac was awake

## 2.6.2 (2026-11-18)

### Changed

- **New worktree** and **Create sub-worktree…** open a page in a tab of their own, like Settings, instead of taking the Projects panel's place. **Create worktree** (or ↵) starts it and takes you back to the tab you were in; **Cancel** or Esc just closes the page. Nothing about an unfinished page is kept
- **Rename…** asks for the name in Tern's prompt over the panel
- A project's base branch and Linear workspace are set in Settings: **Project settings…** on the project's menu opens it

### Removed

- **Brief sub-worktrees…**. Agents can still brief the sub-worktrees they create
- **Change base branch…** and **Set Linear workspace…** on the project's menu (in Settings)

### Fixed

- Creating a worktree, going back and renaming work while Tern has paused Overseer's timers. Before, the form sat on **Returning to Projects…** or **Working…** until the pause ended, up to 5 minutes after repeated pauses
- Overseer no longer checks for an open form's answer ten times a second, one less way to run into those pauses
- Leftover form records from earlier versions are cleared from Overseer's data

## 2.6.1 (2026-11-17)

### Changed

- Drawing the Projects panel takes well under half the time: about 5 ms instead of 12 in a test window with 16 worktrees and 32 tabs. Busy windows took 35–55 ms, close to the limit past which Tern pauses Overseer's timers. The panel looks and behaves the same

### Fixed

- A session closed from another window or with `tern kill session` shows as closed in Projects at once, instead of up to 5 s later

## 2.6.0 (2026-11-17)

### Fixed

- The Projects panel's scrollbar runs along its right edge instead of over the header's buttons and the rows' icons

## 2.5.3 (2026-11-17)

### Fixed

- Clicks and commands work while Tern has paused Overseer's timers. Before, a click waited out the pause (up to 5 minutes, after repeated pauses) and seemed to do nothing until Tern restarted
- **Delete worktree** shows its confirmation, or starts, in a fraction of a second. Its check read `wt list`, which takes over a second in a large repository; it now reads Git's worktree list

### Changed

- Overseer works the Mac less: the background clock is one long-lived process instead of a new one every 5 s, a repository whose worktree listing is slow refreshes less often (up to every 2 minutes), and the full agent list is read in a callback of its own instead of in a draw

## 2.5.2 (2026-11-16)

### Added

- **Create sub-worktree…** on a worktree's right-click menu: the New worktree form, and the new worktree nests under the one you clicked, already while it's being created. It branches from the project's base branch, like **+**

## 2.5.1 (2026-11-11)

### Removed

- The Usage tab in Settings. It priced sessions at API rates, which says nothing about how much of a subscription you've used, and it counted forked sessions twice. Settings is a single page again

## 2.5.0 (2026-11-11)

### Added

- **Usage in Settings**: Settings has two tabs, General and Usage. Usage shows what your omp sessions cost Today, over 7 days or over 30 days, by project, worktree and model, with the most expensive sessions

### Changed

- Settings' first section is called Panel

## 2.4.5 (2026-11-11)

### Added

- **Update** beside the cog in the Projects header when a newer Overseer is out: it updates Overseer in a terminal tab (`tern plugin install … --force`, or `git pull --ff-only` in a linked checkout), and a notification says so once the new version loads. Overseer checks every hour, and on ↻

## 2.4.4 (2026-11-11)

### Changed

- An agent that finished while you were elsewhere shows a green check alone, no longer a white check in a green circle that looked like an open session's dot
- Settings is titled Overseer Settings

### Fixed

- Tab dots are round: they were drawn slightly taller than wide
- A working agent's tab dot glows instead of a ring that sat off its centre
- A busy terminal's tab dot is the small amber dot instead of a full-size one

## 2.4.3 (2026-11-11)

Requires Tern 0.9.15

### Added

- **Settings**: the cog in the Projects header, or Overseer settings in the palette, opens a tab with the Ice Box switch, each project's base branch, Linear workspace and agent coordination, and your GitHub and Linear sign-ins with Install and Connect buttons
- **Changelog** in Settings › Help & Diagnostics
- Buttons on Overseer's notifications while Projects is showing: Open on a created worktree, Answer on a setup that may need you, Show on a failed creation or deletion, Close session when a deletion left its session open, and Undo on a removed project
- The Ice Box can be turned off in Settings › General
- Diagnostics to copy for a bug report in Settings › Help & Diagnostics

### Changed

- The operation log opens over the tab you're in, as a table, newest first, instead of in `less` in a new tab
- The Projects panel redraws in about 4 ms, down from as much as 40 ms while agents were busy

## 2.4.2 (2026-11-09)

### Fixed

- The Projects panel keeps the width you gave it in tabs that already have splits, instead of arriving at the wrong width and forgetting changes; thanks to [@cxxzsh](https://github.com/cxxzsh) ([#5](https://github.com/mmnavarr/overseer/pull/5))

## 2.4.1 (2026-11-06)

### Changed

- Waiting, finished and failed agents show as filled circles with a `?`, check or `!`, sized and centred like the other dots
- Deleting pulses red and creating pulses amber, like a working agent's green pulse, and the Deleting badge is red
- Labels start with a capital: Done, Failed, Overseer, Creating, Needs you?, Deleting, Checking, Conflicts, Worktree gone, Running, No pane
- The primary checkout's row shows just its folder, since its Primary badge already says what it is
- Confirmation cards ask their question as the title, and the agent coordination card lists what turning it on does
- The README tour, screenshots and social card show the new marks

## 2.4.0 (2026-11-06)

### Changed

- **Agent coordination is opt-in per repository**: turn it on or off from the project's right-click menu. Off, Overseer sends no wake-ups or relays and hides Brief sub-worktrees…, Make overseer session, N new, check-ins and the Overseer badge. Repositories that already used it stay on
- **No more pi-intercom or Bun**: Overseer hands its messages to agents through Tern, so wake-ups and briefs reach any agent CLI, and omp agents' messages go through a mailbox in the repository's Git directory
- An agent can no longer wait for another agent's answer; replies arrive as new messages
- pi-intercom can be uninstalled if nothing else uses it

## 2.3.3 (2026-11-06)

### Added

- **One-line install**: `tern plugin install github.com/mmnavarr/overseer`, no clone; `--force` updates it

### Changed

- A shorter README led by an animated tour; the full reference moved to AGENTS.md, with contributing notes and issue forms

### Fixed

- Coordination with Worktrunk 0.81, which renamed the fields for a worktree's commit and ahead/behind counts: parent-moved notices, finished-with-PR relays and tooltip counts work again ([#4](https://github.com/mmnavarr/overseer/issues/4))

## 2.3.2 (2026-11-06)

### Fixed

- ⌘T in a worktree's session follows Settings › New tabs and splits open: with Agent chosen it starts your agent in the worktree instead of a shell; thanks to [@sinkr](https://github.com/sinkr) ([#2](https://github.com/mmnavarr/overseer/pull/2))

## 2.3.1 (2026-11-05)

### Fixed

- Worktree creations and deletions no longer get stuck on Creating or Deleting: Overseer restarts its tick when it's more than 5 s late and logs `tick restarted`
- The Projects panel keeps following you while Tern has paused Overseer's timers, and finished jobs wrap up meanwhile
- Fewer pauses: the panel redraws only on changes and every 5 s, and reads the window's panes, tabs and agents once per draw; a draw that comes close to Tern's limit logs where its time went

## 2.3.0 (2026-11-04)

Requires Tern 0.9.9

### Added

- **Sub-worktrees**: a worktree can own others, nested under its row with tree lines and a ▾ N badge that folds them. Agents create them with the overseer-subworktree skill; Move under… and Make top-level rearrange them, and deleting an owner asks about its sub-worktrees
- **Coordination** between a worktree's sessions and its sub-worktrees': family news before each prompt, the overseer_family tool for messages, wake-ups when a sub-worktree's agent waits, fails or opens a pull request, and Brief sub-worktrees…
- **Operation log**: every creation, deletion, brief and relay with when, how long and how it ended; Show Overseer's operation log in the palette
- A new worktree shows while it's made: Creating with its time and step, and Needs you? when setup asks something or goes quiet for a minute
- omp gets Overseer's skill, rule and extension by itself: Overseer links its `overseer-omp` package into omp each time it loads
- The `overseer-worktrees` omp rule points agents that type a raw worktree command at the skill
- Worktrees removed outside Overseer show as Worktree gone while their session is still open

### Changed

- The panel uses Tern's own buttons, badges, cards and fields, and Tern's sans face for names and labels
- Right-click menus have icons and sections
- Delete worktree deletes a clean worktree at once, and lists uncommitted changes before Force delete; branches are always kept
- Close session closes without asking
- Loading, empty and error states are designed, with Refresh and Retry
- Shorter tab names: a GitHub pull request tab reads `#123 title`
- Tab states show as Done and Failed badges that a long name can't squeeze out

### Fixed

- Projects no longer fails on the temporary worktrees `fallow audit` creates

## 2.2.0 (2026-10-28)

Requires Tern 0.9.6

### Added

- **Agents that need you stand out**: a yellow ? when one asks you something, and a green check or red ! when one finished or failed while you were elsewhere
- **Remove project** on a project's right-click menu; adding the repository again brings back its names and Ice Box

### Changed

- Ticket and pull request links open in a tab of their own
- Overseer no longer reloads itself: Tern 0.9.6 pauses an overrunning hook for a moment instead of switching it off
- Processes start at once instead of one per timer callback

## 2.1.0 (2026-10-27)

### Changed

- Overseer reloads itself, at most every 30 s, when Tern switches part of it off after a slow callback; clicks, commands and tab changes only queue their work
- Callbacks of 30 ms or more are logged

### Fixed

- Forms no longer hang on Returning to Projects… or Working…, and a new worktree is never launched twice
- A finished job cut short at the wrong moment is no longer reported as failed

## 2.0.1 (2026-10-13)

### Fixed

- Projects no longer freezes, or answers clicks with `Nothing handles "…" here`, while Tern is busy: each background command starts in a callback of its own

## 2.0.0 (2026-10-09)

### Changed

- **One Projects panel per window**, following you to whichever tab you're on, instead of one per worktree session
- The width you drag it to applies to every tab and is remembered; it starts at 30%
- Forms move with the panel
- ⌘⌥⇧P shows the panel, or hides it when it has focus; the command is now Show or hide Projects
- Closing a tab's last terminal closes the tab, and the panel moves to the next one
- Close session moves the panel out first; if Tern closes the panel's session, it reopens in the next tab you see
- Each tab switch animates briefly and resizes both tabs' terminals, and in a top-and-bottom split the panel sits beside the top half
- Nothing to do when upgrading: the first run keeps one of your open panels and closes the rest

## 1.10.2 (2026-10-08)

### Changed

- Slightly smaller type across the panel and forms, a smaller Projects heading, and no divider under the header

## 1.10.1 (2026-10-08)

### Added

- First public release: projects and Worktrunk worktrees with a Tern session per worktree, agent activity, pull request and Linear ticket badges, background creation and deletion, the Ice Box, ticket worktrees from Carly, and Visualize PR
- Ticket links use Linear's official logo mark
