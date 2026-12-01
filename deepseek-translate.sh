#!/bin/bash
# Requires DEEPSEEK_API_KEY.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# cmd passes the trailing quote through literally; strip the cmd wrapping.
args=("$@")
for i in "${!args[@]}"; do
	s="${args[i]}"
	s="${s%"${s##*[![:space:]]}"}"
	s="${s%\"}"
	s="${s#\\}"
	args[i]="$s"
done

uv run "$SCRIPT_DIR/lib/llm_translate.py" \
	--model "deepseek-flash" \
	--auto-mode all2zh-cn \
	--auto-mode zh-cn2en \
	--prompt quick \
	"${args[@]}"
