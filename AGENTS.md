# AGENTS.md

Notes for coding agents. People: see CONTRIBUTING.md (same rules, more detail).

- Edit `src/sh/*.sh` and `src/ps1/*.ps1`, never `csw` or `csw.ps1` directly. Then `sh tools/build.sh`.
  Same file names on both sides; a change to behaviour, a message or the data layout goes in both.
- Checks (all must pass; CI runs them): `sh tools/build.sh --check`,
  `shellcheck csw install.sh tests/*.sh tests/fakes/* tools/*.sh`, `SHELLS="dash bash" sh tests/run.sh`
  (about 3 minutes; output is long, keep it in a file), `sh tests/upstream-values.sh`.
  Windows: `pwsh -NoProfile -File tests\run.ps1 -Work C:\some\fresh\dir` (not on a RAM disk: junctions fail there).
- Never put a token on a command line; logins change only under Claude Code's locks (`refresh()`).
- POSIX sh plus `local`: no bashisms. Hot paths avoid forks (set globals, builtins, one jq per batch).
- `csw.ps1` stays ASCII-only and Windows PowerShell 5.1 compatible.
- New behaviour gets a test in `tests/run.sh` (and `tests/run.ps1`); user-facing changes go in CHANGELOG.md.
