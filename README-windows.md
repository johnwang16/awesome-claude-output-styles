# Windows install

[`install.ps1`](install.ps1) is a PowerShell port of the repo's `install.sh` —
no WSL, Git Bash, curl or python3 needed. PowerShell 5.1 (the one already on
every Windows box) or pwsh 7 is enough.

For what the styles are and which to pick, see the main [README](README.md).
This file covers only the Windows installer.

## Install

```powershell
irm https://raw.githubusercontent.com/smixs/awesome-claude-output-styles/main/install.ps1 -OutFile install.ps1
.\install.ps1 eli15        # one style, installed and activated
.\install.ps1 -All         # all 19, plus /style and style-maker
```

Then restart Claude Code (or `/clear`) — styles only load at session start. A
single named style is already selected; after `-All`, pick one with `/style` or
`/config` → **Output style**.

> **`irm … | iex` does not work here.** `Invoke-Expression` cannot pass
> arguments to a script, so `-All`, `-Enforce` and every other flag are
> silently dropped and nothing installs. Download the file first, as above.

> **Blocked from running?** Under a Restricted execution policy, use
> `powershell -ExecutionPolicy Bypass -File .\install.ps1`. If Windows marked
> the download as coming from the internet, `Unblock-File .\install.ps1` clears
> it.

## Flags

| PowerShell | `install.sh` | What it does |
|---|---|---|
| `.\install.ps1 <style> [<style>…]` | `<style>` | Install styles. Exactly one → it is also activated. |
| `-All` | `--all` | Every style, plus `/style` and the style-maker skill. Activates nothing. |
| `-List` | `--list` | Print available style names and exit. Writes nothing. |
| `-Body <style>` | `--body <style>` | Print the style body without frontmatter, for Codex, Cursor, Windsurf, `AGENTS.md`. |
| `-Enforce` | `--enforce` | Also install the per-turn reminder hook, so the voice never fades. |
| `-Help`, `-h` | `-h`, `--help` | Usage. |
| `-ClaudeDir <path>` | `CLAUDE_DIR=` | Install target. Default: `$env:CLAUDE_DIR`, else `~\.claude`. |
| `-Repo <owner/name>` `-Ref <branch>` | `RAW=` | Install from a fork or branch. `$env:RAW` also works. |

`style-maker` and `style-command` install by name, like any style.

Run it from a clone of this repo and it installs the files sitting next to it
instead of downloading — useful for testing a style edit before pushing it.
The banner says which source is in use.

```powershell
.\install.ps1 -Body caveman > AGENTS.md
.\install.ps1 -All -Repo johnwang16/awesome-claude-output-styles -Ref windows-installer
```

## The `-Enforce` hook

Claude Code re-injects a per-turn style reminder for its **built-in** styles
only, so a custom voice fades over a long session. `-Enforce` writes
`~\.claude\hooks\style-reminder.ps1` and registers it under
`hooks.UserPromptSubmit` in `settings.json`. It is a translation of
[`hooks/style-reminder.sh`](hooks/style-reminder.sh) with one fix: the shell
version reads only the user `settings.json`, so it misses a style set in a
project's `.claude\settings.local.json`. The PowerShell version walks the real
precedence chain — project-local, then project, then user.

The hook stays silent for `default` and the built-ins, so there are never
double reminders. Registration is idempotent; rerunning `-Enforce` leaves
`settings.json` untouched. Remove it by deleting its entry from
`hooks.UserPromptSubmit`.

It runs under `powershell.exe` with `-ExecutionPolicy Bypass`, because 5.1 is
present on every Windows machine and pwsh may not be.

## What it does that `install.sh` doesn't

- **`settings.json` is copied to `settings.json.bak` before any edit**, and an
  unparsable one is refused outright rather than overwritten. Note the backup
  is written once and never replaced, so it holds the state from the *first*
  run, not the most recent one.
- **`-Ref` and `-Repo` reject `..` path segments.** `[System.Uri]` collapses
  dot-segments before a request is sent, so an unvalidated ref like
  `../../someone/else/main` would walk out past owner/repo and silently install
  from a different repo. Style names are restricted to
  `[A-Za-z0-9._-]` for the same reason — they become filenames under
  `~\.claude`.
- **Windows JSON handling.** Writes BOM-less UTF-8, because `Set-Content
  -Encoding UTF8` emits a BOM on 5.1 that some parsers reject; and serializes
  with `-Depth 100`, because 5.1 defaults to 2 and would silently replace your
  existing `hooks.UserPromptSubmit[].hooks[].command` with the string
  `@{hooks=System.Object[]}`.

## What gets installed

```
~\.claude\
  output-styles\<style>.md
  commands\style.md              (with -All or `style-command`)
  skills\style-maker\SKILL.md    (with -All or `style-maker`)
  hooks\style-reminder.ps1       (with -Enforce)
  settings.json                  outputStyle, and the hook registration
  settings.json.bak
```

Uninstall by deleting the files above and removing `outputStyle` plus the
`style-reminder.ps1` entry from `settings.json`.
