# --- HTTP ---------------------------------------------------------------------
# http URL HEADERS_FILE [BODY_FILE]: GET (or POST the body) and print the response.
# Headers and body come from private files, never argv, so tokens stay out of ps
# (GNU wget gets them through a private --config file; BusyBox wget can only take
# them in argv, see need_http). HTTPS URLs are forced to TLS 1.2+.
http() {
	local url=$1 hdrs=$2 body=${3-} line rc
	need_http
	case $CSW_HTTP in
	curl)
		set -- -fsS -m 15 -A "$UA" -H "@$hdrs"
		case $url in https://*) set -- "$@" --proto '=https' --tlsv1.2 ;; esac
		[ -z "$body" ] || set -- "$@" --data-binary "@$body"
		curl "$@" "$url"
		;;
	gnu-wget)
		sed 's/^/header = /' "$hdrs" >"$hdrs.wgetrc"
		set -- -q -O - -T 15 -U "$UA" --config="$hdrs.wgetrc"
		case $url in https://*) set -- "$@" --https-only --secure-protocol=TLSv1_2 ;; esac
		[ -z "$body" ] || set -- "$@" --post-file="$body"
		rc=0
		wget "$@" "$url" || rc=$?
		rm -f "$hdrs.wgetrc"
		return $rc
		;;
	busybox-wget)
		set --
		while IFS= read -r line; do set -- "$@" --header "$line"; done <"$hdrs"
		[ -z "$body" ] || set -- "$@" --post-file "$body"
		wget -q -O - -T 15 -U "$UA" "$@" "$url"
		;;
	esac
}
