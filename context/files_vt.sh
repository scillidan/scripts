#!/usr/bin/env bash
# Check files and dirs against VirusTotal with vt-cli (free API friendly)
#
# Strategy: hash locally -> look up the hash -> only optionally upload.
# A hash lookup discloses nothing about the file contents and costs 1 request.
# Free Public API: 4 requests/min, 500 requests/day, so calls are paced.
#
# Usage:
#   Windows (Git Bash):
#     Put vt.exe in PATH and run "vt init" once (or set VTCLI_APIKEY).
#     Create a .lnk in the SendTo folder with:
#       Target:    C:\Program Files\Git\bin\bash.exe
#       Arguments: "/c/path/to/files_vt.sh"
#     Windows appends the selected files/folders as extra arguments.
#     Select files/folders > Right-click > Send To > files_vt
#     (A .lnk pointing straight at this .sh also works if .sh is associated
#      with Git Bash; Windows-style paths are converted with cygpath.)
#
#   Linux (Thunar):
#     Edit > Configure custom actions > Add action with command: /path/to/files_vt.sh %F
#
#   Command line:
#     ./files_vt.sh <file1> <file2> ... <dir1> <dir2> ...
#
# Environment (all optional):
#   VT_APIKEY=         API key; otherwise uses VTCLI_APIKEY or "vt init" (~/.vt.toml)
#   VT_INTERVAL=16     seconds between API calls (free key: 4/min -> 16s)
#   VT_MAX_REQUESTS=100  stop after this many API calls in one run (free key: 500/day)
#   VT_MIN_MALICIOUS=1 malicious count that makes a file "FLAGGED"
#   VT_UPLOAD=0        1 = upload files with no VT report (PUBLIC, cannot be undone!)
#   VT_WAIT=0          1 = wait for the uploaded analysis (uses extra requests)
#   VT_PAUSE=0         1 = always pause at the end
#
# Exit status: 0 = all checked files have reports and none were flagged.
#              1 = flagged / unknown (undetermined) / errors / request stop.

error=0
flagged=0
unknown=0
submitted=0
errs=0
requests=0
last_ts=0
stop=0

INTERVAL=${VT_INTERVAL:-16}
MAX_REQUESTS=${VT_MAX_REQUESTS:-100}
MIN_MALICIOUS=${VT_MIN_MALICIOUS:-1}
UPLOAD=${VT_UPLOAD:-0}
WAIT=${VT_WAIT:-0}
PAUSE=${VT_PAUSE:-0}

BASE=${TMPDIR:-/tmp}
LIST=$(mktemp "$BASE/files_vt_list.XXXXXX") || exit 1
OUT=$(mktemp  "$BASE/files_vt_out.XXXXXX")  || exit 1
ERR=$(mktemp  "$BASE/files_vt_err.XXXXXX")  || exit 1
SEEN=$(mktemp "$BASE/files_vt_seen.XXXXXX") || exit 1
FLAGS=$(mktemp "$BASE/files_vt_flags.XXXXXX") || exit 1
trap 'rm -f "$LIST" "$OUT" "$ERR" "$SEEN" "$FLAGS"' 0 1 2 3 15

if ! command -v vt >/dev/null 2>&1; then
    echo "Error: 'vt' not found in PATH. Install vt-cli and put vt/vt.exe in PATH."
    echo "Press Enter to exit..."; read dummy
    exit 1
fi

if [ -z "${VT_APIKEY:-}" ] && [ -z "${VTCLI_APIKEY:-}" ] && [ ! -f "$HOME/.vt.toml" ]; then
    echo "Error: no API key found. Run 'vt init', or set VTCLI_APIKEY / VT_APIKEY."
    echo "Press Enter to exit..."; read dummy
    exit 1
fi

# An explicit VT_APIKEY is handed to vt-cli through its native env var
if [ -n "${VT_APIKEY:-}" ]; then
    VTCLI_APIKEY="$VT_APIKEY"
    export VTCLI_APIKEY
