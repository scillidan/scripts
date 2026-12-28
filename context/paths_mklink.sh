#!/usr/bin/env bash
# Create symbolic links to selected files/folders in a destination directory
# Windows uses mklink (/J junction for directories so admin is not required),
# Linux uses ln -s.
#
# Usage:
#   Windows:
#     Create a .lnk shortcut to this script in the SendTo folder, then:
#     Select files/folders > Right-click > Send To > paths_mklink
#
#   Linux (Thunar):
#     Edit > Configure custom actions > Add action with command: /path/to/script.sh %F
#
#   Command line:
#     ./script.sh <path1> <path2> ...
#
# Note: Windows native symlinks for files still require Developer Mode or admin.

if [ $# -eq 0 ]; then
	echo "Error: No paths selected"
	echo "Press Enter to exit..."
	read -r
	exit 1
fi

IS_WIN=0
case "$(uname -s)" in
MINGW* | MSYS* | CYGWIN*) IS_WIN=1 ;;
esac

# Accepts C:\..., C:/..., /c/..., ~, $VAR and %VAR% forms.
expand_path() {
	p=$1
	case "$p" in
	\"*\")
		p=${p#\"}
		p=${p%\"}
		;;
	esac
	while [[ "$p" =~ %([A-Za-z_][A-Za-z0-9_]*)% ]]; do
		var=${BASH_REMATCH[1]}
		p=${p//"${BASH_REMATCH[0]}"/"${!var:-}"}
	done
	while [[ "$p" =~ \$([A-Za-z_][A-Za-z0-9_]*) ]]; do
		var=${BASH_REMATCH[1]}
		p=${p//"\$"$var/"${!var:-}"}
	done
	case "$p" in
	"~") p=$HOME ;;
	\~/*) p=$HOME/${p#"~/"} ;;
	\~\\*) p=$HOME/${p#"~\\"} ;;
	esac
	if [ "$IS_WIN" = 1 ]; then
		p=$(cygpath -u "$p") || return 1
	fi
	p=${p%$'\r'}
	while [ "$p" != "/" ] && [ "${p%/}" != "$p" ]; do
		p=${p%/}
	done
	printf '%s\n' "$p"
}

printf "Destination directory [.]: "
read -r dest
dest=${dest:-.}
if ! dest=$(expand_path "$dest"); then
	echo "Error: Invalid destination path: $dest"
	echo "Press Enter to exit..."
	read -r
	exit 1
fi

if [ ! -d "$dest" ] && ! mkdir -p "$dest" 2>/dev/null; then
	echo "Error: Destination is not a directory and cannot be created: $dest"
	echo "Press Enter to exit..."
	read -r
	exit 1
fi
dest=$(cd "$dest" && pwd)

error=0

for file in "$@"; do
	if ! file=$(expand_path "$file"); then
		echo "Error: Cannot resolve path: $file"
		error=1
		continue
	fi
	if [ ! -e "$file" ]; then
		echo "Error: Path not found: $file"
		error=1
		continue
	fi

	src_dir=$(cd "$(dirname "$file")" 2>/dev/null && pwd)
	if [ -z "$src_dir" ]; then
		echo "Error: Cannot resolve path: $file"
		error=1
		continue
	fi
	base=$(basename "$file")
	src="${src_dir%/}/$base"
	link="${dest%/}/$base"

	if [ -e "$link" ] || [ -L "$link" ]; then
		echo "Error: Link already exists: $link"
		error=1
		continue
	fi

	if [ "$IS_WIN" = 1 ]; then
		flag=
		[ -d "$file" ] && flag=/J
		out=$(MSYS_NO_PATHCONV=1 cmd /c mklink $flag "$(cygpath -w "$link")" "$(cygpath -w "$src")" 2>&1)
		if [ ! -e "$link" ] && [ ! -L "$link" ]; then
			echo "Error: Failed to link $link: $out"
			error=1
			continue
		fi
	else
		if ! ln -s "$src" "$link"; then
			echo "Error: Failed to link $link"
			error=1
			continue
		fi
	fi

	echo "Created: $link -> $src"
done

if [ $error -ne 0 ]; then
	echo "Press Enter to exit..."
	read -r
fi

exit $error
