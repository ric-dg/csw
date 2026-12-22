# Contributing

Thanks for helping. csw is deliberately small: one POSIX `sh` file, no runtime beyond
`jq` and `curl`/`wget`.

## Where the code lives

Edit `src/`, not `csw` or `csw.ps1`. Each script is split by topic, with the same file
names on both sides (`src/sh/30-shared.sh` and `src/ps1/30-shared.ps1` do the same job):

```
00-header  help text, constants     50-refresh  login refresh, locks     80-run     csw run
10-helpers small helpers            60-usage    usage readings           81-pick    the picker
20-accounts account list, current   70-display  rows, table, best        82-init    the claude function
30-shared  links into ~/.claude     75-local    local-model accounts     83-doctor  csw doctor
40-http    curl / wget                                                   90-main    help, dispatch
45-login   login file or macOS Keychain (sh only: Windows has no Keychain part)
```

`sh tools/build.sh` joins them into `csw` and `csw.ps1` (name order, one blank line
between files). Both are committed, so installs stay one file each; CI fails if they
differ from what `src/` builds. A new topic is a new numbered file.

## Before you open a PR

```sh
sh tools/build.sh    # after editing src/
shellcheck csw install.sh tests/*.sh tests/fakes/* tools/*.sh
tests/run.sh          # needs dash and bash; busybox and fish are used if present
tests/upstream-values.sh   # the Claude Code value reader, on made-up binaries (python3)
```

Both must pass; CI runs the same commands, plus BusyBox ash.

The Windows port (`csw.ps1`, `csw.cmd`, `install.ps1`) is tested on Windows:

```powershell
pwsh -NoProfile -File tests\run.ps1     # pwsh 7 and Windows PowerShell 5.1
```

It behaves like `csw`: when you change a command, a message or the data layout in one,
change the other, and keep `CSW_VERSION` identical (the tests check it). Keep `csw.ps1`
ASCII-only and compatible with Windows PowerShell 5.1, never put a token on a command
line, and never follow a junction when deleting (`Remove-Account`).

## Code conventions

- POSIX `sh` plus `local`, which every supported shell has. No bashisms: CI runs dash
  and BusyBox ash.
- Mind the forks: every `$(...)` and external command costs about 1 ms on slow
  machines. Hot paths (`run`, `ls`, `best`) set globals instead of echoing, use
  builtins, and batch `jq`/`stat` across accounts.
- Never put a token in argv. Pass it through a private file (see `http()`).
- Anything that touches a login file takes Claude Code's locks (see `refresh()`).
- New behaviour needs a test in `tests/run.sh`. The fakes in `tests/fakes/` emulate
  curl, both wgets, `claude` and Anthropic's endpoints, so no network is needed.
- User-facing changes go in `CHANGELOG.md` under *Unreleased*.

## Upstream changes

`tests/upstream.sh` runs daily in CI. When Claude Code changes a value csw copies, a bot
PR updates it. Please check it with a real account (`csw ls`) before merging.
