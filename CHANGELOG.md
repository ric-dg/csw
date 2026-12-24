# Changelog

All notable changes to csw. Format: [Keep a Changelog](https://keepachangelog.com/en/1.1.0/);
versions follow [Semantic Versioning](https://semver.org/).

## [Unreleased]

## [0.3.3] - 2026-12-24

### Changed
- `csw ls` names a failed name lookup: "usage unavailable (DNS: cannot resolve
  api.anthropic.com)" instead of "network or rate limit", so a machine-side DNS problem
  (such as a stale negative entry in the macOS DNS cache) is not mistaken for the
  service. Detected from curl's exit code 6, and on Windows from .NET's lookup error;
  with wget the general message stays.

## [0.3.2] - 2026-12-23

### Fixed
- Accounts whose login Claude Code moved into the macOS Keychain (deleting
  `.credentials.json`) showed as "not logged in" (#16). csw now reads a Keychain login:
  `csw ls` shows its usage, `best` and auto-switch consider it, and an expired login is
  refreshed under Claude Code's locks and written back as Claude Code does (hex on
  `security -i`'s stdin, never argv), then read back to check. A write that does not
  stick keeps the server's reply in `.refresh-reply.*.json`, as for files. `csw doctor`
  shows `login:keychain`; `csw rm` also removes the account's Keychain item.
  `CSW_KEYCHAIN=0` turns it off.
- `~/.claude/rules/` (user rules) and `keybindings.json` are now shared like the other
  items: before, an account never saw the user's rules. `csw relink` (or the next
  `csw run`) adds the links to existing accounts.
- The daily upstream check now updates the copied Claude Code values in `csw.ps1` too
  (it only patched `csw` before).

### Changed
- The source is split by topic under `src/sh/` and `src/ps1/` (same file names on both
  sides); `tools/build.sh` joins them into the single `csw` and `csw.ps1`, which stay
  committed and installed as before. CI fails if they differ from what `src/` builds.

## [0.3.1] - 2026-12-18

### Fixed
- `csw doctor` no longer reports Claude Code's own logs and caches (written 644 inside an
  account folder) as readable by others: a file in a 700 folder is out of their reach. It
  checks the csw folders and the accounts in them, and every login file, and names the
  first one at fault.
- Linking an account that already has its own `projects` (or `todos`, `plans`, ...) folder
  merges it into the shared one, so its conversations show up in every account. Before,
  the folder was set aside under `.unshared/` and its sessions disappeared from `/resume`.
  Nothing is overwritten. An identical file is dropped. A clashing one is kept aside and
  named in a warning and in `csw doctor`.
- `csw rm` no longer deletes what was set aside: it moves `.unshared/` to
  `~/.local/state/claude-accounts/removed/NAME.DATE`. Removing the current account
  clears the current choice (sh).
- A token reply without a usable token (empty, or an error with HTTP 2xx) is never saved
  as the login (sh). If saving fails after the server rotated the refresh token, the reply
  is kept in the account folder, and a warning says where.
- Merging an account's own prompt history takes Claude Code's history lock and redoes the
  merge if the file grew meanwhile, so a running session's prompt is not lost. A
  symlinked `~/.claude/history.jsonl` is written through, not replaced.
- `csw doctor`'s check for files others can read works on macOS and BSD. `find -perm /077`
  is GNU only, and the error was hidden.
- A link that points somewhere other than the shared copy, or nowhere, no longer counts
  as shared. `csw doctor` reports it and `csw relink` repoints it.
- The picker's footer line can no longer be picked as an account after a reload.
- Readings are written to a temp file and renamed, so two `csw ls` at once never read
  half of one. Temp files a killed csw left (they hold tokens) are cleaned up.
- Windows: the `claude` function's fast path also checks that the prompt history is
  shared, as sh and fish do.

### Changed
- Auto-switch asks only the current account's usage on start (one request, not one per
  account). It asks the others only when switching, reusing readings under 30 s old.
  Before, every account was asked twice.
- `csw ls` reuses the local model's answer (`local-llm status`) for the reading TTL
  instead of probing Ollama each time: about 330 ms faster per `ls` when local-llm is
  installed. "Nothing reachable" is not reused.
- The `ls` footer works out the UTC time from the local time and offset: one `date` call,
  not two.
- `tools/bench.py` times the hot paths against the test fakes.

## [0.3.0] - 2026-12-18

### Added
- Native Windows support: `csw.ps1` (PowerShell 7 and Windows PowerShell 5.1) with a
  `csw.cmd` shim for cmd.exe, and `install.ps1` (SHA-256-verified release download,
  optional profile function, PATH entry and cmd `claude` macro). Same commands and data
  layout as the `sh` version; shared history uses directory junctions, so no admin
  rights or Developer Mode are needed. `csw init pwsh|cmd` prints the `claude` function
  or doskey macro. Tests: `tests/run.ps1`.
