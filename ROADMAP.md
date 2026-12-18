# Roadmap

The checklist for what comes next. Each item links its issue, where the details and sub-steps live; tick the
box here when the issue closes. Milestone: [0.4.0](https://github.com/ric-dg/csw/milestone/1).

## Decided

- **2026-12-18: csw stays shell.** `csw` (POSIX sh) for Linux, macOS, WSL and BusyBox; `csw.ps1` for native
  Windows. A rewrite in Go or Rust (#19) is parked until keeping the two scripts in step costs more than it.
- **Unix first.** A feature lands in `csw` first. `csw.ps1` follows in the same release when it applies to
  Windows; macOS-only work (the Keychain) has no Windows part. The parity table below records any gap.

## 0.4.0: settings, detailed view, dashboard

Ideas from [claude-swap](https://github.com/realiti4/claude-swap) (MIT), fitted to csw.

- [ ] Split the source into modules, built into the single `csw` file (see Structure below)
- [ ] #13 `csw config`: one settings file and command
- [ ] #14 Detailed view: coloured bars, plan, login expiry, per-model rows, pace
- [ ] #15 The picker as a live dashboard
- [ ] #16 macOS Keychain logins
- [ ] #17 Auto-switch controls: weekly line, disable/enable, cooldown

## Later

- [ ] #18 Running sessions per account
- [ ] #19 One codebase for all three systems (parked, see Decided)

## Windows parity

| Feature | csw | csw.ps1 |
|---|---|---|
| 0.3.1 and earlier | yes | yes |
| #13 config | planned | planned |
| #14 detailed view | planned | planned |
| #15 dashboard | planned | planned |
| #16 Keychain | planned | n/a (macOS only) |
| #17 auto controls | planned | planned |

## Structure (planned)

```
src/sh/       NN-name.sh: header+help, helpers, accounts, links, http, refresh, usage, render, config, commands, main
src/ps1/      the same split for csw.ps1
tools/build   concatenates src/ into csw and csw.ps1 (no other change; header and help stay first)
```

`csw` and `csw.ps1` stay committed and stay one file each, so the installers, release checksums and the
`claude` fast path do not change. CI runs `tools/build` and fails if the committed files differ.
