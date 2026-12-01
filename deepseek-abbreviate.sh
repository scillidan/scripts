#!/bin/bash
# Requires DEEPSEEK_API_KEY.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

uv run "$SCRIPT_DIR/lib/llm_abbreviate.py" \
	--model "deepseek-flash" \
	--save-cache \
	--include "$USERHOME/Share/scripts/lib/data/abbreviation.cht" \
	"$@"
