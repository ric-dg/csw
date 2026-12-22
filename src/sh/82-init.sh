# --- csw init (the fast `claude` function) ------------------------------------
# `csw init SHELL` prints a `claude` function. With auto-switch off and the current
# account set up, it starts Claude directly using only shell builtins, without
# starting csw at all. Otherwise it hands over to `csw run`.
cmd_init() {
	case ${1-} in
	sh | bash | dash | zsh | ash)
		cat <<'EOF'
# csw: `claude` uses the current account (fast path: no extra process)
claude() {
	_csw_s=${XDG_STATE_HOME:-$HOME/.local/state}/claude-accounts
	_csw_r=${XDG_DATA_HOME:-$HOME/.local/share}/claude-accounts
	_csw_a=
	[ -e "$_csw_s/auto" ] || { [ -r "$_csw_s/current" ] && read -r _csw_a <"$_csw_s/current"; }
	if [ -n "$_csw_a" ] && [ -L "$_csw_r/$_csw_a/projects" ] && [ -L "$_csw_r/$_csw_a/history.jsonl" ] &&
		[ ! -e "$_csw_r/$_csw_a/.csw-local" ]; then
		CLAUDE_CONFIG_DIR=$_csw_r/$_csw_a command claude "$@"
	else
		csw run "$@"
	fi
}
EOF
		;;
	fish)
		cat <<'EOF'
# csw: `claude` uses the current account (fast path: no extra process)
function claude --description 'Claude Code on the current csw account'
    set -l s (set -q XDG_STATE_HOME; and echo $XDG_STATE_HOME; or echo $HOME/.local/state)/claude-accounts
    set -l r (set -q XDG_DATA_HOME; and echo $XDG_DATA_HOME; or echo $HOME/.local/share)/claude-accounts
    set -l a
    if not test -e $s/auto; and test -r $s/current
        read a <$s/current # no -l: -l here would scope `a` to this if-block
    end
    if test -n "$a"; and test -L $r/$a/projects; and test -L $r/$a/history.jsonl; and not test -e $r/$a/.csw-local
        CLAUDE_CONFIG_DIR=$r/$a command claude $argv
    else
        csw run $argv
    end
end
EOF
		;;
	*) die "usage: csw init sh|fish   (then: eval \"\$(csw init sh)\" in ~/.shrc / ~/.bashrc, or csw init fish | source in config.fish)" ;;
	esac
}
