# csw

**One `claude` across several Claude Code accounts.** See every account's 5-hour and
7-day limits at a glance, switch with one key, and keep going in the same
conversations, whichever account you're on.

```
$ csw ls
  ACCOUNT    5-HOUR          RESETS                7-DAY           RESETS                MODEL 7-DAY
* work       ####......  37%  Nov 13 13:09 (2h49m)  #########.  88%  Nov 13 14:59 (4h39m)  Fable 0%      current
  personal   #.........   7%  Nov 13 13:20 (2h59m)  ..........   3%  Nov 20 04:00 (6d17h)  Fable 3%
times in PST (UTC+08:00) · 10:20 here = 02:20 UTC · csw ls --utc for UTC
```

- **A single POSIX `sh` script** (plus a PowerShell port for Windows, see below). Needs `jq` and `curl` or `wget` (optionally `fzf`);
  no Python, no Node, no daemon. Runs on laptops and servers alike: dash, bash,
  BusyBox ash.
- **Shared history, separate logins.** Every account can resume every conversation.
  Each login lives in exactly one place, so switching never copies tokens around.
- **Careful with your logins.** Expired logins are refreshed with Claude Code's own lock
  protocol and saved atomically. Tokens never go on a command line (visible in `ps`),
  and every file csw creates is private (`umask 077`).

