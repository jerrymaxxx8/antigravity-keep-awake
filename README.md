<div align="center">

# antigravity-keep-awake

**Keeps a Mac from idle-sleeping while Antigravity agents are working, and lets it sleep again as soon as they finish.**

A small command hook for Antigravity, built on macOS's own `caffeinate`.

[![For Antigravity](https://img.shields.io/badge/for-Antigravity-4285F4)](#requirements)
[![macOS](https://img.shields.io/badge/macOS-Apple%20silicon-1f2328?logo=apple&logoColor=white)](#requirements)
[![POSIX sh](https://img.shields.io/badge/POSIX-sh-4EAA25?logo=gnubash&logoColor=white)](prevent-idle-sleep.sh)
[![License: MIT](https://img.shields.io/badge/license-MIT-2da44e)](LICENSE)

**English** · [简体中文](README_zh.md)

[The problem](#the-problem) · [How it works](#how-it-works) · [Install](#install) · [Check it](#check-that-it-works) · [Limitations](#limitations)

</div>

> [!NOTE]
> This project is not affiliated with or endorsed by Google. Antigravity is a Google product. This repository contains only a hook script and its installer.

## The problem

When you leave a Mac alone while an Antigravity agent is running a long task, macOS can go to idle sleep after a while. The agent stops mid-task until you come back.

Keeping the Mac awake all the time fixes that but wastes power when nothing is running. This hook keeps it awake only during agent turns.

| | Without the hook | With the hook |
| :-- | :-- | :-- |
| Agent running, nobody at the Mac | Idle sleep can pause the task | Idle sleep is blocked; the display still turns off |
| Several conversations at once | n/a | One shared `caffeinate` until the last one finishes |
| Turn ended, background tasks still running | n/a | Stays awake until they finish |
| No agent running | Normal sleep | Normal sleep; nothing of this hook keeps running |
| Cost per hook call | n/a | 11–24 ms measured, including process start |

## How it works

<p align="center"><img src="docs/assets/how-it-works.svg" alt="Flow: when an agent turn starts the PreInvocation hook starts one shared caffeinate -i; when the turn ends the Stop hook keeps it if background tasks are still running, or releases it after the last conversation; caffeinate also exits with Antigravity and after one hour at most" width="100%"></p>

Antigravity runs the commands listed in `~/.gemini/config/hooks.json` at points in an agent's turn and passes them a JSON description of the conversation on stdin. This project adds one entry that calls `prevent-idle-sleep.sh`:

- **`PreInvocation`.** Records the conversation as active and makes sure one `caffeinate -i` is running for this Antigravity process. If it is already running and fresh, the hook writes nothing and starts nothing.
- **`Stop`.** Marks the conversation as finished, unless Antigravity reports background tasks still running (`fullyIdle: false`). A turn you cancel yourself is always released. When no conversation is left, the hook stops its `caffeinate`.
- **Safety net.** `caffeinate` is started with `-w` on the Antigravity process and `-t 3600`, so it exits with Antigravity and after an hour at most. While turns keep starting, it is replaced every 30 minutes.
- **AgentHub.** `agy` command-line sessions running inside [AgentHub](https://github.com/jerrymaxxx8/AgentHub) are skipped, because AgentHub already keeps the Mac awake during a session turn.

`caffeinate -i` blocks idle system sleep only. The display sleeps as usual, and closing the lid still puts the Mac to sleep.

State lives in `/tmp/agy-prevent-idle-sleep-<uid>/`, one folder per Antigravity process. Folders left by Antigravity processes that have exited are removed when a later turn ends.

## Requirements

- macOS with `/usr/bin/jq` (recent macOS versions include it). Without it the hook does nothing.
- Antigravity with command hooks in `~/.gemini/config/hooks.json`.
- Checked on macOS 27.2.1 (Apple silicon) with the Antigravity app 2.39.0. The script also handles the Antigravity IDE and the `agy` CLI, but those were not checked separately.

## Install

```sh
git clone https://github.com/jerrymaxxx8/antigravity-keep-awake.git
cd antigravity-keep-awake
./install.sh
```

`install.sh`:

1. copies `prevent-idle-sleep.sh` to `~/.gemini/config/scripts/`;
2. adds a `prevent-idle-sleep` entry to `~/.gemini/config/hooks.json` with `jq`, keeping every other hook as it is;
3. backs up any file it changes as `<file>.bak-<time>`.

It is safe to run again. If nothing changed, it says so and touches nothing. New conversations pick the hook up; restart Antigravity if one is already open.

[`hooks.example.json`](hooks.example.json) shows the entry it adds, if you prefer to edit `hooks.json` by hand.

## Check that it works

Start a task in Antigravity, then run:

```sh
pmset -g assertions | grep -A1 caffeinate
```

While the agent is working you should see `PreventUserIdleSystemSleep` held by `caffeinate`. It disappears once the last turn has ended.

## Uninstall

```sh
./uninstall.sh
```

It removes the `prevent-idle-sleep` entry from `hooks.json` (after a backup), stops the `caffeinate` this hook started, and deletes the installed script.

## Tests

```sh
sh tests/test.sh
```

Run it from a normal terminal, not from inside AgentHub, where the hook skips `agy` sessions by design. It covers the cold start, the no-write fast path, shared use by two conversations, `fullyIdle`, cancellation, malformed input, a standalone `agy` session and the AgentHub skip. It starts and stops its own `caffeinate` and ends with `ALL_TESTS_PASSED`.

## Limitations

- **Idle sleep only.** Closing the lid still sleeps the Mac. For closed-lid use see [amphetamine-guard](https://github.com/jerrymaxxx8/amphetamine-guard).
- **One-hour limit without new turns.** `caffeinate` is renewed only when a turn starts. If background tasks run for over an hour after the last turn began, it expires and normal sleep rules apply again.
- **Relies on Antigravity's hook input.** It reads `conversationId`, `fullyIdle`, `terminationReason` and the transcript path. If Antigravity changes these fields, the hook falls back to safe defaults but may release too early.
- **AgentHub detection** matches the process names `AgentHub.app` or `JustSessions` up to five parent processes above the hook.

## Files

```
prevent-idle-sleep.sh   the hook
install.sh              copy the hook and add it to hooks.json
uninstall.sh            remove both and stop its caffeinate
hooks.example.json      the hooks.json entry, for manual setup
tests/test.sh           behavior tests
docs/assets/            diagrams for this README
```

## License

[MIT](LICENSE)
