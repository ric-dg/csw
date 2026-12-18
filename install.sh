#!/bin/sh
# shellcheck shell=dash
#
# csw installer: puts the csw script in ~/.local/bin. No root needed.
#
#   curl -fsSL https://raw.githubusercontent.com/ric-dg/csw/main/install.sh | sh
#   wget -qO-  https://raw.githubusercontent.com/ric-dg/csw/main/install.sh | sh
#
#   sh install.sh [--version X.Y.Z] [--bin-dir DIR] [--from FILE] [--add-path] [--add-function]
#                 [--no-prompt] [--uninstall [--purge]]
#
# At a terminal it asks (Enter = the default in capitals), reading the answers from the
# terminal even through `| sh`: add ~/.local/bin to PATH [Y/n] (when missing) and the fast
# `claude` function [Y/n], both into your shell's rc file (~/.zshrc, ~/.bashrc, ~/.profile;
# fish: conf.d/csw.fish). Not asked when your config already sets up csw (a dotfiles repo);
# an rc file that is a link is never edited (the lines to add are printed).
#
#   --version X.Y.Z   install that release (default: the latest)
#   --bin-dir DIR     where to put csw (default: ~/.local/bin)
#   --from FILE       install a local copy instead of downloading (development)
#   --add-path        add the bin dir to PATH in the rc file, no questions
#   --add-function    add the fast `claude` function to the rc file, no questions
#   --no-prompt       no questions, no rc changes (also: CSW_NO_PROMPT=1 or CI set)
#   --uninstall       remove csw and its rc block; --purge also deletes its accounts, logins and caches
#
# Re-running updates. Downloads the release's csw and csw.sha256 over HTTPS (TLS 1.2+)
# and refuses to install unless the SHA-256 matches. Everything runs from main on the
# last line, so a download cut off half-way can't run half a script.
set -eu

REPO=${CSW_REPO:-ric-dg/csw}
TMP_DIR= # global: the EXIT trap runs after main's locals are gone

say() { printf 'csw-install: %s\n' "$*"; }
err() { printf 'csw-install: error: %s\n' "$*" >&2; exit 1; }
has() { command -v "$1" >/dev/null 2>&1; }

download() { # download URL FILE
	if has curl; then
		curl -fsSL --proto '=https' --tlsv1.2 -o "$2" "$1"
	elif case $(wget --version 2>/dev/null) in *'GNU Wget'*) true ;; *) false ;; esac then
		wget -q --https-only --secure-protocol=TLSv1_2 -O "$2" "$1"
	elif has wget; then
		wget -q -O "$2" "$1" # BusyBox wget: no TLS-version flag
	else
		err "needs curl or wget"
	fi
}

sha256() { # print the SHA-256 of a file
	if has sha256sum; then sha256sum "$1" | cut -d ' ' -f 1
	elif has shasum; then shasum -a 256 "$1" | cut -d ' ' -f 1
	elif has openssl; then openssl dgst -sha256 "$1" | sed 's/.*= *//'
	else err "needs sha256sum, shasum or openssl to verify the download"; fi
}

pkg_install_cmd() { # pkg_install_cmd PKG...: the full install command, or nothing if no manager is known.
	# Per-user managers first (no sudo, nothing system-wide): Homebrew, mise, Nix; then the system's own,
	# through sudo (it asks for the password on the terminal, also under `curl | sh`).
	local s='' p out=''
	[ "$(id -u)" = 0 ] || s='sudo '
	if has brew; then echo "brew install $*"; return; fi
	case " $* " in
	*' curl '*) ;; # mise has no curl
	*) if has mise; then echo "mise use -g $*"; return; fi ;;
	esac
	if has nix; then
		for p in "$@"; do out="$out nixpkgs#$p"; done
		echo "nix profile install$out"; return
	fi
	if has apt-get; then echo "${s}apt-get install -y $*"
	elif has dnf; then echo "${s}dnf install -y $*"
	elif has pacman; then echo "${s}pacman -S --needed --noconfirm $*"
	elif has zypper; then echo "${s}zypper install -y $*"
	elif has apk; then echo "${s}apk add $*"
	fi
}

