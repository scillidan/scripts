#!/bin/bash

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

LLM_HOST="${LLM_HOST:-http://127.0.0.1:8010}"

uv run "$SCRIPT_DIR/lib/llm_explain.py" \
	--host "$LLM_HOST" \
	--model "gemma-3-4b-it-qat" \
	"$@"
