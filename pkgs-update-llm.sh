#!/usr/bin/env bash
bun add -g @fission-ai/openspec@latest ctx7@latest

if [ "$IS_WINDOWS" = 1 ]; then
	# uv tool update -U mcp-windbg
	# tabby-agent-cuda
  powershell -NoProfile -Command 'scoop update agnix codemark cq fff hunk opencode2 plannotator rtk'
fi