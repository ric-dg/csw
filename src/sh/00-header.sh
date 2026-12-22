#!/bin/sh
# shellcheck shell=dash
#
# csw: one shared Claude Code across several accounts. See every account's limits,
# pick one, and keep going in the same conversations.
#
#   csw [--utc]         interactive picker with every account's limits (fzf; plain menu without it)
#   csw ls [--utc]      table: 5-hour, 7-day and per-model usage, reset date/time + countdown
#                       (local time with its UTC offset; --utc shows UTC)
#   csw watch [SEC] [--utc]  live table, refreshed every SEC seconds (default 120)
#   csw use NAME        make NAME the account `claude` uses
#   csw best            switch to the account with the most 5-hour room left
#   csw run [ARGS]      start Claude with the current account (alias claude='csw run')
#   csw auto [PCT|off]  on start, switch away when the current account's 5h use >= PCT
#   csw add NAME        add an account (shares the ~/.claude history), then sign in
#   csw add NAME --local [URLS]  a local-model account: Claude Code on Ollama (local-llm code),
#                       same shared history, no login, no usage limits; URLS (comma-separated)
#                       pins it to those Ollama servers, e.g. local-mac on http://127.0.0.1:11434 and
#                       local-pc on a tunnel's http://127.0.0.1:11435 (default: local-llm's own order)
#   csw local NAME [URLS|--auto]  show or change a local account's Ollama servers (--auto: local-llm's order)
#   csw login NAME      sign in again
#   csw rm NAME         forget an account (asks you to retype the name)
#   csw relink          re-apply the shared links
#   csw init sh|fish    print a fast `claude` function for your shell rc (see below)
#   csw doctor          check dependencies, accounts, shared links, the claude function, permissions
#   csw version         print the version
#
# How it works: each account is its own CLAUDE_CONFIG_DIR under
# ~/.local/share/claude-accounts/NAME, with its own login that only Claude Code and
# csw touch. Conversations, memory, settings, skills and plugins there are symlinks
# into ~/.claude, so every account can continue every conversation. Nothing is
# copied between accounts, so no login can overwrite another. Expired logins are
# refreshed under Claude Code's own lock protocol, and tokens never appear on a
# command line (except with BusyBox wget, which csw warns about).
#
# Needs: a POSIX sh with `local` (dash, bash, BusyBox ash, zsh, mksh), Linux or WSL
# (logins in ~/.claude*/.credentials.json; macOS only when Claude Code falls back to that
# file instead of the Keychain), claude, jq >= 1.6, and curl or wget.
# Optional: fzf. Uses the same unofficial endpoints as Claude Code's /usage.
# Not affiliated with Anthropic. MIT licence. https://github.com/ric-dg/csw
set -eu
umask 077 # everything csw creates (logins, caches, temp files) is private

CSW_VERSION=0.3.1
SHARED=${CSW_SHARED:-$HOME/.claude}
ROOT=${XDG_DATA_HOME:-$HOME/.local/share}/claude-accounts
STATE=${XDG_STATE_HOME:-$HOME/.local/state}/claude-accounts
CACHE=${XDG_CACHE_HOME:-$HOME/.cache}/claude-accounts
TTL=${CSW_TTL:-120} # seconds a usage reading is reused (the endpoint rate-limits)
UA="csw/$CSW_VERSION"
TOKEN_URL=${CSW_TOKEN_URL:-https://platform.claude.com/v1/oauth/token}
USAGE_URL=${CSW_USAGE_URL:-https://api.anthropic.com/api/oauth/usage}
CLIENT_ID=9d1c250a-e61b-44d9-88ed-5944d1962f5e # Claude Code's public OAuth client id
BETA=oauth-2025-04-20
SHARE_DIRS='projects file-history session-env todos plans skills agents commands output-styles plugins paste-cache'
SHARE_FILES='history.jsonl settings.json CLAUDE.md'
LOCAL_MARK=.csw-local # in an account folder: a local-model account (csw add NAME --local); line 1 = its URLs or empty

# Performance note: every $(...) and external command costs a fork (~1 ms on a slow
# CPU). Hot paths (csw run, ls, best) set global variables instead of echoing through
# $(...), use shell builtins (read, case, glob, kill -0), and batch the external
# tools: one stat and one jq for all accounts, not one per account.
