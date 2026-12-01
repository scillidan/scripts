#!/bin/bash
# Requires DEEPSEEK_API_KEY.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

uv run "$SCRIPT_DIR/lib/llm_translate.py" \
	--model "deepseek-flash" \
	--auto-mode all2zh-cn \
	--auto-mode zh-cn2en \
	--prompt quick \
	"$@"