fi

vt_call() {
    vt "$@"
}

# Windows path -> MSYS path (Git Bash / Cygwin)
norm_path() {
    p=$1
    case $p in
        [A-Za-z]:\\*|[A-Za-z]:/*|\\\\*)
            if command -v cygpath >/dev/null 2>&1; then
                p=$(cygpath -u "$p") || return 1
            fi
            ;;
    esac
    printf '%s\n' "$p"
}

file_hash() {
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$1" | awk '{print $1}'
    elif command -v shasum >/dev/null 2>&1; then
        shasum -a 256 "$1" | awk '{print $1}'
    elif command -v openssl >/dev/null 2>&1; then
        openssl dgst -sha256 "$1" | awk '{print $NF}'
    else
        return 1
    fi
}

# Pace the calls: 4 requests/min on the public API, --threads=1 avoids bursts
throttle() {
    [ "$INTERVAL" -le 0 ] && return 0
    now=$(date +%s)
    if [ "$last_ts" -ne 0 ]; then
        elapsed=$((now - last_ts))
        if [ "$elapsed" -lt "$INTERVAL" ]; then
            sleep $((INTERVAL - elapsed))
        fi
    fi
    last_ts=$(date +%s)
}

yaml_num() {
    n=$(sed -n "s/^[[:space:]]*$1:[[:space:]]*\([0-9][0-9]*\).*/\1/p" "$OUT" | sed -n '1p')
    [ -n "$n" ] || n=0
    printf '%s\n' "$n"
}

show_detections() {
    # Print non-empty engine results (only meaningful when something was flagged)
    sed -n 's/^[[:space:]]*result:[[:space:]]*//p' "$OUT" \
        | grep -vE '^(null|~|""|)$' | sed -n '1,10p' \
        | sed 's/^"//; s/"$//' \
        | while IFS= read -r r; do echo "             $r"; done
}

check_file() {
    [ "$stop" -eq 0 ] || return 0

    f=$1
    h=$(file_hash "$f")
    if [ -z "$h" ]; then
        echo "  [ERROR]   cannot hash: $f"
        errs=$((errs + 1)); error=1
        return 0
    fi

    # Same content twice -> 1 request only
    if grep -Fxq "$h" "$SEEN" 2>/dev/null; then
        echo "  [SKIP]    duplicate: $f"
        return 0
    fi

    if [ "$requests" -ge "$MAX_REQUESTS" ]; then
        echo "  [STOP]    request cap reached ($MAX_REQUESTS). Raise VT_MAX_REQUESTS or try later."
        stop=1; error=1
        return 0
    fi
    echo "$h" >> "$SEEN"

    throttle
    requests=$((requests + 1))
    : > "$OUT"; : > "$ERR"
    vt_call file "$h" \
        "--include=last_analysis_stats,last_analysis_results.*.result" \
        --threads=1 --format=yaml -s > "$OUT" 2> "$ERR"
    rc=$?

    if grep -q 'last_analysis_stats' "$OUT" 2>/dev/null; then
        m=$(yaml_num malicious)
        s=$(yaml_num suspicious)
        ha=$(yaml_num harmless)
        u=$(yaml_num undetected)
        if [ "$m" -ge "$MIN_MALICIOUS" ]; then
            echo "  [FLAGGED] $f"
            echo "             sha256=$h"
            echo "             malicious=$m suspicious=$s harmless=$ha undetected=$u"
            show_detections
            echo "$f" >> "$FLAGS"
            flagged=$((flagged + 1)); error=1
        else
            echo "  [OK]      $f  (malicious=$m suspicious=$s harmless=$ha undetected=$u)"
        fi
        return 0
    fi

    # No report. Distinguish "hash unknown to VT" from real API failures.
    if grep -qiE '429|rate.?limit|quota|too many requests' "$ERR" "$OUT" 2>/dev/null; then
        echo "  [STOP]    API rate limit / quota hit. Increase VT_INTERVAL, try later."
        cat "$ERR"
        stop=1; error=1
        return 0
    fi
    if grep -qiE 'not.?found|404|resource not found|NotFoundError' "$ERR" 2>/dev/null; then
        if [ "$UPLOAD" -eq 1 ]; then
            submitted=$((submitted + 1))
            echo "  [UNKNOWN] $f -> no VT report, UPLOADING (file becomes public!)"
            if [ "$requests" -ge "$MAX_REQUESTS" ]; then
                echo "  [STOP]    request cap reached ($MAX_REQUESTS)."
                stop=1; error=1
                return 0
            fi
            throttle
            requests=$((requests + 1))
            if [ "$WAIT" -eq 1 ]; then
                vt_call scan file "$f" --wait \
                    --include=last_analysis_stats --threads=1 --format=yaml -s \
                    > "$OUT" 2> "$ERR"
                echo "  [UPLOADED] analysis result:"
                grep -E 'last_analysis_stats|malicious:|suspicious:|undetected:|status:' "$OUT" \
                    | sed 's/^/             /'
            else
                vt_call scan file "$f" --threads=1 -s > "$OUT" 2> "$ERR"
                id=$(awk '{print $NF}' "$OUT" | sed -n '1p')
                echo "  [UPLOADED] analysis id: $id"
                echo "             check later with: vt analysis $id"
            fi
            if [ -s "$ERR" ]; then cat "$ERR"; fi
        else
            unknown=$((unknown + 1))
            error=1
            echo "  [UNKNOWN] $f"
            echo "             sha256=$h"
            echo "             No report in VT. Nothing was uploaded."
            echo "             To submit (PUBLIC!): VT_UPLOAD=1 $0 \"$f\""
        fi
        return 0
    fi

    echo "  [ERROR]   VT lookup failed (rc=$rc): $f"
    [ -s "$ERR" ] && cat "$ERR"
    [ -s "$OUT" ] && cat "$OUT"
    errs=$((errs + 1)); error=1
    return 0
}

