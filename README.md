<div align="center">

<h1><img src="docs/images/logo-640.png" alt="Overseer" width="320"></h1>

**Mission control for parallel agent work.**

[![License: MIT](https://img.shields.io/github/license/swkang-ridi/overseer)](LICENSE)
![macOS](https://img.shields.io/badge/platform-macOS-lightgrey)
[![Tern 0.9.15+](https://img.shields.io/badge/Tern-0.9.15%2B-blue)](https://docs.stencil.so/tern/)

One panel for every branch you have in flight: its worktree, its agents, its pull request and its ticket.<br>
Click a row and you're in that branch's own workspace.

<img src="docs/images/tour.png" alt="A tour of Overseer: the Projects panel with an agent asking a question, sub-worktrees folding and unfolding, a sub-worktree's agent at work, the right-click menu, and Visualize PR" width="900">

</div>

---

This is a fork of [mmnavarr/overseer](https://github.com/mmnavarr/overseer). Its panel lists only the worktrees Overseer created, and it installs and updates from this repository.

Running five agents on five branches means five checkouts, a pile of terminals, and losing track of which agent is stuck waiting for you. Overseer is a [Tern](https://docs.stencil.so/tern/) plugin that keeps them all in one panel.

- **One session per worktree.** Each branch gets its own Tern session with its own tabs and agents. Switching is one click.
- **See every agent at a glance.** Working, waiting for you, finished or failed, right on the row.
- **Sub-worktrees.** When an agent splits a task into one branch per fix, the fixes nest under the task, and their agents keep each other informed.
- **PRs and tickets on the row.** GitHub PR state and the Linear ticket, one click away.
- **Quiet worktrees.** Creation and deletion run through [Worktrunk](https://worktrunk.dev) in the background, hooks and all.
- **Visualize PR.** Draws a pull request with [PR Lens](https://prlens.dev): architecture, data flow and a walkthrough, for review.

### Works with your agents

| | Any agent CLI | [omp](https://omp.sh) |
|---|:-:|:-:|
| Sessions per worktree, status on every row, PRs and tickets | ✓ | ✓ |
| Overseer's wake-ups and briefs, with agent coordination on | ✓ | ✓ |
| Agents started from a ticket, Visualize PR, sub-worktrees made by agents | | ✓ |
| Family news before each prompt, agents messaging each other | | ✓ |

Claude Code, Codex, Gemini, Aider and others get the panel, their status and Overseer's messages; omp unlocks the rest. Nothing else to install.

## Install

Run this in any terminal:

```sh
tern plugin install github.com/swkang-ridi/overseer
```

That's it. Tern downloads Overseer into its own plugins folder and loads it; no clone, no build. Press <kbd>⌘</kbd><kbd>⌥</kbd><kbd>⇧</kbd><kbd>P</kbd> to open Projects.

**You'll need** macOS, [Tern](https://docs.stencil.so/tern/) 0.9.15 or later, and [Worktrunk](https://worktrunk.dev) (`brew install worktrunk`; tested with 0.40 and 0.81). These are optional and add features:

| Add | To get |
|---|---|
| [GitHub CLI](https://cli.github.com) (`gh`), signed in | PR badges, Visualize PR |
| [Linear CLI](https://github.com/schpet/linear-cli) (`linear`), signed in | Ticket links |
| [omp](https://omp.sh) | Ticket agents, Visualize PR, sub-worktrees made by agents, agents messaging each other (Overseer sets up its omp side itself) |

**Update** with `tern plugin install github.com/swkang-ridi/overseer --force`. **Uninstall** with `tern plugin remove overseer` (and `omp plugin uninstall overseer-omp` if you use omp).

## Use it

1. **Show Projects** with <kbd>⌘</kbd><kbd>⌥</kbd><kbd>⇧</kbd><kbd>P</kbd>.
2. **Add a repo** with **+** in the panel's header. With Tern connected to a [remote host](#projects-on-another-machine), it can be one there.
3. **Open a worktree** by clicking its card, then click one of its sessions to jump to it.
4. **Start a new one** with **+** next to a project: on a new branch, a branch that already exists (yours, or a teammate's on the remote), or an open pull request. The panel lists these and the sub-worktrees agents make under them. For a worktree made outside Overseer, right-click the project → **Add existing worktree…**.
5. **Keep your Mac awake** with the coffee button after ↻ in the panel's header: click to toggle **On** / **Off**, or right-click for **While agents work** (uses `caffeinate -i -s`, so lid-closed works while plugged in).
6. **Drag a project** up or down to reorder the projects, and group them with **Move to group…** on a project's right-click menu.
7. **Right-click** a worktree or project for everything else, such as the order of a project's worktrees, and open **Settings** with the cog next to Projects: the Ice Box, whether deleting a worktree also deletes its merged branch, whether rows show their PR number, keeping your Mac awake, each project's base branch, Linear workspace and agent coordination, your GitHub and Linear sign-ins, and the changelog.

<table>
<tr>
<td width="50%"><img src="docs/images/panel.png" alt="The Projects panel with sub-worktrees, agent states and PR badges"></td>
<td width="50%">

| You see | It means |
|---|---|
| ● small, grey | Session open |
| ◔ turning ring | Agent working |
| ● pulsing amber · red | Setup creating the worktree · deleting it |
| ? in an amber circle | Agent waiting for you |
| ✓ in a green · ! in a red circle | Agent finished · failed while you were away |
| ○ hollow | No session yet |
| 5m · 2h · 5d | How long ago the session's agent last finished |
| **✱** amber | Uncommitted changes |
| ⌄ · › | Click to collapse · expand the worktree; a number beside it counts its sub-worktrees |
| **Creating** | Setup running; **Needs you?** if it's asking something |
| 🧊 | Parked in the Ice Box |
| PR icon · Linear logo | The branch's PR state (with its number, if turned on in Settings) · its ticket |
| **+4** · **1 PR** | The worktree has several PRs, from its branch and others it had checked out · one, from another branch; click to list them |

</td>
</tr>
</table>

<img src="docs/images/context-menu.png" alt="Right-click menu on a worktree" width="456">

### Start work from a ticket

Ask Tern's assistant:

> Create an overseer worktree for ENG-123

You get the branch, its session and an omp agent already reading the ticket.

## Sub-worktrees

A task's worktree can own the worktrees of its sub-tasks. Agents create them for you, or use **Create sub-worktree…** or **Move under…** on a worktree's menu. Each has its own session, PR and ticket, nested under the task; the chevron beside its name folds them.

Turn on **agent coordination** from a project's right-click menu and their agents stay in touch: the task's agent is woken when a sub-task's agent needs an answer, fails or opens a PR, and sub-tasks hear when the task's branch moves. omp agents also hear their family's news before every prompt and can message each other. Messages only inform; they never trigger actions. It's off until you turn it on, per repository.

## Projects on another machine

Connect Tern to the machine (**Add remote host…**), then add a repository there with **+** in the panel's header. Add its worktrees with **Add existing worktree…** on the project's menu; clicking one opens a session on that machine. Overseer reads them over `ssh`, so `ssh <host>` has to work without asking for a password. The machine needs only `git`. **Delete worktree** works there too; it asks first when a program still runs in the worktree, such as a training started with `nohup`. Create worktrees there yourself for now.

Work handed off to that machine's Tern shows by itself too: start a session there with an agent in a worktree of the project, for example `tern new session --cwd <worktree> -- claude`, and the worktree appears with that session, whatever its agent is doing. A training or other job an agent left running there, also with `nohup`, keeps the worktree marked **Running** until it ends; hover the row to see the command.

## Visualize a PR

Right-click a worktree with a pull request → **Visualize PR**. omp draws the PR with [PR Lens](https://prlens.dev) on your Mac and opens the diagrams in a browser tab: an architecture view, a data flow when there's a sequence to follow, and a walkthrough. It's read-only: the agent can't push, comment or edit anything, and nothing is published.

## How it works

```mermaid
flowchart LR
    you(["You"]) --> panel["Projects panel"]
    panel -- "create / remove" --> wt["Worktrunk"]
    wt --> trees[("git worktrees")]
    panel -- "one session each" --> sessions["Tern sessions"]
    sessions --> agents["omp · claude · codex · …"]
    panel -. "PR state" .-> gh["GitHub"]
    panel -. "tickets" .-> linear["Linear"]
```

Worktrunk owns the worktrees, Tern owns the sessions, and Overseer deletes a branch only when you turn on **Delete merged branches** in Settings, and then only a merged one.

## Troubleshooting

- **"Worktrunk (wt) was not found".** Run `brew install worktrunk`. Overseer looks on Tern's PATH, then in `/opt/homebrew/bin`, `/usr/local/bin`, `~/.bun/bin` and `~/.local/bin`.
- **Slow or busy in a large repository.** Run `git config core.fsmonitor true` and `git config core.untrackedCache true` in it. Overseer checks every listed worktree's status, and this lets Git skip reading every file.
- **No PR badges.** Sign in with `gh auth login`. Badges only show for repositories whose `origin` is on GitHub.
- **No ticket links.** Sign in with `linear auth login`, or pick a workspace for the project in Settings. The branch name needs a ticket ID such as `ENG-123`.
- **A new worktree says "needs you?".** Setup is asking a question, usually a Worktrunk hook approval. Click the row, or **Answer** on its notification, to answer it.
- **Agents in a task don't hear from each other.** Turn on **agent coordination** from the project's right-click menu. omp sessions started before Overseer linked its omp side need `/new`.
- **Anything else.** **Show Overseer's operation log** in the command palette shows what Overseer did and how it ended, newest first, over the tab you're in. If that doesn't explain it, [open an issue](https://github.com/mmnavarr/overseer/issues/new/choose) with your Tern and Worktrunk versions.

## Contributing

Bug reports and pull requests are welcome. Please [open an issue](https://github.com/mmnavarr/overseer/issues/new/choose) before starting on a feature, so we can check it isn't already there or planned. [CONTRIBUTING.md](CONTRIBUTING.md) covers setup and the checklist; [AGENTS.md](AGENTS.md) is the full reference to how Overseer works.

## Credits

Built on [Tern](https://docs.stencil.so/tern/), [Worktrunk](https://worktrunk.dev) and [omp](https://omp.sh). PR icons from [Primer Octicons](https://primer.style/octicons/); Visualize PR draws with [PR Lens](https://prlens.dev); the ticket icon is [Linear's logo mark](https://linear.app/brand), a trademark of Linear Orbit, Inc. See [CHANGELOG.md](CHANGELOG.md) for releases and [LICENSE](LICENSE) (MIT).
