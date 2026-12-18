# Changelog

All notable changes to csw. Format: [Keep a Changelog](https://keepachangelog.com/en/1.1.0/);
versions follow [Semantic Versioning](https://semver.org/).

## [Unreleased]

### Added
- Native Windows support: `csw.ps1` (PowerShell 7 and Windows PowerShell 5.1) with a
  `csw.cmd` shim for cmd.exe, and `install.ps1` (SHA-256-verified release download,
  optional profile function, PATH entry and cmd `claude` macro). Same commands and data
  layout as the `sh` version; shared history uses directory junctions, so no admin
  rights or Developer Mode are needed. `csw init pwsh|cmd` prints the `claude` function
  or doskey macro. Tests: `tests/run.ps1`.
- Releases now also carry `csw.ps1`, `csw.cmd`, `install.ps1` and `csw-windows.sha256`.
### Fixed (upstream watch)
- The daily upstream check failed on every Claude Code release since it moved to bytecode
  builds (issue #2): `tools/upstream-values.py` looked for the OAuth settings object,
  which these builds no longer contain. It now also reads the packed string table: token
  URL, beta header and usage path by their shape; csw's client id is confirmed present,
  never picked from other UUIDs. Run-on strings in the table are not taken for new paths.
  Tests on made-up binaries: `tests/upstream-values.sh`.
- A rate-limited (HTTP 429) usage probe is retried once, then reported as inconclusive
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