check_deps() { # what csw needs at run time: offer to install the missing packages, or say how
	local pkgs='' cmd
	has jq || pkgs="$pkgs jq"
	has curl || has wget || pkgs="$pkgs curl"
	has fzf || pkgs="$pkgs fzf" # optional: the interactive picker (csw with no arguments)
	has claude || say "csw runs Claude Code, not found yet: https://docs.claude.com/en/docs/claude-code/setup"
	[ -n "$pkgs" ] || return 0
	# shellcheck disable=SC2086 # word splitting wanted: the package list
	cmd=$(pkg_install_cmd $pkgs)
	if [ -z "$cmd" ]; then
		say "missing:$pkgs (fzf is optional: the interactive picker); install them with your package manager"
	elif [ "${1:-0}" = 1 ] && ask "install$pkgs now with \`$cmd\`? (fzf: optional picker) [Y/n]" 1; then
		# shellcheck disable=SC2086 # word splitting wanted: command and arguments
		$cmd </dev/tty || say "install failed; run it yourself: $cmd"
	else
		say "missing:$pkgs (fzf is optional: the interactive picker). Install: $cmd"
	fi
}

path_hint() {
	case :$PATH: in
	*:"$1":*) ;;
	*)
		say "$1 is not on your PATH. Add it:"
		say "  sh/bash/dash: echo 'export PATH=\"$1:\$PATH\"' >> ~/.profile"
		say "  fish:         fish_add_path $1"
		;;
	esac
}

# --- shell setup: PATH and the fast `claude` function ------------------------
# sh-like shells: a marked block in the rc file; fish: its own conf.d file. Both hold the function text itself
# (from `csw init`), so a new shell starts no extra process. A file that is a link (a dotfiles repo) is never
# edited: the lines to add are printed instead.
M1='# >>> csw >>>'
M2='# <<< csw <<<'

shell_name() { basename "${SHELL:-sh}"; }

rc_file() { # the file this user's shell reads at start
	case $(shell_name) in
	fish) echo "${XDG_CONFIG_HOME:-$HOME/.config}/fish/conf.d/csw.fish" ;;
	zsh) echo "${ZDOTDIR:-$HOME}/.zshrc" ;;
	bash) echo "$HOME/.bashrc" ;;
	*) echo "$HOME/.profile" ;;
	esac
}

