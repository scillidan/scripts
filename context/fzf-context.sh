#!/usr/bin/env bash
# Pick a context/ tool in fzf and run it on the given files.
# Works via SendTo, drag-and-drop or command line (files passed as arguments).
#
# Usage:
#   ./script.sh [--include <glob>]... [--exclude <glob>]... <file1> [file2] ...

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BIND_FILE="$SCRIPT_DIR/../fzf-scripts/fzf_bind.sh"
if [ -f "$BIND_FILE" ]; then
	# shellcheck disable=SC1090
	source "$BIND_FILE"
else
	SHELL="$(command -v bash)"
	export SHELL
fi

show_help() {
	cat <<'EOF'
Usage: bash fzf-context.sh [options] <file1> [file2] ...

Options:
  --include <glob> Only list tools matching this glob (repeatable), e.g. 'imgs_*'.
  --exclude <glob> Hide tools matching this glob (repeatable), e.g. 'pdfs_*'.
                   Globs match the tool name without .sh/.cmd, case-insensitively.
                   Quote them to prevent shell expansion.
  -h, --help       Show this help.

Keys:
  Enter   Run selected tool on the input files
  Esc     Cancel
EOF
}

includes=()
excludes=()
files=()
while [ $# -gt 0 ]; do
	case "$1" in
	-h | --help)
		show_help
		exit 0
		;;
	--include | --exclude)
		if [ $# -lt 2 ]; then
			echo "Missing value for $1" >&2
			exit 2
		fi
		if [ "$1" = "--include" ]; then includes+=("$2"); else excludes+=("$2"); fi
		shift 2
		;;
	--include=*)
		includes+=("${1#*=}")
		shift
		;;
	--exclude=*)
		excludes+=("${1#*=}")
		shift
		;;
	--)
		shift
		while [ $# -gt 0 ]; do
			files+=("$1")
			shift
		done
		;;
	-*)
		echo "Unknown argument: $1" >&2
		show_help >&2
		exit 2
		;;
	*)
		files+=("$1")
		shift
		;;
	esac
done

if [ "${#files[@]}" -eq 0 ]; then
	echo "Error: No files selected"
	echo "Press Enter to exit..."
	read -r _
	exit 1
fi

if ! command -v fzf >/dev/null 2>&1; then
	echo "Error: fzf not found in PATH" >&2
	exit 1
fi

shopt -s nullglob nocasematch
tools=()
for path in "$SCRIPT_DIR"/*.sh "$SCRIPT_DIR"/*.cmd; do
	base=$(basename "$path")
	[ "$base" = "fzf-context.sh" ] && continue
	name=${base%.*}

	matched=0
	if [ "${#includes[@]}" -eq 0 ]; then
		matched=1
	else
		for pat in "${includes[@]}"; do
			# shellcheck disable=SC2053 # intentional glob matching
			if [[ "$name" == $pat ]]; then
				matched=1
				break
			fi
		done
	fi
	[ "$matched" -eq 1 ] || continue

	for pat in "${excludes[@]}"; do
		# shellcheck disable=SC2053 # intentional glob matching
		if [[ "$name" == $pat ]]; then
			matched=0
			break
		fi
	done
	[ "$matched" -eq 1 ] && tools+=("$name"$'\t'"$base")
done

if [ "${#tools[@]}" -eq 0 ]; then
	echo "Error: No context tools match the given filters" >&2
	echo "Press Enter to exit..."
	read -r _
	exit 1
fi

selected=$(printf '%s\n' "${tools[@]}" | fzf \
	--layout=reverse --border none --preview-border none --no-scrollbar --no-separator --inline-info \
	--prompt 'context> ' --delimiter='\t' --with-nth=1 \
	--preview 'head -n 40 {2}' --preview-window 'right,50%,wrap') || exit 0

tool_file="${selected##*$'\t'}"
case "$tool_file" in
*.sh)
	bash "$SCRIPT_DIR/$tool_file" "${files[@]}"
	exit $?
	;;
*.cmd)
	if command -v cygpath >/dev/null 2>&1; then
		win_files=()
		for f in "${files[@]}"; do
			win_files+=("$(cygpath -w "$f" 2>/dev/null || printf '%s' "$f")")
		done
		cmd.exe //c "$(cygpath -w "$SCRIPT_DIR/$tool_file")" "${win_files[@]}"
		exit $?
	fi
	cmd /c "$SCRIPT_DIR/$tool_file" "${files[@]}"
	exit $?
	;;
esac
