#!/bin/bash
# Base on https://github.com/Dushistov/sdcv#integration-with-fzf

# Launched without `bash` in front (clink/cmd, SendTo .sh), .bashrc cannot take
# the options out of "$@"; split them here instead (FZF_PATH/FZF_SEARCH are set
# by .bashrc when it saw --search/--path).
set -euo pipefail

search="${FZF_SEARCH:-}"
while [[ $# -gt 0 ]]; do
	case "$1" in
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
		exit 2
		;;
	esac
done

# sdcv.exe on Windows outputs GBK in -n mode, needs conversion
if [[ "$(uname -s)" == MINGW* ]] || [[ "$(uname -s)" == MSYS* ]]; then
	SDCV_PREVIEW='sdcv {q} -n | iconv -f gbk -t utf-8'
else
	SDCV_PREVIEW='sdcv {q} -n'
fi

true | fzf \
	--border=none \
	--preview-border=none \
	--no-scrollbar \
	--layout=reverse \
	--disabled \
	--query "$search" \
	--bind "start:refresh-preview" \
	--bind "change:reload:sdcv {q} -n --json | jq [.[].dict] -r | jq unique[] -r" \
	--preview "$SDCV_PREVIEW | sed 1,4d" \
	--preview-window=down:90%:wrap,~2
