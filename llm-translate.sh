#!/bin/bash

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

LLM_HOST="${LLM_HOST:-http://127.0.0.1:8010}"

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
	--host "$LLM_HOST" \
	--model "gemma-3-4b-it-qat" \
	--auto-mode all2zh-cn \
	--auto-mode zh-cn2en \
	--prompt quick \
	"${args[@]}"
