#!/bin/bash
# llm.sh --host <host> --task <task> [--model <model>] <input...>

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

host="${LLM_HOST:-}"
host_explicit=0
task=""
model=""
input=()

while (($#)); do
	case "$1" in
		--host)  [[ $# -ge 2 ]] || { echo "llm.sh: --host needs a value" >&2; exit 2; }
		         host="$2"; host_explicit=1; shift 2 ;;
		--task)  [[ $# -ge 2 ]] || { echo "llm.sh: --task needs a value" >&2; exit 2; }
		         task="$2"; shift 2 ;;
		--model) [[ $# -ge 2 ]] || { echo "llm.sh: --model needs a value" >&2; exit 2; }
		         model="$2"; shift 2 ;;
		*)       input+=("$1"); shift ;;
	esac
done

[[ -n "$task" ]] || {
	echo "usage: llm.sh --host <host> --task <task> [--model <model>] <input...>" >&2
	exit 2
}

host_args=()
[[ -n "$host" ]] && host_args=(--host "$host")

model_args=()
[[ -n "$model" ]] && model_args=(--model "$model")

case "$task" in
	translate)  set -- --prompt quick "${input[@]}" ;;
	abbreviate) set -- --save-cache "${input[@]}" ;;
	# similar-commit talks to the embedding server, not the 8080 chat server.
	# Only an explicit --host is remapped; LLM_HOST stays a chat-only default,
	# so LLM_EMBED_HOST / port 8081 still win.
	similar-commit)
		host_args=()
		(( host_explicit )) && host_args=(--embed-host "$host")
		set -- "${input[@]}" ;;
	*)          set -- "${input[@]}" ;;
esac

exec uv run "$SCRIPT_DIR/lib/llm_${task//-/_}.py" "${host_args[@]}" "${model_args[@]}" "$@"