# does the shell config outside our block already define `claude` through csw (e.g. a dotfiles repo)? Only a
# `csw init` call, its output's first line, or a definition of `claude` itself counts: a mention of csw's folders
# or a claude-<name> function does not
sets_up_csw() {
	local f
	for f in "${ZDOTDIR:-$HOME}/.zshrc" "$HOME/.bashrc" "$HOME/.profile" "$HOME/.shrc" \
		"${XDG_CONFIG_HOME:-$HOME/.config}/fish/config.fish" "${XDG_CONFIG_HOME:-$HOME/.config}"/fish/conf.d/*.fish \
		"${XDG_CONFIG_HOME:-$HOME/.config}/fish/functions/claude.fish" "${XDG_CONFIG_HOME:-$HOME/.config}"/zsh/*.zsh; do
		[ -f "$f" ] || continue
		[ "$f" = "${XDG_CONFIG_HOME:-$HOME/.config}/fish/conf.d/csw.fish" ] && continue
		awk -v m1="$M1" -v m2="$M2" '$0 == m1 { s = 1 }
			!s && (/csw init|^# csw: `claude` uses the current account/ ||
				/^[ \t]*(claude[ \t]*[(][)]|function[ \t]+claude([ \t]|$)|alias[ \t]+claude=)/) { f = 1 }
			$0 == m2 { s = 0 } END { exit !f }' "$f" && return 0
	done
	return 1
}

setup_block() { # setup_block BIN_DIR ADD_PATH ADD_FN: the text to write (sh or fish syntax)
	if [ "$(shell_name)" = fish ]; then
		echo "# csw installer: remove with install.sh --uninstall"
		# shellcheck disable=SC2016 # fish code: $PATH is fish's, written literally
		[ "$2" = 1 ] && printf 'contains %s $PATH; or set -gx PATH %s $PATH\n' "$1" "$1"
		[ "$3" = 1 ] && "$1/csw" init fish
	else
		echo "$M1"
		# shellcheck disable=SC2016
		[ "$2" = 1 ] && printf 'case :$PATH: in *:%s:*) ;; *) PATH=%s:$PATH; export PATH ;; esac\n' "$1" "$1"
		[ "$3" = 1 ] && "$1/csw" init sh
		echo "$M2"
	fi
	return 0
}

block_has_path() { # does our existing block/file already put BIN_DIR on PATH? (then a rewrite keeps that line)
	local rc
	rc=$(rc_file)
	[ -f "$rc" ] && [ ! -L "$rc" ] || return 1
	if [ "$(shell_name)" = fish ]; then grep -qF "set -gx PATH $1 " "$rc"
	else awk -v m1="$M1" -v m2="$M2" -v p="PATH=$1:" '$0 == m1 { s = 1 } s && index($0, p) { f = 1 } $0 == m2 { s = 0 } END { exit !f }' "$rc"; fi
}

strip_block() { # print FILE without our block
	awk -v m1="$M1" -v m2="$M2" '$0 == m1 { s = 1; next } $0 == m2 { s = 0; next } !s' "$1"
}

write_setup() { # write_setup BIN_DIR ADD_PATH ADD_FN
	local rc t
	rc=$(rc_file)
	if [ -L "$rc" ]; then
		say "$rc is a link (a dotfiles repo?): not edited. Add to it:"
		setup_block "$@" | sed 's/^/  /'
		return 0
	fi
	mkdir -p "$(dirname "$rc")"
	t="$rc.csw.$$"
	if [ "$(shell_name)" = fish ]; then
		setup_block "$@" >"$t"
	else
		if [ -f "$rc" ]; then cp -p "$rc" "$t"; strip_block "$rc" >"$t"; else : >"$t"; fi
		setup_block "$@" >>"$t"
	fi
	mv "$t" "$rc" # whole file swapped in: a shell starting meanwhile reads the old or the new one
	say "set up $rc (open a new terminal)"
}

remove_setup() {
	local rc t
	for rc in "${ZDOTDIR:-$HOME}/.zshrc" "$HOME/.bashrc" "$HOME/.profile"; do
		if ! [ -f "$rc" ] || ! grep -qxF "$M1" "$rc"; then continue; fi
		if [ -L "$rc" ]; then say "$rc is a link: remove its csw block ($M1 ... $M2) by hand"; continue; fi
		t="$rc.csw.$$"
		cp -p "$rc" "$t" && strip_block "$rc" >"$t" && mv "$t" "$rc" && say "removed the csw block from $rc"
	done
	rc="${XDG_CONFIG_HOME:-$HOME/.config}/fish/conf.d/csw.fish"
	if [ -f "$rc" ] && [ ! -L "$rc" ]; then rm -f "$rc" && say "removed $rc"; fi
}

ask() { # ask QUESTION DEFAULT(1|0): answers from the terminal even when this script comes through a pipe
	local a
	if [ -n "${CSW_TEST_ANSWERS+set}" ]; then # test hook: "y,.,n" ("." = Enter); none left = n, never the terminal
		a=${CSW_TEST_ANSWERS%%,*}
		case $CSW_TEST_ANSWERS in *,*) CSW_TEST_ANSWERS=${CSW_TEST_ANSWERS#*,} ;; *) CSW_TEST_ANSWERS= ;; esac
		[ -n "$a" ] || a=n
		say "$1 $a"
		[ "$a" = . ] && a=
	else
		printf 'csw-install: %s ' "$1" >/dev/tty
		read -r a </dev/tty || a=n # no answer readable: no, not the default
	fi
	case $a in '') [ "$2" = 1 ] ;; [yY]*) true ;; *) false ;; esac
}

can_ask() { # a person at a terminal, and nothing said otherwise
	[ -z "${CSW_NO_PROMPT:-}" ] && [ -z "${CI:-}" ] || return 1
	[ -n "${CSW_TEST_ANSWERS+set}" ] && return 0
	{ : </dev/tty; } 2>/dev/null
}

uninstall() { # uninstall BIN_DIR PURGE
	local data=${XDG_DATA_HOME:-$HOME/.local/share}/claude-accounts
	local state=${XDG_STATE_HOME:-$HOME/.local/state}/claude-accounts
	local cache=${XDG_CACHE_HOME:-$HOME/.cache}/claude-accounts
	rm -f "$1/csw"
	say "removed $1/csw"
	remove_setup
	if [ "$2" = 1 ]; then
		rm -rf "$data" "$state" "$cache"
		say "deleted csw's accounts and logins ($data), state and cache"
		say "your conversations in ~/.claude were not touched"
	else
		say "kept csw's accounts and logins in $data (delete with --uninstall --purge)"
	fi
}

main() {
	local version='' bin_dir="$HOME/.local/bin" from='' do_uninstall=0 purge=0 tmp url got want
	local add_path=0 add_fn=0 flags=0 on_path=0
	trap 'rm -rf "${TMP_DIR:-}"' EXIT
	trap 'exit 130' INT TERM
	while [ $# -gt 0 ]; do
		case $1 in
		--version) version=${2:?--version needs a value}; shift ;;
		--version=*) version=${1#*=} ;;
		--bin-dir) bin_dir=${2:?--bin-dir needs a value}; shift ;;
		--bin-dir=*) bin_dir=${1#*=} ;;
		--from) from=${2:?--from needs a file}; shift ;;
		--from=*) from=${1#*=} ;;
		--add-path) add_path=1 flags=1 ;;
		--add-function) add_fn=1 flags=1 ;;
		--no-prompt) flags=1 ;;
		--uninstall) do_uninstall=1 ;;
		--purge) purge=1 ;;
		-h | --help) sed -n '4,/^set -eu/p' "$0" 2>/dev/null | sed '$d; s/^# \{0,1\}//'; return 0 ;;
		*) err "unknown option: $1 (see --help)" ;;
		esac
		shift
	done

	if [ "$do_uninstall" = 1 ]; then
		uninstall "$bin_dir" "$purge"
		return 0
	fi

	TMP_DIR=$(mktemp -d "${TMPDIR:-/tmp}/csw-install.XXXXXX")
	tmp=$TMP_DIR

	if [ -n "$from" ]; then
		[ -f "$from" ] || err "no such file: $from"
		cp "$from" "$tmp/csw"
		say "installing local file $from"
	else
		if [ -n "$version" ]; then
			url=https://github.com/$REPO/releases/download/v${version#v}
		else
			url=https://github.com/$REPO/releases/latest/download
		fi
		say "downloading $url/csw"
		download "$url/csw" "$tmp/csw" || err "download failed: $url/csw"
		download "$url/csw.sha256" "$tmp/csw.sha256" || err "download failed: $url/csw.sha256"
		want=$(cut -d ' ' -f 1 "$tmp/csw.sha256")
		got=$(sha256 "$tmp/csw")
		[ -n "$want" ] && [ "$got" = "$want" ] || err "checksum mismatch (expected $want, got $got); not installing"
		say "checksum OK ($got)"
	fi

	head -n 1 "$tmp/csw" | grep -q '^#!/bin/sh' || err "downloaded file is not the csw script"
	sh -n "$tmp/csw" || err "downloaded file has a syntax error; not installing"

	mkdir -p "$bin_dir"
	# copy next to the target, then rename: an update never leaves a half-written csw
	cp "$tmp/csw" "$bin_dir/.csw.new"
	chmod 755 "$bin_dir/.csw.new"
	mv "$bin_dir/.csw.new" "$bin_dir/csw"
	say "installed $("$bin_dir/csw" version) to $bin_dir/csw"
	case :$PATH: in *:"$bin_dir":*) on_path=1 ;; esac
	if block_has_path "$bin_dir"; then add_path=1; fi # set up by an earlier run: keep it
	if [ "$flags" = 0 ] && can_ask; then
		[ "$on_path" = 1 ] || { ask "add $bin_dir to your PATH in $(rc_file)? [Y/n]" 1 && add_path=1; }
		if sets_up_csw; then
			say "your shell config already sets up csw (a dotfiles repo?): the claude function is left to it"
		else
			ask "add the fast \`claude\` function to $(rc_file)? [Y/n]" 1 && add_fn=1
		fi
	fi
	if [ "$add_path" = 1 ] || [ "$add_fn" = 1 ]; then write_setup "$bin_dir" "$add_path" "$add_fn"; fi
	[ "$add_path" = 1 ] || path_hint "$bin_dir"
	if [ "$flags" = 0 ] && can_ask; then check_deps 1; else check_deps 0; fi
	say "next: csw add NAME (sign in), then: csw help"
}

{ main "$@" || exit 1; } && exit 0
