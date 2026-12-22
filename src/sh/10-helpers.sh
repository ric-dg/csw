# --- helpers ------------------------------------------------------------------
die() { printf 'csw: %s\n' "$*" >&2; exit 1; }

warn() { printf 'csw: %s\n' "$*" >&2; }

has() { command -v "$1" >/dev/null 2>&1; }

# comma-separated http(s)://host[:port]: a local account's Ollama servers. Builtins only (no forks)
valid_urls() {
	local u rest
	case $1 in '' | *[!A-Za-z0-9:/._,-]* | ,* | *, | *,,*) die "URLS: comma-separated http(s)://host[:port], e.g. http://127.0.0.1:11435" ;; esac
	rest=$1,
	while [ -n "$rest" ]; do
		u=${rest%%,*}
		rest=${rest#*,}
		case $u in http://?* | https://?*) ;; *) die "URLS: '$u' is not http(s)://host[:port]" ;; esac
		u=${u#*://}
		case $u in */* | :* | *: | *:*:* | *:*[!0-9]*) die "URLS: '$u' is not host[:port]" ;; esac
	done
}

valid_name() {
	case $1 in '' | *[!A-Za-z0-9_-]*) die "account names: letters, digits, - and _" ;; esac
}

mtime() { # file modification time in epoch seconds (GNU/BusyBox, BSD, fallback)
	stat -c %Y "$1" 2>/dev/null || stat -f %m "$1" 2>/dev/null || date -r "$1" +%s 2>/dev/null
}

self() {
	case $0 in
	/*) printf '%s\n' "$0" ;;
	*) printf '%s/%s\n' "$(cd "$(dirname "$0")" && pwd)" "$(basename "$0")" ;;
	esac
}

# the install command for this system's package manager
install_hint() {
	if has pacman; then echo "sudo pacman -S $*"
	elif has apt-get; then echo "sudo apt install $*"
	elif has dnf; then echo "sudo dnf install $*"
	elif has zypper; then echo "sudo zypper install $*"
	elif has apk; then echo "sudo apk add $*"
	elif has brew; then echo "brew install $*"
	else echo "install: $*"; fi
}

need() { # need CMD...: stop with the exact install command if any is missing
	local c missing=''
	for c; do has "$c" || missing="$missing $c"; done
	# shellcheck disable=SC2086 # $missing is a word list on purpose
	[ -z "$missing" ] || die "missing:$missing. Install with: $(install_hint $missing)"
}

# Pick the HTTP client once (inherited by the parallel fetches): curl, then GNU wget,
# then BusyBox wget. Warns here, in the foreground, about BusyBox's argv headers.
CSW_HTTP=''

need_http() {
	[ -z "$CSW_HTTP" ] || return 0
	if has curl; then CSW_HTTP=curl
	elif case $(wget --version 2>/dev/null) in *'GNU Wget'*) true ;; *) false ;; esac then CSW_HTTP=gnu-wget
	elif has wget; then
		CSW_HTTP=busybox-wget
		warn "using BusyBox wget: tokens are visible in 'ps' to other local users during requests (install curl to avoid)"
	else
		die "missing: curl (or wget). Install with: $(install_hint curl)"
	fi
}

need_net() { need jq; need_http; } # jq's version is checked by `csw doctor`, not on every run

ACCOUNTS='' ACCOUNTS_LOADED='' CUR=''
