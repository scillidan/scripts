#!/usr/bin/env bash
# Browse OpenCode V2 sessions and projects with fzf from Git Bash
#
# Usage:
#   bash fzf-opencode.sh --sessions
#   bash fzf-opencode.sh --projects
#
# Sessions, models, permissions and tools live on the server; this script only lists and opens them.

set -uo pipefail
export LC_ALL=${LC_ALL:-C.UTF-8}

OC_TMP=$(mktemp -d "${TMPDIR:-/tmp}/oc-fzf.XXXXXX") || exit 1
trap 'rm -rf "$OC_TMP"' EXIT INT TERM

die()  { printf '\033[31merror:\033[0m %s\n' "$*" >&2; exit 1; }
info() { printf '\033[36m*\033[0m %s\n' "$*" >&2; }
warn() { printf '\033[33m!\033[0m %s\n' "$*" >&2; }

need() {
  local c
  for c in "$@"; do
    command -v "$c" >/dev/null 2>&1 || die "Missing $c. Put $c(.exe) on PATH under Git Bash."
  done
}

IS_WIN=0
case "$(uname -s 2>/dev/null)" in MINGW*|MSYS*|CYGWIN*) IS_WIN=1;; esac

to_unix() {
  if (( IS_WIN )) && command -v cygpath >/dev/null 2>&1; then cygpath -u "$1" 2>/dev/null || printf '%s' "$1"
  else printf '%s' "$1"; fi
}
to_win_back() {
  if (( IS_WIN )) && command -v cygpath >/dev/null 2>&1; then cygpath -w "$1" 2>/dev/null || printf '%s' "$1"
  else printf '%s' "$1"; fi
}

b64() { printf '%s' "$1" | base64 -w0 2>/dev/null || printf '%s' "$1" | base64 | tr -d '\n'; }

copy_text() {
  if (( IS_WIN )) && command -v clip.exe >/dev/null 2>&1; then
    printf '%s' "$1" | clip.exe >/dev/null 2>&1 && return 0
  fi
  if [[ -w /dev/clipboard ]]; then printf '%s' "$1" > /dev/clipboard && return 0; fi
  if command -v pbcopy >/dev/null 2>&1; then printf '%s' "$1" | pbcopy && return 0; fi
  if command -v xclip >/dev/null 2>&1; then printf '%s' "$1" | xclip -selection clipboard && return 0; fi
  warn 'No clipboard tool found; printing instead:'; printf '%s\n' "$1"
  return 1
}

open_opencode() {
  local sid=${1:-} dir=${2:-} multi=${3:-0}
  local -a argv=("$OC_BIN")
  [[ -n ${OC_SERVER_FLAG:-} ]] && argv+=(--server "$OC_BASE")
  [[ -n $sid ]] && argv+=(-s "$sid")
  [[ -n $dir ]] && argv+=("$(to_unix "$dir")")

  local mode=${OPENCODE_TERMINAL:-current}
  if [[ $mode == auto ]]; then
    if command -v wt.exe >/dev/null 2>&1; then mode=wt; else mode=current; fi
  fi
  # Multiple items cannot share one foreground terminal, so use windows for them.
  if (( multi )) && [[ $mode == current ]] && (( IS_WIN )); then mode=cmd; fi

  case $mode in
    wt)
      local w; w=$(to_win_back "$(to_unix "${dir:-$PWD}")")
      local -a a=()
      local x
      for x in "${argv[@]}"; do a+=("\"${x//\"/\\\"}\""); done
      MSYS_NO_PATHCONV=1 wt.exe -d "$w" cmd //c "${a[*]}" >/dev/null 2>&1 &
      ;;
    cmd)
      local w; w=$(to_win_back "$(to_unix "${dir:-$PWD}")")
      local line="" x
      for x in "${argv[@]}"; do line+="\"${x//\"/\\\"}\" "; done
      # //c keeps MSYS from rewriting /c as a path
      MSYS_NO_PATHCONV=1 cmd //c start "" /D "$w" cmd //c "$line" >/dev/null 2>&1 &
      ;;
    *)
      printf '\n'
      "${argv[@]}"
      printf '\n'
      ;;
  esac
}

