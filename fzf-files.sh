#!/bin/bash
# Search, preview, open files using fzf.
# Dependences: rg, bat, fzf, fzf-preview.sh, fzf_open.sh, fzf_bind.sh

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/fzf_bind.sh"

FLAG="--multi --layout=reverse --border none --preview-border none --no-scrollbar --no-separator --inline-info --ansi"
FZF_DEFAULT_COMMAND="rg --files"
BIND_NAVIGATE="--bind 'alt-p:preview-page-up,alt-n:preview-page-down'"
BIND_SELECT="--bind 'tab:select+down,btab:deselect+down,ctrl-a:select-all,ctrl-d:deselect-all'"
BIND_ENTER="--bind 'enter:execute(bash \"${SCRIPT_DIR}/fzf_open.sh\" {+})+abort'"
# Non-default spec first: fzf starts the cycle at index 0 (see fzf-ripgrep.sh).
BIND_TOGGLE_PREVIEW="--bind 'ctrl-\\:change-preview-window(right,75%,wrap,~2|right,50%,wrap,~2)'"
PREVIEW="--preview 'bash ${SCRIPT_DIR}/fzf_preview.sh {}'"
PREVIEW_WINDOW="--preview-window 'right,50%,wrap,~2'"

FZF_CMD="fzf $FLAG $BIND_NAVIGATE $BIND_SELECT $BIND_ENTER $BIND_NVIM $BIND_SUBL $BIND_DCMD $BIND_TOGGLE_PREVIEW $PREVIEW $PREVIEW_WINDOW"

# fzf's default filter over "rg --files" output: substring, then fuzzy fallback.
FILTER_CMD="rg -F {q} || rg {q}"

expand_path() {
	local path="$1"
	# Aliases are shared with Linux, so $NAME expands from the environment.
	path="${path/#~/${HOME}}"
	# No eval: cmd/clink-substituted Windows paths would lose backslashes.
	path="${path//\\//}"
	printf '%s\n' "$path" | envsubst
}

get_target_dir() {
	local raw_dir="${1:-}"
	if [[ -z "$raw_dir" ]]; then
		echo "."
		return
	fi
	local dir
	dir=$(expand_path "$raw_dir")
	if [[ -d "$dir" ]]; then
		echo "$dir"
	else
		echo "Error: Directory does not exist: $dir" >&2
		return 1
	fi
}

show_usage() {
	echo "Usage: fzf_files [--path <dir>] [--search <text>]"
	echo ""
	echo "Arguments:"
	echo "  --path <dir>      Search in specified directory (default: current directory)"
	echo "  --search <text>   Pre-fill the filter instead of the default substring match"
	echo ""
	echo "Examples:"
	echo "  fzf_files                    # Search in current directory"
	echo "  fzf_files --path ~/Documents # Search in specified directory"
	echo "  fzf_files --search config    # Start with 'config' typed"
	echo ""
	echo "Key Bindings:"
	echo "  Tab          Select and move down"
	echo "  Shift-Tab    Deselect and move down"
	echo "  Ctrl-A       Select all"
	echo "  Ctrl-D       Deselect all"
	echo "  Enter        Copy selected to clipboard"
	echo "  Ctrl-T       Open in Double Commander"
	echo "  Alt-P        Preview page up"
	echo "  Alt-N        Preview page down"
	echo "  Ctrl-\\       Toggle preview position"
}

main() {
	local target_dir raw_dir="${FZF_PATH:-}" search="${FZF_SEARCH:-}"

	while [[ $# -gt 0 ]]; do
		case "$1" in
		-h | --help)
			show_usage
			exit 0
			;;
		--path)
			raw_dir="${2:-}"
			shift 2
			;;
		--path=*)
			raw_dir="${1#*=}"
			shift
			;;
		--search)
			# A bare --search ("start with typing") is allowed; a following option is not its value.
			if [[ $# -ge 2 && "$2" != --* ]]; then
				search="$2"
				shift 2
			else
				shift
			fi
			;;
		--search=*)
			search="${1#*=}"
			shift
			;;
		*)
			echo "Unknown argument: $1" >&2
			show_usage >&2
			exit 2
			;;
		esac
	done

	target_dir=$(get_target_dir "$raw_dir") || exit 1

	# --search: reload the list from the query instead of letting the default fuzzy
	# filter pre-narrow it; rg's literal-then-fuzzy fallback keeps it a superset.
	if [[ -n "$search" ]]; then
		FZF_CMD="$FZF_CMD --bind 'change:reload-sync($FILTER_CMD)' --print-query --query $(printf '%q' "$search")"
	fi

	cd "$target_dir" && eval "$FZF_CMD"
}

main "$@"
