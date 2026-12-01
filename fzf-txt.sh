#!/usr/bin/env bash
set -euo pipefail

export PYTHONUTF8=1
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PY="$SCRIPT_DIR/lib/fzf_txt.py"
BASE="${USERHOME:-$HOME}/Share/files"

DIR_BOOKMARKS="$BASE/bookmarks"
DIR_CHEATSHEETS="$BASE/cheatsheets"
DIR_COMMANDS="$BASE/commands"
DIR_SHORTCUTS="$BASE/shortcuts"

ARGS=(--multi --exclude '_cache' --exclude '_temp')

# Browser command for 'bookmarks-search'; empty = system default browser.
# Args allowed, e.g. "qutebrowser --target tab" or "brave --new-window".
# Use forward slashes for Windows paths.
SEARCH_BROWSER="${SEARCH_BROWSER:-}"
export SEARCH_BROWSER

usage() {
	printf 'Usage: %s {bookmarks|bookmarks-search|cheatsheets|commands|commands-run|shortcuts} [args...]\n' "${0##*/}"
}

case "${1:-}" in
bookmarks)
	fmt=bookmarks
	dir="$DIR_BOOKMARKS"
	ARGS+=(--exclude 'fzf-txt/')
	;;
bookmarks-search)
	fmt=bookmarks-search
	dir="$DIR_BOOKMARKS/fzf-txt"
	;;
cheatsheets)
	fmt=cheatsheets
	dir="$DIR_CHEATSHEETS"
	;;
commands)
	fmt=commands
	dir="$DIR_COMMANDS"
	ARGS+=(--exclude 'fzf-txt/')
	;;
commands-run)
	fmt=commands-run
	dir="$DIR_COMMANDS/fzf-txt"
	;;
shortcuts)
	fmt=shortcuts
	dir="$DIR_SHORTCUTS"
	;;
-h | --help | --list-formats) exec uv run --script "$PY" "$@" ;;
"")
	usage >&2
	exit 2
	;;
*)
	printf 'Unknown category: %s\n' "$1" >&2
	usage >&2
	exit 2
	;;
esac
shift

FZF_ARGS=("$@")

# --close exits the shell this script was started from, after a successful pick.
# Use it only in a dedicated terminal window/pane. On Windows "bash -c" returns to
# cmd.exe directly, so killing $PPID is what closes the window; taskkill is read
# like cmd does, not like bash does. A cancel or failure leaves the window open.
run_and_close() {
	local status
	"$@"
	status=$?
	((status == 0)) && [[ " ${FZF_ARGS[*]} " == *" --close "* ]] &&
		{ command taskkill //F //PID "$PPID" >/dev/null 2>&1 || true; }
	return "$status"
}

inject_dir=1
for arg in "$@"; do
	case "$arg" in
	-f | --file | -d | --directory | -f=* | --file=* | -d=* | --directory=* | --close)
		inject_dir=0
		break
		;;
	esac
done

if ((inject_dir)); then
	run_and_close bash -c 'exec uv run --script "$@"' _ "$PY" "$fmt" -d "$dir" "${ARGS[@]}" "$@"
else
	run_and_close bash -c 'exec uv run --script "$@"' _ "$PY" "$fmt" "${ARGS[@]}" "$@"
fi
