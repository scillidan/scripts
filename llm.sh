#!/bin/bash
# llm.sh --host <host> --task <task> --model <model> <input...>

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

host="${LLM_HOST:-}"   # ENV 仍然可用；--host 只是"不想用 ENV"的那个口子
task=""
model=""
input=()

while (($#)); do
	case "$1" in
		--host)  [[ $# -ge 2 ]] || { echo "llm.sh: --host needs a value" >&2; exit 2; }
		         host="$2"; shift 2 ;;
		--task)  [[ $# -ge 2 ]] || { echo "llm.sh: --task needs a value" >&2; exit 2; }
		         task="$2"; shift 2 ;;
		--model) [[ $# -ge 2 ]] || { echo "llm.sh: --model needs a value" >&2; exit 2; }
		         model="$2"; shift 2 ;;
		*)       input+=("$1"); shift ;;
	esac
done

[[ -n "$task" && -n "$model" ]] || {
	echo "usage: llm.sh --host <host> --task <task> --model <model> <input...>" >&2
	exit 2
}

host_args=()
[[ -n "$host" ]] && host_args=(--host "$host")

case "$task" in
	translate)  set -- --prompt quick "${input[@]}" ;;
	abbreviate) set -- --save-cache "${input[@]}" ;;
	*)          set -- "${input[@]}" ;;
esac

exec uv run "$SCRIPT_DIR/lib/llm_${task//-/_}.py" "${host_args[@]}" --model "$model" "$@"