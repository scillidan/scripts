#!/usr/bin/env bash
bun add -g @fission-ai/openspec@latest ctx7@latest

case "$(uname -s)" in
MINGW* | MSYS* | CYGWIN*) IS_WINDOWS=1 ;;
esac

if [ "${IS_WINDOWS:-}" = 1 ]; then
	powershell -NoProfile -Command 'scoop update agnix codemark cq fff hunk opencode2 plannotator rtk'
fi