- Releases now also carry `csw.ps1`, `csw.cmd`, `install.ps1` and `csw-windows.sha256`.
- Local-model accounts: `csw add NAME --local [URLS]` runs Claude Code on Ollama through
  `local-llm code`, with the same shared history, no login and no usage limits; `csw ls`
  shows the model that answers. `csw local NAME [URLS|--auto]` shows or changes its
  servers (comma-separated `http(s)://host[:port]`, checked).
- `csw doctor` names every shared item an account does not link, and reports a `claude`
  function copied from an older `csw init` (in `.bashrc`, `.zshrc`, `.profile`, `.shrc`
  or fish's `functions/claude.fish` / `conf.d/csw.fish`).
- CI also runs the test suite on macOS (BSD userland).
- `csw doctor` on Windows reports a `claude` function in the PowerShell profile copied from
  an older `csw init pwsh`. On macOS it notes, for an account without a login file, that
  Claude Code keeps logins in the Keychain unless it falls back to `.credentials.json`.
- README: macOS works when Claude Code stores logins in `.credentials.json` (its plaintext
  fallback), not with Keychain logins.

### Fixed
- The prompt history (`history.jsonl`: up-arrow and ctrl-r in Claude Code) was not shared
  when `~/.claude` had none yet: each account then kept its own. csw now creates the shared
  file, and `csw relink` or the next `csw run` merges each account's own copy into it (time
  order, exact duplicates once) and keeps that copy under `.unshared/`. The `claude`
  function from `csw init` hands an account with an unshared history to `csw run`, which
  re-links it: re-run `csw init` (or the installer) to get that check.
- The installer took any mention of `claude-accounts` (a comment, a `claude-NAME`
  function) for an existing csw setup and then never offered the `claude` function. Only a
  `csw init` call, its output, or a definition of `claude` itself counts now.
- Tests: hermetic against the caller's `CLAUDE_CONFIG_DIR` and `LOCAL_LLM_*`, and
  portable to BSD `stat`.
- Upstream watch: the daily check failed on every Claude Code release since it moved to bytecode
  builds (issue #2): `tools/upstream-values.py` looked for the OAuth settings object,
  which these builds no longer contain. It now also reads the packed string table: token
  URL, beta header and usage path by their shape; csw's client id is confirmed present,
  never picked from other UUIDs. Run-on strings in the table are not taken for new paths.
  Tests on made-up binaries: `tests/upstream-values.sh`.
- Upstream watch: a rate-limited (HTTP 429) usage probe is retried once, then reported as inconclusive
  instead of drift.

## [0.2.0] - 2026-11-13

### Added
- Per-model weekly limits (the usage reply's `weekly_scoped` entries, e.g. "Fable 3%")
  in `csw ls`, `csw watch` and the picker, as a **MODEL 7-DAY** column. It appears
  only when some account has such a limit, and shows `-` for accounts without one.
  Model names come from the reply, so new models show up without a csw update.
- Reset times now show the **date and time** plus the countdown, e.g.
  `Nov 20 04:00 (6d17h)`, rounded to the minute like `/usage`. A footer names the time
  zone with its UTC offset and shows local time next to UTC. `--utc` (for `ls`, `watch`
  and the picker) shows everything in UTC.

## [0.1.0] - 2026-11-13

### Added
- `csw`: shared Claude Code across accounts. Usage table (`ls`, `watch`), fzf picker,
  `use`, `best`, `auto`, `run`, `add`, `login`, `rm`, `relink`, `version`.
- Login refresh using Claude Code's lock protocol, with atomic saves.
- HTTP via curl, GNU wget or BusyBox wget; tokens never in argv (except BusyBox, warned).
- `install.sh`: curl/wget installer with SHA-256 verification, update, uninstall.
- Test suite with fake clients and endpoints (dash, bash, BusyBox ash).
- `csw init sh|fish`: a `claude` shell function that starts Claude with no extra
  process when auto-switch is off (about 0.05 ms overhead, versus about 4 ms through
  `csw run`).
- `csw doctor`: checks dependencies (including jq's features), accounts and file
  permissions.
- `tests/upstream.sh` plus a daily workflow that checks, without credentials, that
  Anthropic's endpoints and Claude Code's constants are unchanged.
- The upstream workflow reads the new values out of Claude Code
  (`tools/upstream-values.py`), patches csw (`tools/apply-upstream.sh`), runs the full
  test suite and opens a pull request for review; anything else opens an issue.
- Release provenance attestations; commit-pinned actions with Dependabot;
  SECURITY.md, CONTRIBUTING.md, issue and PR templates, CODEOWNERS.

### Performance
- Fewer processes: account lookups use globals instead of `$(...)`; one `stat` and one
  `jq` cover all accounts; jq's clock replaces `date`; `/proc/<pid>/comm` is read with
  a builtin. `csw ls` and `csw best` are about 59 % faster; `csw run` about 19 %.
