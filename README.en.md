# GhostBoard

[简体中文](README.md) · **English**

GhostBoard is a **macOS dashboard for AI coding sessions**. Pin a small window above your editor to monitor **Codex, Claude Code and Cursor** side by side. See each task's status, repository, Git branch, working directory, environment label and local ports.

Search for a repository to find all its sessions. Click a row to compare the branch recorded by the coding agent with the branch currently checked out. If a preview opens the wrong project, search for its port number, such as `4173`, to find the associated workspace.

**Local and read-only · No GhostBoard account or API key required · MIT licensed**

| Dark | Light |
| --- | --- |
| ![AI coding sessions in the black and green theme](docs/dark.png) | ![AI coding sessions in the white theme](docs/light.png) |

The screenshots use built-in demo data. The app interface is currently in Simplified Chinese.

## Installation

GhostBoard requires macOS 14 or later and has been tested on Apple silicon.

| What you have | What to do | Developer tools |
| --- | --- | --- |
| A built copy of `GhostBoard.app` | Drag it to Applications and double-click to launch | No Xcode or separate Swift installation needed |
| Source code from GitHub | Follow the steps below to build `GhostBoard.app` | Xcode or the Xcode Command Line Tools with Swift 6 |
| A local copy with your own changes | Run the build script again after editing the source | Same tools as above |

**What does compiling from source do?** The compiler translates Swift code into a program your Mac can run. The build script then bundles the program, icon and app metadata into `GhostBoard.app`. Once built, the app opens directly without repeating these steps.

GitHub's **Code → Download ZIP** gives you the source code. The repository currently includes the source and build script. There is no prebuilt app on the [Releases page](https://github.com/milkfish033/GhostBoard/releases) yet.

### Build from source

Run the following commands in Terminal. If you downloaded the source ZIP, extract it, open the directory containing `Package.swift` in Terminal and start at `swift test`.

```sh
git clone https://github.com/milkfish033/GhostBoard.git
cd GhostBoard
swift test
bash scripts/build-app.sh
open dist/GhostBoard.app
```

The script creates an ad hoc signed `GhostBoard.app` and a `GhostBoard-macOS.zip` archive in `dist/`. macOS may ask for access to locations such as Desktop or Documents. If access is denied, some fields may appear as unknown.

Run `swift run GhostBoard --demo` from the project directory to preview the interface with synthetic data, without reading local sessions. Use `swift run GhostBoard --check` to print aggregate counts by tool without revealing task titles or paths.

## Using the dashboard

- **Sessions (会话)** shows tasks with activity in the past 24 hours and any sessions still running or waiting. Each repository has its own line within a session. A `+N` indicates additional checkouts. Click a session to see the branch, HEAD, environment, ports and evidence for each checkout.
- **Resources (资源)** groups recent sessions by workspace. A session appears under every related checkout. Expand a group to see related sessions and local TCP listening ports. If multiple sessions share a workspace, the port alone cannot tell you which session launched a service.
- **History (历史)** lists recent sessions in chronological order, newest first, with up to 60 entries per tool.

| Action | How |
| --- | --- |
| Search | Press ⌘F to search by task, tool, repository, branch, environment or port. Separate terms with spaces to match all of them, e.g. `codex main`. |
| Filter active tasks | Check 仅活跃 in the search bar on Sessions or Resources to show running and waiting sessions. |
| Refresh | Press ⌘R to refresh immediately. The default interval is 8 seconds and can be changed in the settings menu. |
| Pin the window | Press ⇧⌘P or click the pin icon. |
| Change appearance | Use the gear menu to choose black and green, white or the system theme. In a narrow window each repository appears with its branch and environment below the title. |

## Data sources and limitations

| Source | What GhostBoard reads |
| --- | --- |
| Codex | Unarchived top-level sessions in `~/.codex/state_*.sqlite`. Supports `CODEX_HOME`. Uses the session name or the first line of the title. Uses local worktree attachments, patch events and command execution records to identify repositories. Reads the end of each log for activity status. |
| Claude Code | The beginning and end of session logs under `~/.claude/projects` for titles, directories, branches and explicit completion or error signals. |
| Cursor | Global or workspace session indexes in Cursor's local user data and the ends of logs under `~/.cursor/projects`. Git information requires a known working directory. |
| Git | Searches parent directories for `.git` and reads HEAD, branch references and linked worktree metadata. Outside a repository, GhostBoard checks one level down in small project directories. It marks a single candidate with ↳ and does not choose between multiple repositories. |
| Ports | Associates TCP listeners with workspaces using the working directories of processes owned by the current user. Permissions, containers and proxies can hide some listeners. |

Status is inferred from local events. **Completed (已完成) only means the latest turn ended.** Check tests and deployments separately. Log formats may change. If there is too little evidence to determine a status, GhostBoard displays Unknown (未知).

### Sessions spanning multiple repositories

For Codex, GhostBoard lists repositories with successful patch events first, followed by attached worktrees and command directories. The launch directory and recorded branch remain visible in the details. The launch directory is a fallback when no repository can be identified from activity. Search covers all associated checkouts.

Command activity can include reading documentation or running tests. GhostBoard checks the working directory and explicit leading `cd` or `git -C` paths. It never runs those commands or guesses from conversation text, output or branch names. Complex scripts, removed checkouts, subagent activity, missing records and individual log lines over 2 MiB may be missed. Logs are initially scanned in chunks and then read incrementally. The directory index stays in memory.

Claude Code and Cursor use the local directories in the records inspected for each session. Linked worktrees sharing a common Git directory are grouped together. Unrelated repositories with identical names remain separate.

### Environment labels

A label reflects local configuration or a manual annotation. It cannot confirm which server received a request. GhostBoard never infers production from a branch name.

GhostBoard recognizes common environment names in `.env.local` and `.env` in the working directory or repository root. Supported keys include `APP_ENV`, `VITE_APP_ENV`, `NEXT_PUBLIC_APP_ENV`, `ENVIRONMENT`, `NODE_ENV` and `RAILS_ENV`. The details view shows the source of each label.

To override a label, create `~/.config/ghostboard/environments.json`. GhostBoard checks the session ID, absolute working directory and repository root in that order and uses the first match. Use short labels only. Keep passwords, keys and connection strings out of this file.

```json
{
  "/example/app": "TEST",
  "codex:example-session-id": "UAT"
}
```

## Privacy and contributions

GhostBoard reads local records without sending network requests. It leaves coding tools and repositories untouched and cannot switch branches, reassign ports or start and stop services. macOS stores the theme, pin and refresh preferences. Redact sensitive session titles, paths and branch names before sharing screenshots or filing issues.

Built with SwiftUI, AppKit and system SQLite, with no third-party dependencies. The source, pixel art and build script are available under the [MIT License](LICENSE). Contributions and tests using synthetic data are welcome.