echo "VirusTotal hash check (free API: paced ${INTERVAL}s between calls, cap $MAX_REQUESTS)"
for target in "$@"; do
    [ "$stop" -eq 0 ] || break
    t=$(norm_path "$target") || t="$target"
    if [ -d "$t" ]; then
        echo "Scanning folder: $target"
        find "$t" -type f -print > "$LIST"
        while IFS= read -r f; do
            [ "$stop" -eq 0 ] || break
            check_file "$f"
        done < "$LIST"
    elif [ -f "$t" ]; then
        check_file "$t"
    else
        echo "Error: not a file or folder: $target"
        errs=$((errs + 1)); error=1
    fi
done

echo "------------------------------------------------------------"
echo "Checked: $(wc -l < "$SEEN" | tr -d ' ') file(s) | API requests: $requests"
echo "Flagged: $flagged | Unknown (no VT report): $unknown | Uploaded: $submitted | Errors: $errs"
if [ -s "$FLAGS" ]; then
    echo "Flagged files:"
    while IFS= read -r f; do echo "  $f"; done < "$FLAGS"
fi
if [ "$unknown" -gt 0 ] && [ "$UPLOAD" -eq 0 ]; then
    echo "Note: 'Unknown' != clean. VT has no report for those hashes."
fi
if [ "$submitted" -gt 0 ] && [ "$WAIT" -eq 0 ]; then
    echo "Note: uploads are still being analysed. Fetch results later with 'vt analysis <id>'."
fi
echo "Note: 0 detections is not a proof of safety; VT aggregates, it does not protect."
echo "Report pages: https://www.virustotal.com/gui/file/<sha256>"

if { [ "$error" -ne 0 ] || [ "$unknown" -gt 0 ] || [ "$submitted" -gt 0 ] || [ "$PAUSE" -eq 1 ]; } && [ -t 0 ]; then
    echo "Press Enter to exit..."
    read dummy
fi

exit $error