> **Disclaimer.** csw is not affiliated with or endorsed by Anthropic. It reads the
> same usage endpoint as Claude Code's `/usage` and refreshes logins with Claude Code's
> public OAuth client. Both are **unofficial** and can change without notice; if they
> do, the limits view and refresh stop working until csw is updated, while switching
> keeps working. Using several accounts must comply with
> [Anthropic's terms](https://www.anthropic.com/legal) and, for work accounts, your
> organisation's policies. You are responsible for how you use it.

## Install

```sh
curl -fsSL https://raw.githubusercontent.com/ric-dg/csw/main/install.sh | sh
# or
wget -qO- https://raw.githubusercontent.com/ric-dg/csw/main/install.sh | sh
```

The installer puts `csw` in `~/.local/bin` (no root). It downloads the latest release
over HTTPS and **refuses to install unless the SHA-256 checksum matches**. Re-run it to
update. Options: `--version X.Y.Z`, `--bin-dir DIR`, `--uninstall [--purge]`.

Prefer to read before running? Download `install.sh`, read it, then `sh install.sh`.
Or skip the installer entirely: csw is one file. Copy
[`csw`](csw) anywhere on your `PATH` and `chmod +x` it.

**Requirements:** Linux, WSL or macOS. Claude Code keeps logins in
`~/.claude*/.credentials.json`, or on macOS in the Keychain (one item per account folder,
`Claude Code-credentials-<hash>`); csw reads either. It reads a Keychain login with the
`security` tool and writes a refreshed one back the way Claude Code does (hex on
`security -i`'s standard input, so no token is ever on a command line), then reads it
back to check. `csw doctor` shows `login:yes` (file) or `login:keychain` per account;
`CSW_KEYCHAIN=0` makes csw read only the files. The test suite runs on macOS in CI. Also a POSIX `sh` with `local` (dash, bash, BusyBox ash, zsh,
mksh), [Claude Code](https://docs.claude.com/en/docs/claude-code/setup), `jq` ≥ 1.6,
and `curl` or `wget`. `fzf` is optional. Anything missing is reported with the install
command for your system.

### Windows (PowerShell / cmd)

Native Windows has its own port, `csw.ps1` (PowerShell 7, also Windows PowerShell 5.1)
with a `csw.cmd` shim so it also works from cmd.exe. Same commands, same data layout
(`%USERPROFILE%\.local\share\claude-accounts` etc.), no `jq`/`curl`/`sh` needed.

```powershell
irm https://raw.githubusercontent.com/ric-dg/csw/main/install.ps1 | iex
```

The installer puts `csw.ps1` and `csw.cmd` in `%USERPROFILE%\.local\bin` (no admin),
verifies their SHA-256 against the release's `csw-windows.sha256`, then asks three
questions (Enter takes the default): add the folder to your user PATH [Y/n], add the fast
`claude` function to your PowerShell profile [Y/n] (not asked when the profile is a link,
e.g. into a dotfiles repo: it prints the line to add instead), and make `claude` run csw
in cmd.exe too [y/N] (a doskey macro in the cmd AutoRun value). Re-run it to update.

For scripts, the switches replace the questions: `-AddToPath`, `-AddProfile`, `-CmdAlias`,
`-NoPrompt` (none of them), plus `-Version X.Y.Z`, `-BinDir DIR`, `-Uninstall [-Purge]`:
`& ([scriptblock]::Create((irm https://raw.githubusercontent.com/ric-dg/csw/main/install.ps1))) -AddToPath -NoPrompt`.
From a clone: `pwsh -File install.ps1 -From .`. Then `csw add work`, `csw ls`, as below.

- Shared history uses **directory junctions** (no admin, no Developer Mode). The
  shared files (`history.jsonl`, `settings.json`, `CLAUDE.md`, `keybindings.json`) become symlinks if
  Windows lets you create them (Developer Mode), otherwise hard links on the same drive.
  A hard link breaks if a program replaces the file instead of writing into it; `csw
  relink` (or the next `csw run`) re-shares it.
- `csw init pwsh` prints the `claude` function (what `-AddProfile` installs); `csw init
  cmd` prints the doskey macro.
- Not ported: the file-permission check of `csw doctor` (your profile folder is already
  private by its ACL), and `jq`'s version check (no `jq`).
- Logins live in `~\.claude*\.credentials.json` on Windows like on Linux, so accounts
  work the same. Account folders from another OS can't be shared over a network drive:
  junctions are local.

## Use
```sh
csw add work          # create an account and sign in (repeat per account)
csw add personal
# make plain `claude` use the current account; the function starts Claude directly
# (no extra process) unless auto-switch is on:
eval "$(csw init sh)"        # in ~/.bashrc, ~/.shrc, ~/.zshrc
csw init fish | source       # in ~/.config/fish/config.fish
```

| Command | What it does |
|---|---|
| `csw` | Interactive picker with every account's limits (fzf; plain menu without it). **Enter** use · **Ctrl-O** use and start Claude · **Ctrl-B** best · **Ctrl-R** refresh |
| `csw ls [--utc]` | Table of 5-hour / 7-day usage with reset date, time and countdown, plus per-model weekly limits (e.g. Fable) when an account has them. Local time with its UTC offset, or UTC with `--utc` |
| `csw watch [SEC]` | The same table, redrawn every SEC seconds (default 120) |
| `csw use NAME` | Make NAME the current account |
| `csw best` | Switch to the account with the most 5-hour room left |
| `csw run [ARGS]` | Start Claude Code with the current account (all ARGS pass through) |
| `csw auto [PCT\|off]` | When Claude starts on an account at ≥ PCT % 5-hour use, switch to the best one first |
| `csw add NAME` / `csw login NAME` | Add an account / sign in again |
| `csw add NAME --local [URLS]` | Add a local-model account: Claude Code on [Ollama](https://ollama.com) through `local-llm code` (from [claude-best-practices](https://github.com/ric-dg/claude-best-practices)), same shared history, no login, no limits. URLS (comma-separated) pin it to those Ollama servers |
| `csw local NAME [URLS\|--auto]` | Show or change a local account's Ollama servers (`--auto`: the order `local-llm` picks); `ls` shows the change at once |
| `csw rm NAME` | Forget an account (asks you to retype the name) |
| `csw relink` | Re-apply the shared-history links |
| `csw init sh\|fish` | Print the fast `claude` function for your shell |
| `csw doctor` | Check dependencies (and jq's version), accounts, their shared links, an outdated `claude` function, and file permissions |
| `csw version` / `csw help` | |

Hit a limit mid-conversation? Exit, run `csw best` (or let `csw auto` do it), then
`claude --continue`: the next account picks up the same conversation.

Out of every account's limits, or offline? A local account keeps you going on your own GPU, in the same history:

```sh
csw add local --local                              # whichever Ollama local-llm finds first
csw add local-mac --local http://127.0.0.1:11434   # or pinned: this machine's own Ollama...
csw add local-pc --local http://127.0.0.1:11435    # ...and a stronger machine's, through an SSH tunnel
csw use local-pc && claude --continue
```

Change one later with `csw local local-pc http://127.0.0.1:11436` (or `--auto`); each URL is `http(s)://host[:port]`.
Another machine's Ollama is best reached through an SSH tunnel (`LocalForward 127.0.0.1:11436 127.0.0.1:11434`):
Ollama has no authentication, so it should not listen on a network.

`csw ls` shows the model that answers instead of usage (`coder @ 127.0.0.1:11435 · no usage limits`);
`csw best` and `csw auto` never switch to a local account. A local model is weaker than Claude: use it for
well-defined work and keep the judgment calls for a Claude account.

## How it works

```
~/.claude/                          shared: projects (conversations, memory), history,
                                    settings, rules, skills, plugins, keybindings, ...
~/.local/share/claude-accounts/
  work/      .credentials.json      its own login (mode 600, dir 700)
             .claude.json           its own account config
             projects -> ~/.claude/projects   (and the other shared items)
  personal/  ...
~/.local/state/claude-accounts/     current account, auto-switch threshold
~/.cache/claude-accounts/           usage readings (reused for 120 s)
```

- `csw run` sets `CLAUDE_CONFIG_DIR` to the current account's folder and `exec`s
  `claude`.
- **Every session in every account:** each account's `projects` links to the shared one, so
  `/resume` in any account lists every conversation (press ctrl+a there to see other
  folders' too). This holds across organizations. A folder an account already had (a
  former standalone config dir, say) is merged into the shared one when csw links it.
  Nothing is overwritten. A session that clashes with a shared one is kept under the
  account's `.unshared/`; `csw doctor` lists it and `csw rm` moves it to
  `~/.local/state/claude-accounts/removed/` instead of deleting it.
- **Per account, on purpose:** `.claude.json` holds the login state, so trusted folders
  and user-level MCP servers are per account. Claude Code never remembers trust for your
  home folder ("Yes lasts for this session only"), whatever the account; start `claude`
  in a project folder and each account asks once.
- **Usage:** `GET https://api.anthropic.com/api/oauth/usage` with the account's access
  token (`anthropic-beta: oauth-2025-04-20`). All accounts are fetched in parallel.
  A failed request shows as "usage unavailable": "(DNS: cannot resolve …)" when the
  name lookup failed on this machine (curl or Windows; on macOS a stale entry clears with
  `sudo dscacheutil -flushcache; sudo killall -HUP mDNSResponder`), otherwise "(network or
  rate limit)".
- **Refresh:** when a login is about to expire, csw takes the same directory locks
  Claude Code uses (`<config>/.oauth_refresh.lock`, then `<config>.lock`; stale after
  60 s). It re-reads the login, and if a running Claude refreshed it meanwhile, does
  nothing. Otherwise it exchanges the refresh token at
  `https://platform.claude.com/v1/oauth/token` and replaces the file atomically.
- **Tokens and argv:** curl gets headers and bodies from private files (`-H @file`),
  and GNU wget through a private `--config` file. BusyBox wget can only take headers
  in argv, so csw warns once when that is the only client available.

## Uninstall

```sh
sh install.sh --uninstall           # remove csw, keep its logins
sh install.sh --uninstall --purge   # also delete its accounts, logins and caches
```

Your conversations in `~/.claude` are never touched.

## Development

```sh
sh tools/build.sh            # after editing src/: rebuilds csw and csw.ps1 (see CONTRIBUTING.md)
pwsh -NoProfile -File tests\run.ps1   # Windows port: pwsh 7 and Windows PowerShell 5.1 (no Pester needed)
tests/run.sh                 # every scenario x {dash, bash, busybox ash} x {curl, GNU wget, BusyBox wget}
shellcheck csw install.sh tests/*.sh tests/fakes/* tools/*.sh
python3 -I tools/bench.py    # hot-path timings against the fakes; pass an older csw to compare
```

The tests need no network and no real logins: `tests/fakes/` emulates curl, both
wgets, `claude`, and Anthropic's two endpoints. They cover refresh and token rotation,
stale and live locks, auto-switch, privacy (no token in argv, no readable files, no
leftover temp files), editing `csw` while it runs, and the installer (checksum
mismatch, update, uninstall).

**Upstream watch** (`.github/workflows/upstream.yml`, daily, no credentials):
1. **Endpoints.** `tests/upstream.sh` probes both endpoints. The usage path must
   answer 401 rather than 404 and must treat a bearer token as OAuth. The token
   endpoint must answer `invalid_grant` (not "client not found") for Claude Code's
   client id.
2. **Values.** It downloads the latest Claude Code Linux build from npm (checked
   against npm's integrity hash, never executed). `tools/upstream-values.py` reads
   the production OAuth settings out of it (`TOKEN_URL`, `CLIENT_ID`, usage path,
   beta header) and compares them with csw's. It reads both plain-JavaScript builds and
   bytecode builds (strings packed with no key names). In a bytecode build the client id
   can't be told apart from other UUIDs, so csw's id is only confirmed to be still there;
   if it is gone, the issue lists the candidates instead of guessing. A rate-limited
   (429) probe is retried once and then reported as inconclusive, not as drift.
3. **Outcome.** If only those values changed, the workflow patches csw
   (`tools/apply-upstream.sh`, strict character set), runs the full suite and
   **opens a pull request**. A human reviews it; nothing merges itself. Anything else
   opens an `upstream-drift` issue.

It can't see a change in the shape of a real usage reply, because that needs a login,
and CI never holds one.

**Supply chain:** workflow actions are pinned to commit SHAs (Dependabot updates them
weekly), and every workflow has least-privilege permissions. Releases carry a checksum
and a build provenance attestation:
`gh attestation verify csw --repo ric-dg/csw`.

Releases: bump `CSW_VERSION` in `csw`, add a `CHANGELOG.md` entry, and push a tag
`vX.Y.Z`. CI runs the tests and publishes `csw`, `csw.sha256` (with a provenance
attestation) and `install.sh`. See [CONTRIBUTING.md](CONTRIBUTING.md) and
[SECURITY.md](SECURITY.md).

## Prior art

- [claude-swap](https://github.com/realiti4/claude-swap) (Python): the full-featured
  original. csw's lock protocol and endpoints follow its documentation. csw differs by
  keeping one config folder per account instead of swapping one login file.
- The installer layout follows [rustup](https://github.com/rust-lang/rustup)'s and
  [zoxide](https://github.com/ajeetdsouza/zoxide)'s `install.sh`, adding checksum
  verification.

## License

[MIT](LICENSE)