resolve_bin() {
  if [[ -n ${OPENCODE_EXECUTABLE:-} ]]; then printf '%s' "$OPENCODE_EXECUTABLE"; return; fi
  local c
  for c in opencode2 opencode "$HOME/.opencode/bin/opencode2" "$HOME/.opencode/bin/opencode" \
           "${APPDATA:-}/npm/node_modules/@opencode/cli/bin/opencode.exe"; do
    [[ -z $c ]] && continue
    if [[ $c == */* ]]; then [[ -x $c ]] || continue; else command -v "$c" >/dev/null 2>&1 || continue; fi
    if "$c" --version 2>/dev/null | grep -qE '(^|[[:space:]])v?2\.[0-9]+'; then printf '%s' "$c"; return; fi
  done
  printf 'opencode'
}

service_json() {
  local -a c=()
  [[ -n ${XDG_STATE_HOME:-} ]] && c+=("$XDG_STATE_HOME/opencode/service.json")
  [[ -n ${XDG_CONFIG_HOME:-} ]] && c+=("$XDG_CONFIG_HOME/opencode/service.json")
  c+=("$HOME/.local/state/opencode/service.json" "$HOME/.config/opencode/service.json")
  local f
  for f in "${c[@]}"; do [[ -f $f ]] && { printf '%s' "$f"; return; }; done
}

is_loopback() {
  local u=$1 h=${1##*/}; h=${h%%:*}
  [[ $u == *'[::1]'* ]] && return 0
  [[ $h == localhost || $h == 127.* || $h == ::1 ]]
}

resolve_endpoint() {
  OC_AUTH=""
  OC_SERVER_FLAG=""
  if [[ -n ${OPENCODE_SERVER_URL:-} ]]; then
    local url=${OPENCODE_SERVER_URL%/}
    [[ $url =~ ^https?://[^/]+ ]] || die "Invalid OPENCODE_SERVER_URL: $url (expected http(s)://host[:port])"
    OC_BASE=${BASH_REMATCH[0]}
    local user=${OPENCODE_SERVER_USERNAME:-opencode}
    local pass=${OPENCODE_PASSWORD:-${OPENCODE_SERVER_PASSWORD:-}}
    if [[ -n $pass ]]; then
      [[ $OC_BASE == http://* ]] && ! is_loopback "$OC_BASE" \
        && die 'Plain HTTP with a password is rejected for remote hosts; use https:// or a loopback address'
      OC_AUTH="$user:$pass"
    fi
    OC_SERVER_FLAG=1
  else
    local out=""
    if command -v "$OC_BIN" >/dev/null 2>&1 || [[ -x $OC_BIN ]]; then
      out=$("$OC_BIN" service status 2>/dev/null || true)
    fi
    OC_BASE=$(printf '%s\n' "$out" | grep -oE 'https?://[^[:space:]]+' | head -1 | sed 's/[.,;)"'"'"']*$//')
    local sj; sj=$(service_json)
    if [[ -z $OC_BASE && -n $sj ]]; then
      local p h
      p=$(jq -r '.port // empty' "$sj" 2>/dev/null)
      h=$(jq -r '.hostname // "127.0.0.1"' "$sj" 2>/dev/null)
      [[ -n $p && $p != null ]] && OC_BASE="http://$h:$p"
    fi
    [[ -z $OC_BASE ]] && return 1

    local pass=""
    if command -v "$OC_BIN" >/dev/null 2>&1 || [[ -x $OC_BIN ]]; then
      pass=$("$OC_BIN" service get password 2>/dev/null | tail -1 | tr -d '"\r' || true)
    fi
    if [[ -z $pass && -n $sj ]]; then pass=$(jq -r '.password // empty' "$sj" 2>/dev/null); fi
    [[ -n $pass ]] && OC_AUTH="opencode:$pass"
  fi
  return 0
}

server_ok() {
  local r; r=$(oc GET /api/info 2>/dev/null || true)
  [[ -n $r ]] && jq -e 'type == "object"' >/dev/null 2>&1 <<<"$r"
}

oc() {
  local method=$1 path=$2 dir=${3:-}
  local -a a=(-sS --max-time "${OC_TIMEOUT:-30}" -X "$method")
  [[ -n $OC_AUTH ]] && a+=(-u "$OC_AUTH")
  [[ -n $dir ]] && a+=(-H "x-opencode-directory: $dir")
  curl "${a[@]}" "$OC_BASE$path"
}

oc_query() {
  local path=$1; shift
  local -a a=(-sS --max-time "${OC_TIMEOUT:-30}" -G)
  [[ -n $OC_AUTH ]] && a+=(-u "$OC_AUTH")
  local kv
  for kv in "$@"; do a+=(--data-urlencode "$kv"); done
  curl "${a[@]}" "$OC_BASE$path"
}

now_ms() { local s; s=$(date +%s); local f; f=$(date +%3N 2>/dev/null || echo 000); printf '%s' "$((s * 1000 + 10#${f:-0}))"; }
rel_time() {
  [[ -z ${1:-} || ${1:-} == null || ${1:-} == 0 ]] && { printf 'unknown'; return; }
  awk -v n="$(now_ms)" -v t="$1" 'BEGIN{
    d=(n-t)/1000; if(d<0)d=0;
    if(d<60) printf "%ds ago", int(d);
    else if(d<3600) printf "%dm ago", int(d/60);
    else if(d<86400) printf "%dh ago", int(d/3600);
    else if(d<604800) printf "%dd ago", int(d/86400);
    else printf "%s", strftime("%Y-%m-%d", t/1000);
  }'
}

api_active()      { oc GET /api/session/active | jq -c '.data // .' 2>/dev/null; }
api_projects()    { oc GET /api/project | jq -c '[.data[]?]'; }

api_waiting() {
  local dirs=${1:-} d out
  : > "$OC_TMP/waiting.ids"
  if [[ -z $dirs ]]; then
    { oc GET /api/permission/request; oc GET /api/form; } \
      | jq -r '.data[]?.sessionID // empty' >> "$OC_TMP/waiting.ids"
  else
    while IFS= read -r d; do
      [[ -z $d ]] && continue
      out=$(oc GET /api/permission/request "$d"; oc GET /api/form "$d")
      jq -r '.data[]?.sessionID // empty' <<<"$out" >> "$OC_TMP/waiting.ids" 2>/dev/null || true
    done <<<"$dirs"
  fi
  jq -R -s -c 'split("\n") | map(select(length>0)) | unique' < "$OC_TMP/waiting.ids"
}

all_sessions() {
  local cursor="" page=0
  : > "$OC_TMP/sessions.json"
  while (( page < ${OC_MAX_PAGES:-20} )); do
    local -a q=("limit=100" 'order=desc')
    [[ -n $cursor ]] && q+=("cursor=$cursor")
    local resp
    resp=$(oc_query /api/session "${q[@]}") || break
    jq -c '.data[]?' <<<"$resp" >> "$OC_TMP/sessions.json" 2>/dev/null || break
    cursor=$(jq -r '.cursor.next // empty' <<<"$resp" 2>/dev/null)
    page=$((page + 1))
    [[ -z $cursor ]] && break
  done
  jq -s -c '.' "$OC_TMP/sessions.json"
}

session_lines() {
  local sessions=$1 active=$2 waiting=$3
  [[ $active == null || -z $active ]] && active='{}'
  [[ -z $waiting ]] && waiting='[]'
  local raw="$OC_TMP/sessions.raw"
  jq -r --argjson active "$active" --argjson waiting "$waiting" '
    .[] |
    ( .id ) as $id |
    ( if ($waiting | index($id)) then "Waiting for Input"
      elif ($active | has($id)) then "Working"
      elif .outcome == "failed" then "Failed"
      else "Idle" end ) as $st |
    [ $id, $st, ((.time.updated // 0)|tostring), (.title // "Untitled session"),
      (.location.directory // ""), ((.model.providerID // "") + "/" + (.model.id // "")),
      (.outcome // "") ] | @tsv' <<<"$sessions" > "$raw" 2>/dev/null || return 1

  local id st upd title dir model outcome display detail
  while IFS=$'\t' read -r id st upd title dir model outcome; do
    [[ -z $id ]] && continue
    display="$id - ${title//$'\t'/ }"
    detail=$(printf 'ID:      %s\nStatus:  %s\nTitle:   %s\nDir:     %s\nModel:   %s\nUpdated: %s\nResume:  %s\n' \
      "$id" "$st" "$title" "$dir" "${model%/}" "$(rel_time "$upd")" "$OC_BIN --session $id")
    printf '%s\t%s\t%s\t%s\n' "$display" "$id" "$dir" "$(b64 "$detail")"
  done < "$raw"
}

project_lines() {
  local projects=$1 sessions=$2 active=$3
  [[ $active == null || -z $active ]] && active='{}'
  local raw="$OC_TMP/projects.raw"
  jq -r --argjson sessions "$sessions" --argjson active "$active" '
    [ .[] | select((.canonical // "") != "/") ] |
    map( . as $p |
      ( [ $sessions[] | select(.projectID == $p.id and (.parentID == null or .parentID == "")) ] ) as $ps |
      ( ($ps | map(.time.updated // 0) | max // 0) ) as $last |
      ( ($ps | length) ) as $count |
      ( [ $ps[] | .id as $sid | select($active | has($sid)) ] | length > 0 ) as $working |
      [ $p.id, ($p.canonical // ""), ($p.vcs // "-"), ($count|tostring),
        (if $working then "Working" else "Idle" end),
        (($last // $p.time.updated // 0)|tostring) ] | @tsv ) | .[]' <<<"$projects" > "$raw" 2>/dev/null || return 1

  local id canonical vcs count working last display detail
  while IFS=$'\t' read -r id canonical vcs count working last; do
    [[ -z $id ]] && continue
    display="$id - $canonical"
    detail=$(printf 'ID:       %s\nDirectory: %s\nVCS:      %s\nSessions: %s\nStatus:   %s\nLast:     %s\nOpen:     %s\n' \
      "$id" "$canonical" "$vcs" "$count" "$working" "$(rel_time "$last")" "$OC_BIN $canonical")
    printf '%s\t%s\t%s\t%s\n' "$display" "$id" "$canonical" "$(b64 "$detail")"
  done < "$raw"
}

select_items() {
  local prompt=$1 lines=$2
  printf '%s\n' "$lines" | fzf --multi \
    --delimiter=$'\t' --with-nth=1 \
    --expect=ctrl-enter,alt-enter \
    --height=85% --layout=reverse --border --cycle \
    --prompt="$prompt > " \
    --header='Enter copy  |  Ctrl+Enter or Alt+Enter open with opencode  |  Tab multi-select' \
    --bind='ctrl-/:toggle-preview' \
    --preview='printf %s {4} | base64 -d 2>/dev/null' \
    --preview-window='right:45%:wrap'
}

apply_selection() {
  local kind=$1 out=$2
  local key sel count
  key=$(printf '%s\n' "$out" | head -1)
  sel=$(printf '%s\n' "$out" | tail -n +2)
  [[ -z $sel ]] && return 0
  count=$(printf '%s\n' "$sel" | grep -c .)

  if [[ $key != ctrl-enter && $key != alt-enter ]]; then
    local values
    values=$(printf '%s\n' "$sel" | awk -F'\t' 'NF>=2 && $2!="" {print $2}')
    copy_text "${values%$'\n'}" && info "Copied $count value(s)"
    return
  fi

  local display value dir
  while IFS=$'\t' read -r display value dir _; do
    [[ -z $value ]] && continue
    if [[ $kind == sessions ]]; then
      open_opencode "$value" "$dir" "$((count > 1))"
    else
      open_opencode "" "$dir" "$((count > 1))"
    fi
  done <<<"$sel"
  if (( count > 1 )); then info "Opened $count item(s)"; fi
}

cmd_sessions() {
  local sessions active waiting dirs lines out
  sessions=$(all_sessions)
  active=$(api_active)
  dirs=$(jq -r '[.[].location.directory // empty] | unique | .[]' <<<"$sessions" 2>/dev/null)
  waiting=$(api_waiting "$dirs")
  lines=$(session_lines "$sessions" "$active" "$waiting") || die 'Cannot read sessions'
  [[ -z $lines ]] && die 'No sessions'
  out=$(select_items Sessions "$lines") || return 0
  apply_selection sessions "$out"
}

cmd_projects() {
  local projects sessions active lines out
  projects=$(api_projects)
  sessions=$(all_sessions)
  active=$(api_active)
  lines=$(project_lines "$projects" "$sessions" "$active") || die 'Cannot read projects'
  [[ -z $lines ]] && die 'No projects'
  out=$(select_items Projects "$lines") || return 0
  apply_selection projects "$out"
}

usage() {
  cat <<'EOF'
Keys:
  Enter        copy the selected session ID / project ID to the clipboard
  Ctrl+Enter   open the selected session or project with opencode
  Alt+Enter    same as Ctrl+Enter for terminals that cannot send it
  Tab          mark multiple items; Enter and Ctrl+Enter then apply to all

Requires:
  curl, jq, fzf, base64, OpenCode V2 CLI (opencode)
  Optional: clip.exe (Windows clipboard), wt.exe (Windows Terminal)

Environment:
  OPENCODE_SERVER_URL        explicit server URL; empty uses official service discovery
  OPENCODE_SERVER_USERNAME   Basic auth username, default opencode
  OPENCODE_PASSWORD          password, also accepts OPENCODE_SERVER_PASSWORD
  OPENCODE_EXECUTABLE        V2 executable, empty auto-detects
  OPENCODE_TERMINAL          current | wt | cmd | auto
  OC_TIMEOUT                 per-request API timeout in seconds, default 30
  OC_MAX_PAGES               session pages to load, default 20
EOF
}

main() {
  case ${1:-} in --help|-h) usage; return 0;; esac
  need curl jq fzf base64
  OC_BIN=$(resolve_bin)
  case ${1:-} in
    --sessions) ;;
    --projects) ;;
    *) die "Usage: bash $0 --sessions|--projects" ;;
  esac
  resolve_endpoint || die 'No local OpenCode service discovered; start OpenCode V2 or set OPENCODE_SERVER_URL'
  server_ok || die "Cannot reach $OC_BASE"
  if [[ $1 == --sessions ]]; then cmd_sessions; else cmd_projects; fi
}

[[ "${BASH_SOURCE[0]}" == "$0" ]] && main "$@"
