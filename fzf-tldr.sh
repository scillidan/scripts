#!/usr/bin/env bash
# https://dev.to/helderberto/integrating-tldr-with-fzf-2377

# Launched without `bash` in front (clink/cmd, SendTo .sh), .bashrc cannot take
# the options out of "$@"; split them here instead.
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

tldr --list |
	fzf \
		--border=none \
		--preview-border=none \
		--no-scrollbar \
		--layout=reverse \
		--query "$search" \
		--preview 'tldr --color always {}' \
		--preview-window=right,80%,~2 |
	xargs -r tldr
