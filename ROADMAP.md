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

- [x] Split the source into modules, built into the single `csw` and `csw.ps1` (see Structure below)
- [ ] #13 `csw config`: one settings file and command
- [ ] #14 Detailed view: coloured bars, plan, login expiry, per-model rows, pace
- [ ] #15 The picker as a live dashboard
- [x] #16 macOS Keychain logins (0.3.2)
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
| #16 Keychain | 0.3.2 | n/a (macOS only) |
| #17 auto controls | planned | planned |

## Structure

```
src/sh/       00-header 10-helpers 20-accounts 30-shared 40-http 50-refresh 60-usage 70-display 75-local
              80-run 81-pick 82-init 83-doctor 90-main (.sh)
src/ps1/      the same names (.ps1)
tools/build.sh   joins src/ into csw and csw.ps1 (name order, one blank line between files)
```

`csw` and `csw.ps1` stay committed and stay one file each, so the installers, release checksums and the
`claude` fast path do not change. CI runs `sh tools/build.sh --check` and fails if the committed files differ.
