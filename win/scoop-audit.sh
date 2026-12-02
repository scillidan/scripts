#!/usr/bin/env bash
# =====================================================================
#  scoop-audit
#  Classify INSTALLED Scoop manifests after a SCOOP root migration.
#
#  No PowerShell, no jq, no Python, no execution policy, no signature.
#  Only standard Git Bash tools: bash, awk (mawk/gawk), sed, find, sort,
#  date, mkdir. Read-only: it never installs, uninstalls, resets or
#  modifies any package.
#
#  Scope: %SCOOP%\apps\ only. A bucket manifest named <pkg>.json is copied
#  by Scoop into the version directory. Scoop >= 0.6.0 names it
#  scoop-manifest.json (and scoop-install.json); older installs still have
#  manifest.json / install.json. The canonical installed path is therefore
#  apps/<pkg>/current/scoop-manifest.json, falling back to manifest.json,
#  exactly as Scoop's own installed_manifest() does. If the current junction
#  is absent (NO_JUNCTION), the newest version directory containing either
#  file is used instead. Directories with no installed manifest are skipped.
#
#  All manifest properties are collected into seven field groups. Runtime
#  lifecycle hook scripts are scanned against eight migration audit groups.
#  Every installed package is then routed to exactly ONE of two lists.
#
#  Classification rule (mutually exclusive):
#    reinstall.txt  - hook side effects outside the Scoop root that
#                     "scoop reset" cannot restore (High / Review:
#                     A1 registry, A2 service/task, A3 env var / PATH,
#                     A5 hook-created shortcut / COM, A6 path baked into
#                     config content, A7 hard-coded drive path,
#                     A8 installer / MSI), OR a "psmodule" field (the
#                     PSModulePath junction is not rebuilt by reset),
#                     OR (-c) any installer / innosetup field.
#    reset.txt      - all other installed packages. After a root move the
#                     current junction, shims, start-menu shortcuts, PATH
#                     entries, env vars and persist links all carry stale
#                     absolute paths, so the remaining packages need reset.
#                     A4-Check (one-time data copy into persist) stays here.
#
#  Lines in both files are bare app names = bucket manifest basename
#  WITHOUT ".json" (e.g. "7zip"), one per line, sorted, no header, no BOM.
#  Ready for: Get-Content reset.txt | % { scoop reset $_ }
#
#  Usage:
#    bash scoop-audit
#    ./scoop-audit -r E:/Scoop -o D:/scoop-audit-output -g -c
#
#  Options:
#    -r ROOT   Override the Scoop root (default: %SCOOP%, else %USERPROFILE%\scoop)
#    -o DIR    Output directory (default: ./scoop-audit-output)
#    -g        Also scan %SCOOP_GLOBAL%\apps (or %ProgramData%\scoop\apps)
#    -c        Conservative: also reinstall packages with installer/innosetup
#    -v        Verbose _temp report: full hook script text instead of a preview
#    -h        Show this help
#
#  Output layout (intermediate files are kept, never auto-cleaned):
#    scoop-audit-output/
#      reset.txt          FINAL - one pkg name per line
#      reinstall.txt      FINAL - one pkg name per line
#      _temp/<stamp>/     INTERMEDIATE - all other artifacts
#        classification.tsv   app / action / reason / level / audit tags
#        report.txt           full human readable report
#        summary.csv          one row per installed package
#        fields.csv           one row per manifest field instance
#        findings.csv         one row per runtime hook script line
#        high-review.csv      findings.csv filtered to High / Review
#        priority-apps.csv    summary.csv filtered to High / Review
#        collection.jsonl     one JSON object per package
#        reset.raw            unsorted names before dedup
#        reinstall.raw        unsorted names before dedup
#        manifests.tsv        scanned input list
#        collect.awk          generated awk program
# =====================================================================

set -u
set -o pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OUTBASE="$SCRIPT_DIR/scoop-audit-output"
ROOT=""
INCLUDE_GLOBAL=0
VERBOSE=0
CONSERVATIVE=0

usage() {
    sed -n '2,/^[^#]/p' "$0" | sed '$d' | sed 's/^# \{0,1\}//'
    exit 0
}

while getopts ":r:o:gcvh" opt; do
    case "$opt" in
        r) ROOT="$OPTARG" ;;
        o) OUTBASE="$OPTARG" ;;
        g) INCLUDE_GLOBAL=1 ;;
        c) CONSERVATIVE=1 ;;
        v) VERBOSE=1 ;;
        h) usage ;;
        :) echo "ERROR: -$OPTARG needs an argument" >&2; exit 1 ;;
        *) echo "ERROR: unknown option -$OPTARG" >&2; exit 1 ;;
    esac
done

# ---------------------------------------------------------------------
# Windows path -> MSYS path. Git Bash provides cygpath; keep a manual
# fallback so the script also works on a plain Linux host or a trimmed MSYS.
# ---------------------------------------------------------------------
win2msys() {
    local p="$1" d rest
    if command -v cygpath >/dev/null 2>&1; then
        local c
        if c="$(cygpath -u -- "$p" 2>/dev/null)" && [ -n "$c" ]; then
            printf '%s' "$c"; return 0
        fi
    fi
    p="${p//\\//}"
    if [[ "$p" =~ ^([A-Za-z]):/(.*)$ ]]; then
        d="$(printf '%s' "${BASH_REMATCH[1]}" | tr 'A-Z' 'a-z')"
        rest="${BASH_REMATCH[2]}"
        printf '/%s/%s' "$d" "$rest"
    else
        printf '%s' "$p"
    fi
}

if [ -z "$ROOT" ]; then
    if [ -n "${SCOOP:-}" ]; then
        ROOT="$(win2msys "$SCOOP")"
    elif [ -n "${USERPROFILE:-}" ]; then
        ROOT="$(win2msys "$USERPROFILE")/scoop"
    else
        ROOT="$HOME/scoop"
    fi
else
    ROOT="$(win2msys "$ROOT")"
fi

if [ -n "${SCOOP_GLOBAL:-}" ]; then
    GLOBAL_ROOT="$(win2msys "$SCOOP_GLOBAL")"
elif [ -n "${ProgramData:-}" ]; then
    GLOBAL_ROOT="$(win2msys "$ProgramData")/scoop"
else
    GLOBAL_ROOT="/c/ProgramData/scoop"
fi

OUT="$(win2msys "$OUTBASE")"

if [ ! -d "$ROOT/apps" ]; then
    echo "ERROR: apps directory not found: $ROOT/apps" >&2
    echo "       Use -r to point at your Scoop root, e.g. -r E:/Scoop" >&2
    exit 1
fi

STAMP="$(date +%Y%m%d-%H%M%S 2>/dev/null || echo manual)"
TEMP="$OUT/_temp/$STAMP"
if [ -e "$TEMP" ]; then
    n=2
    while [ -e "${TEMP}-$n" ]; do n=$((n + 1)); done
    TEMP="${TEMP}-$n"
fi
mkdir -p "$TEMP" || { echo "ERROR: cannot create $TEMP" >&2; exit 1; }
# NOTE: no trap / no rm. Every intermediate file is intentionally kept.

LIST="$TEMP/manifests.tsv"
AWKPROG="$TEMP/collect.awk"
: > "$LIST"

RESET_FINAL="$OUT/reset.txt"
REINSTALL_FINAL="$OUT/reinstall.txt"
RESET_RAW="$TEMP/reset.raw"
REINSTALL_RAW="$TEMP/reinstall.raw"
: > "$RESET_RAW"
: > "$REINSTALL_RAW"

# ---------------------------------------------------------------------
# Build the input list: one row per installed package.
# Columns: app, scope, manifest path, recorded architecture (install.json)
# ---------------------------------------------------------------------
SKIPPED=0
scan_apps() {
    local base="$1" scope="$2" d app mf cand arch installdir f
    [ -d "$base" ] || return 0
    for d in "$base"/*; do
        [ -d "$d" ] || continue
        app="$(basename "$d")"
        [ "$app" = "scoop" ] && continue

        # Same precedence as Scoop's installed_manifest(): scoop-manifest.json
        # first, then legacy manifest.json.
        mf=""
        for f in "$d/current/scoop-manifest.json" "$d/current/manifest.json"; do
            if [ -f "$f" ]; then mf="$f"; break; fi
        done
        if [ -z "$mf" ]; then
            # No current junction: newest version dir, by version sort.
            cand="$(ls -1d "$d"/*/scoop-manifest.json "$d"/*/manifest.json 2>/dev/null | sort -V | tail -n 1)"
            [ -n "$cand" ] && mf="$cand"
        fi
        if [ -z "$mf" ] || [ ! -f "$mf" ]; then
            SKIPPED=$((SKIPPED + 1))
            continue
        fi

        installdir="$(dirname "$mf")"
        arch=""
        for f in "$installdir/scoop-install.json" "$installdir/install.json"; do
            if [ -f "$f" ]; then
                arch="$(sed -n 's/.*"architecture"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$f" | head -n 1)"
                break
            fi
        done
        printf '%s\t%s\t%s\t%s\n' "$app" "$scope" "$mf" "$arch" >> "$LIST"
    done
}

scan_apps "$ROOT/apps" "User"
[ "$INCLUDE_GLOBAL" -eq 1 ] && scan_apps "$GLOBAL_ROOT/apps" "Global"

PKGCOUNT="$(wc -l < "$LIST" | tr -d ' ')"

# UTF-8 BOM + headers, so Excel on Windows opens the intermediate CSVs.
BOM=$'\357\273\277'
printf '%s%s\n' "$BOM" 'App,Scope,Version,RecordedArchitecture,ManifestPath,GroupsPresent,PresentFields,FieldCount,HookScriptCount,AuditTags,MaxLevel' > "$TEMP/summary.csv"
printf '%s%s\n' "$BOM" 'App,Scope,Version,Group,Field,Location,ScopeKind,ValueType,ValueJson' > "$TEMP/fields.csv"
printf '%s%s\n' "$BOM" 'App,Scope,Version,Hook,Location,Level,AuditTags,Keywords,PathVariables,OtherVariables,EnvVariables,Helpers,Script' > "$TEMP/findings.csv"
printf '%s%s\n' "$BOM" 'App,Scope,Version,Hook,Location,Level,AuditTags,Keywords,PathVariables,OtherVariables,EnvVariables,Helpers,Script' > "$TEMP/high-review.csv"
printf '%s%s\n' "$BOM" 'App,Scope,Version,RecordedArchitecture,ManifestPath,GroupsPresent,PresentFields,FieldCount,HookScriptCount,AuditTags,MaxLevel' > "$TEMP/priority-apps.csv"
printf 'App\tScope\tVersion\tAction\tReason\tLevel\tAuditTags\n' > "$TEMP/classification.tsv"
: > "$TEMP/report.txt"
: > "$TEMP/collection.jsonl"

# ---------------------------------------------------------------------
# The awk program does all JSON parsing, grouping, auditing, classification
# and intermediate output. It is kept in _temp for inspection.
# ---------------------------------------------------------------------
cat > "$AWKPROG" <<'AWKEOF'
# ---------- CSV / JSON helpers ----------
function init_esc() {
    # Build escape sequences with sprintf so neither mawk nor gawk has to
    # interpret a backslash inside a gsub() replacement string.
    BS   = sprintf("%c", 92)
    B2   = BS BS
    BQ   = BS "\""
    QQ   = "\"\""
    NL   = BS "n"
    CRS  = BS "r"
    TABS = BS "t"
}
function csv(v,   out, i, c) {
    out = ""
    for (i = 1; i <= length(v); i++) {
        c = substr(v, i, 1)
        if (c == "\"") out = out QQ
        else if (c == "\r") out = out CRS
        else if (c == "\n") out = out NL
        else if (c == "\t") out = out TABS
        else out = out c
    }
    return "\"" out "\""
}
function jstr(v,   out, i, c) {
    out = ""
    for (i = 1; i <= length(v); i++) {
        c = substr(v, i, 1)
        if (c == "\\") out = out B2
        else if (c == "\"") out = out BQ
        else if (c == "\r") out = out CRS
        else if (c == "\n") out = out NL
        else if (c == "\t") out = out TABS
        else out = out c
    }
    return "\"" out "\""
}
function r9(a, b, c, d, e, f, g, h, i) {
    return csv(a) "," csv(b) "," csv(c) "," csv(d) "," csv(e) "," \
           csv(f) "," csv(g) "," csv(h) "," csv(i)
}
function r11(a, b, c, d, e, f, g, h, i, j, k) {
    return csv(a) "," csv(b) "," csv(c) "," csv(d) "," csv(e) "," \
           csv(f) "," csv(g) "," csv(h) "," csv(i) "," csv(j) "," csv(k)
}
function r13(a, b, c, d, e, f, g, h, i, j, k, l, m) {
    return csv(a) "," csv(b) "," csv(c) "," csv(d) "," csv(e) "," \
           csv(f) "," csv(g) "," csv(h) "," csv(i) "," csv(j) "," \
           csv(k) "," csv(l) "," csv(m)
}

# ---------- Field groups ----------
function groupof(f) {
    if (f == "bin" || f == "shortcuts" || f == "env_add_path" || f == "env_set" || f == "persist" || f == "architecture") return "G1-LinkingAndActivation"
    if (f == "installer" || f == "uninstaller" || f == "pre_install" || f == "post_install" || f == "pre_uninstall" || f == "post_uninstall") return "G2-LifecycleHooks"
    if (f == "url" || f == "hash" || f == "extract_dir" || f == "extract_to" || f == "innosetup") return "G3-AcquisitionAndExtraction"
    if (f == "depends" || f == "suggest") return "G4-DependenciesAndSuggestions"
    if (f == "psmodule" || f == "notes") return "G5-ShellIntegrationAndNotes"
    if (f == "version" || f == "description" || f == "homepage" || f == "license" || f == "checkver" || f == "autoupdate" || f == "cookie" || f == "$schema" || f == "##" || f == "_comment" || f == "msi") return "G6-MetadataAndMaintenance"
    return "G7-Unclassified"
}

# ---------- Audit groups (lowercase ERE, portable to mawk/gawk) ----------
function init_audit() {
    ATAG[1]="A1-Registry"; ARE[1]="hkcu:|hklm:|hkcr:|hkey_current_user|hkey_local_machine|hkey_classes_root|registry::|reg[.]exe|reg add|reg import|reg delete|reg query|new-itemproperty|remove-itemproperty|set-itemproperty|get-itemproperty|set-item [$]rkey|[$][{]hive[}]|[$]hive"; ALEVEL[1]="High"
    ATAG[2]="A2-ServiceAndTask"; ARE[2]="new-service|get-service|stop-service|sc[.]exe|sc create|sc delete|sc qc|sc stop|schtasks|register-scheduledtask|regsvr32|rundll32|netsh|set-executionpolicy|(^|[^a-z])assoc([^a-z]|$)|(^|[^a-z])ftype([^a-z]|$)"; ALEVEL[2]="High"
    ATAG[3]="A3-EnvironmentAndPath"; ARE[3]="set-envvar|get-envvar|add-path|remove-path|setenvironmentvariable|getenvironmentvariables|[$]env:path|[$][{]path[}]|[$]env:(cmder_root|dotnet_root|gopath|gradle_user_home|scoop|scoop_global|duplicati_svc_installed)|%[a-z_]*(root|launcher)%"; ALEVEL[3]="High"
    ATAG[4]="A4-ExternalDirectories"; ARE[4]="[$]env:(appdata|localappdata|userprofile|programdata|programfiles|public|temp|tmp|systemroot|windir)|%appdata%|%localappdata%|%userprofile%|%programdata%|start menu|commonstartmenu|specialfolder|getfolderpath|roaming|system32|program files"; ALEVEL[4]="Check"
    ATAG[5]="A5-ShortcutAndCOM"; ARE[5]="wscript[.]shell|createshortcut|targetpath|workingdirectory|iconlocation|[.]lnk|[.]url|startmenu_shortcut|shortcut_folder|new-object[ \t]+-com"; ALEVEL[5]="High"
    ATAG[6]="A6-PathBakedIntoConfig"; ARE[6]="[{][{][a-z_]*_dir[}][}]|[$]dir[ \t]*-replace|[$]root[ \t]*=[ \t]*\"[$]dir\"|setup_path=|writealltext|forward_slash_dir|[$]app_path|[$]git_path|[$]7zip_dir|c:/apache24|c:[\\\\]python27"; ALEVEL[6]="Review"
    ATAG[7]="A7-HardcodedDrivePath"; ARE[7]=""; ALEVEL[7]="Review"
    ATAG[8]="A8-InstallerAndMSI"; ARE[8]="expand-msiarchive|msiexec|innosetup|installdir|datadir|targetdir"; ALEVEL[8]="Review"
    AN = 8
}
function rank(l) { if (l=="High") return 3; if (l=="Review") return 2; if (l=="Check") return 1; return 0 }
function maxlevel(a, b) { return rank(a) >= rank(b) ? a : b }
function hits(s, re,   out, m, cnt, acc) {
    out = ""; cnt = 0; acc = s
    while (match(acc, re)) {
        m = substr(acc, RSTART, RLENGTH)
        if (index(out, m) == 0) out = out (out == "" ? "" : ", ") m
        cnt++
        acc = substr(acc, RSTART + RLENGTH)
        if (cnt > 40) break
    }
    return out
}
function a7hits(s,   out, i, c, d, e, m, prev2) {
    # Detect a drive-letter absolute path literal without relying on
    # bracket-expression handling of a backslash (mawk vs gawk differ).
    # A drive letter must be a standalone letter, so "HKCU:\Software"
    # (registry hive) is not mistaken for a path.
    out = ""
    for (i = 2; i <= length(s) - 2; i++) {
        c = substr(s, i, 1)
        if (c != ":") continue
        d = substr(s, i + 1, 1)
        e = substr(s, i + 2, 1)
        prev2 = (i >= 3 ? substr(s, i - 2, 1) : " ")
        if ((d == "/" || d == "\\") && e ~ /[a-z0-9]/ && \
            substr(s, i - 1, 1) ~ /[a-z]/ && prev2 ~ /[^a-z]/) {
            m = substr(s, i - 1, 3)
            if (index(out, m) == 0) out = out (out == "" ? "" : ", ") m
            i += 2
        }
    }
    return out
}
function run_audit(text,   lc, probe, k, i, tags, kws, lvl) {
    tags = ""; kws = ""; lvl = "None"
    lc = tolower(text)
    for (i = 1; i <= AN; i++) {
        probe = lc
        if (ATAG[i] == "A7-HardcodedDrivePath") {
            gsub(/https?:\/\//, " ", probe)
            k = a7hits(probe)
        } else k = hits(probe, ARE[i])
        if (k != "") {
            tags = tags (tags == "" ? "" : ", ") ATAG[i]
            kws  = kws  (kws  == "" ? "" : " | ") ATAG[i] ": " k
            lvl  = maxlevel(lvl, ALEVEL[i])
        }
    }
    A_TAGS = tags; A_LEVEL = lvl; A_KWS = kws
}

# ---------- Variable / helper references ----------
function init_vars(  i, n) {
    n = split("dir persist_dir original_dir scoopdir globaldir bucketsdir cachedir modulesdir cfgpath oldscoopdir", PATHV, " ")
    NPV = n
    n = split("app architecture cmd cfg global manifest version fname purge true false null", OTHERV, " ")
    NOV = n
    n = split("appdir versiondir shimdir persistdir basedir shortcut_folder startmenu_shortcut friendly_path get_config Invoke-ExternalCommand Expand-MsiArchive Invoke-HookScript persist_data unlink_persist_data Add-Path Remove-Path Set-EnvVar Get-EnvVar shim rm_shim ensure is_admin substitute install_info installed_manifest current_version Select-CurrentVersion Get-CommandPath", HELPER, " ")
    NH = n
}
function inlist(name, arr, n,   i) { for (i = 1; i <= n; i++) if (tolower(arr[i]) == tolower(name)) return 1; return 0 }
function refs(text,   rest, m, nm, pv, ov, ev, helpers, lc2, i) {
    pv = ""; ov = ""; ev = ""; helpers = ""
    rest = text
    while (match(rest, /[$][{]?[A-Za-z_][A-Za-z0-9_]*([:][A-Za-z_][A-Za-z0-9_]*)?[}]?/)) {
        m = substr(rest, RSTART, RLENGTH)
        nm = m
        gsub(/[$]/, "", nm); gsub(/[{}]/, "", nm)
        if (index(nm, "env:") == 1) {
            if (index(ev, nm) == 0) ev = ev (ev == "" ? "" : ", ") nm
        } else if (inlist(nm, PATHV, NPV)) {
            if (index(pv, nm) == 0) pv = pv (pv == "" ? "" : ", ") nm
        } else if (inlist(nm, OTHERV, NOV)) {
            if (index(ov, nm) == 0) ov = ov (ov == "" ? "" : ", ") nm
        }
        rest = substr(rest, RSTART + RLENGTH)
    }
    lc2 = tolower(text)
    for (i = 1; i <= NH; i++) {
        if (index(lc2, tolower(HELPER[i])) > 0) {
            if (index(helpers, HELPER[i]) == 0) helpers = helpers (helpers == "" ? "" : ", ") HELPER[i]
        }
    }
    R_PV = pv; R_OV = ov; R_EV = ev; R_H = helpers
}

# ---------- Minimal JSON recursive-descent parser ----------
function ws(i,   c) {
    while (i <= N) {
        c = substr(S, i, 1)
        if (c == " " || c == "\t" || c == "\r" || c == "\n") i++
        else break
    }
    return i
}
function pstr(i,   out, c, e, hex) {
    out = ""; i++
    while (i <= N) {
        c = substr(S, i, 1)
        if (c == "\"") { STR = out; return i + 1 }
        if (c == "\\") {
            i++; e = substr(S, i, 1)
            if (e == "n") out = out "\n"
            else if (e == "r") out = out "\r"
            else if (e == "t") out = out "\t"
            else if (e == "b") out = out "\b"
            else if (e == "f") out = out "\f"
            else if (e == "u") { hex = substr(S, i + 1, 4); out = out "\\u" hex; i += 4 }
            else out = out e
            i++
        } else { out = out c; i++ }
    }
    STR = out; return i
}
function addleaf(path, loc, field, scope, val, kind,   k) {
    k = ++LEAFN
    LPATH[k] = path; LLOC[k] = loc; LFIELD[k] = field; LSCOPE[k] = scope
    LVAL[k] = val; LKIND[k] = kind
    if (kind == "str" && path == "version" && loc == "Root") VERSION = val
}
function addfield(loc, field, scope, vs,   k) {
    k = ++FRN
    FRLOC[k] = loc; FRFIELD[k] = field; FRSCOPE[k] = scope
    FRSTART[k] = vs; FREND[k] = vs; FRTYPE[k] = "Object"
    return k
}
function pval(i, path, loc, field, scope, role,   c, j, k, idx, t) {
    i = ws(i); if (i > N) return i
    c = substr(S, i, 1)
    if (c == "\"") {
        j = pstr(i)
        addleaf(path, loc, field, scope, STR, "str")
        return j
    }
    if (c == "{") return pobj(i, path, loc, field, scope, role)
    if (c == "[") {
        i++; idx = 0
        while (i <= N) {
            i = ws(i); c = substr(S, i, 1)
            if (c == "]") return i + 1
            if (c == ",") { i++; continue }
            j = pval(i, path "[" idx "]", loc, field, scope, "FIELD")
            idx++; i = j
            i = ws(i); if (substr(S, i, 1) == ",") i++
        }
        return i
    }
    j = i
    while (j <= N) {
        c = substr(S, j, 1)
        if (c == "," || c == "}" || c == "]" || c == " " || c == "\t" || c == "\r" || c == "\n") break
        j++
    }
    t = substr(S, i, j - i)
    addleaf(path, loc, field, scope, t, "scalar")
    return j
}
function pobj(i, path, loc, field, scope, role,   c, j, key, vs, ve, fr, cl, cf, cs, cr, cp, t) {
    i++
    while (i <= N) {
        i = ws(i)
        c = substr(S, i, 1)
        if (c == "}") return i + 1
        if (c == ",") { i++; continue }
        if (c != "\"") { i++; continue }
        j = pstr(i); key = STR; i = j
        i = ws(i); if (substr(S, i, 1) == ":") i++
        vs = ws(i)

        fr = 0; cl = loc; cf = field; cs = scope; cr = "FIELD"
        cp = (path == "" ? key : path "." key)

        if (role == "TOP") {
            cf = key; cl = "Root"; cs = "Runtime"
            if (key == "autoupdate") cr = "AUTO"
            else if (key == "architecture") cr = "ARCH"
            fr = addfield(cl, cf, cs, vs)
        } else if (role == "ARCH") {
            cr = "ARCHCHILD"; cl = "Architecture." key; cs = "Runtime"; cp = key
        } else if (role == "AUTOARCH") {
            cr = "ARCHCHILD"; cl = "Autoupdate.Architecture." key; cs = "Template"; cp = key
        } else if (role == "AUTO") {
            cf = key; cl = "Autoupdate"; cs = "Template"
            if (key == "architecture") cr = "AUTOARCH"
            fr = addfield(cl, cf, cs, vs)
        } else if (role == "ARCHCHILD") {
            cf = key; fr = addfield(cl, cf, cs, vs)
        }

        ve = pval(vs, cp, cl, cf, cs, cr)
        if (fr > 0) {
            FREND[fr] = ve
            t = substr(S, vs, ve - vs)
            if (t ~ /^[[:space:]]*\{/) FRTYPE[fr] = "Object"
            else if (t ~ /^[[:space:]]*\[/) FRTYPE[fr] = "Array"
            else if (t ~ /^[[:space:]]*"/) FRTYPE[fr] = "String"
            else FRTYPE[fr] = "Scalar"
        }
        i = ve
        i = ws(i); if (substr(S, i, 1) == ",") i++
    }
    return i
}

# ---------- Per-package processing ----------
function process(line,   a, f, ln, i, k, vj, g, groups, fields, seen, tag, lvl, hooks, tags, kws, level, pv, ov, ev, helpers, script, js, has_ps, has_inst, has_inno, g1, action, reason) {
    split(line, a, "\t")
    APP = a[1]; SCOPE = a[2]; MPATH = a[3]; RECARCH = a[4]
    VERSION = ""
    FRN = 0; LEAFN = 0

    S = ""; f = MPATH
    close(f)
    while ((getline ln < f) > 0) S = S ln "\n"
    close(f)
    N = length(S)
    start = index(S, "{")
    if (start < 1) { return }
    pval(start, "", "", "", "Runtime", "TOP")

    # ---- field records ----
    groups = ""; fields = ""
    has_ps = 0; has_inst = 0; has_inno = 0; g1 = 0
    for (i = 1; i <= FRN; i++) {
        vj = substr(S, FRSTART[i], FREND[i] - FRSTART[i])
        g = groupof(FRFIELD[i])
        print r9(APP, SCOPE, VERSION, g, FRFIELD[i], FRLOC[i], FRSCOPE[i], FRTYPE[i], vj) >> FIELDS
        GCOUNT[g]++
        if (index(groups, g) == 0) groups = groups (groups == "" ? "" : ", ") g
        if (index(fields, FRFIELD[i]) == 0) fields = fields (fields == "" ? "" : ", ") FRFIELD[i]
        if (FRSCOPE[i] == "Runtime") {
            if (FRFIELD[i] == "psmodule") has_ps = 1
            if (FRFIELD[i] == "installer") has_inst = 1
            if (FRFIELD[i] == "innosetup") has_inno = 1
            if (g == "G1-LinkingAndActivation") g1++
        }
    }
    if (groups != "") {
        n = split(groups, seen, ", ")
        for (i = 1; i <= n; i++) GAPPN[seen[i]]++
    }

    # ---- hook findings ----
    hooks = 0; tags = ""; level = "None"
    for (k = 1; k <= LEAFN; k++) {
        if (LKIND[k] != "str") continue
        if (LSCOPE[k] != "Runtime") continue
        if (groupof(LFIELD[k]) != "G2-LifecycleHooks") continue
        if (index(LPATH[k], ".keep") > 0 || index(LPATH[k], "._comment") > 0 || index(LPATH[k], ".##") > 0) continue

        script = LVAL[k]
        run_audit(script)
        refs(script)
        pv = R_PV; ov = R_OV; ev = R_EV; helpers = R_H
        tag = A_TAGS; lvl = A_LEVEL; kws = A_KWS

        print r13(APP, SCOPE, VERSION, LFIELD[k], LLOC[k], lvl, tag, kws, pv, ov, ev, helpers, script) >> FINDINGS
        if (lvl == "High" || lvl == "Review")
            print r13(APP, SCOPE, VERSION, LFIELD[k], LLOC[k], lvl, tag, kws, pv, ov, ev, helpers, script) >> HIGH

        hooks++
        level = maxlevel(level, lvl)
        if (tag != "") {
            nn = split(tag, seen, ", ")
            for (i = 1; i <= nn; i++) if (index(tags, seen[i]) == 0) tags = tags (tags == "" ? "" : ", ") seen[i]
        }
        FN++
        RPTF[FN] = sprintf("  [%-6s] %-28s %-16s %-26s %s", lvl, APP, LFIELD[k], tag, (VERBOSE ? script : substr(script, 1, 150) (length(script) > 150 ? "..." : "")))
        if (pv != "" || ev != "" || helpers != "")
            RPTF[FN] = RPTF[FN] sprintf("\n            path-vars: %s | env-vars: %s | helpers: %s", pv, ev, helpers)
    }

    # ---- classification: exactly one final list per package ----
    action = "reset"; reason = ""
    if (level == "High" || level == "Review") {
        action = "reinstall"
        reason = "hook side effects reset cannot restore (" level "): " tags
    } else if (has_ps) {
        action = "reinstall"
        reason = "psmodule: PSModulePath junction is not rebuilt by reset"
    } else if (CONSERVATIVE && (has_inst || has_inno)) {
        action = "reinstall"
        reason = "conservative: installer/innosetup field present"
    } else {
        action = "reset"
        reason = (g1 > 0 ? "G1 linking/activation fields need re-linking" : "current junction / default re-link")
        if (level == "Check") reason = reason "; A4 one-time data copy only"
    }
    print APP >> (action == "reset" ? RESETFILE : REINSTALLFILE)
    printf("%s\t%s\t%s\t%s\t%s\t%s\t%s\n", APP, SCOPE, VERSION, action, reason, level, tags) >> CLASSFILE
    CN++
    RPTC[CN] = sprintf("  %-8s %-30s %-6s %s", action, APP, level, reason)
    N_RESET += (action == "reset" ? 1 : 0)
    N_REINSTALL += (action == "reinstall" ? 1 : 0)

    # ---- intermediate summary ----
    print r11(APP, SCOPE, VERSION, RECARCH, MPATH, groups, fields, FRN, hooks, tags, level) >> SUMMARY
    if (level == "High" || level == "Review")
        print r11(APP, SCOPE, VERSION, RECARCH, MPATH, groups, fields, FRN, hooks, tags, level) >> PRIORITY

    js = "{\"app\":" jstr(APP) ",\"scope\":" jstr(SCOPE) ",\"version\":" jstr(VERSION) \
         ",\"recordedArchitecture\":" jstr(RECARCH) ",\"manifestPath\":" jstr(MPATH) \
         ",\"groupsPresent\":" jstr(groups) ",\"presentFields\":" jstr(fields) \
         ",\"fieldCount\":" FRN ",\"hookScriptCount\":" hooks \
         ",\"auditTags\":" jstr(tags) ",\"maxLevel\":" jstr(level) \
         ",\"action\":" jstr(action) ",\"reason\":" jstr(reason) "}"
    print js >> JSONL

    PN++
    RPTS[PN] = sprintf("  [%-6s] %-30s v%-20s fields=%-4d hooks=%-4d %s", level, APP, VERSION, FRN, hooks, tags)
    APPS++
    FIELDS_TOTAL += FRN
    HOOKS_TOTAL += hooks
}

BEGIN {
    FS = "\t"
    init_esc(); init_audit(); init_vars()
    FIELDS = FIELDCSV; SUMMARY = SUMMARYCSV; FINDINGS = FINDINGCSV
    HIGH = HIGHCSV; PRIORITY = PRIORITYCSV; JSONL = JSONLFILE; RPT = REPORTFILE
    RESETFILE = RESETRAW; REINSTALLFILE = REINSTALLRAW; CLASSFILE = CLASSCSV
    VERBOSE = VERBOSEFLAG; CONSERVATIVE = CONSERVATIVEFLAG
    APPS = 0; FIELDS_TOTAL = 0; HOOKS_TOTAL = 0; PN = 0; FN = 0; CN = 0
    N_RESET = 0; N_REINSTALL = 0

    while ((getline line < LISTFILE) > 0) {
        if (line == "") continue
        process(line)
    }
    close(LISTFILE)

    print "Scoop installed-manifest collector (standalone sh + awk)" >> RPT
    print "--------------------------------------------------------" >> RPT
    print "User root    : " USERROOT >> RPT
    if (INCLUDEGLOBAL != "0") print "Global root  : " GLOBALROOT >> RPT
    print "Output       : " OUTDIR >> RPT
    print "Temp         : " TEMPDIR >> RPT
    print "Packages     : " APPS >> RPT
    print "Field records: " FIELDS_TOTAL >> RPT
    print "Hook scripts : " HOOKS_TOTAL >> RPT
    print "Skipped dirs : " SKIPPED " (no installed manifest found)" >> RPT
    print "Action reset : " N_RESET >> RPT
    print "Action reinstall: " N_REINSTALL >> RPT
    print "" >> RPT
    print "--- Field group coverage across installed packages ---" >> RPT
    split("G1-LinkingAndActivation G2-LifecycleHooks G3-AcquisitionAndExtraction G4-DependenciesAndSuggestions G5-ShellIntegrationAndNotes G6-MetadataAndMaintenance G7-Unclassified", ORDER, " ")
    for (i = 1; i <= 7; i++) {
        g = ORDER[i]
        printf("  %-34s %5d instances / %4d apps\n", g, GCOUNT[g] + 0, GAPPN[g] + 0) >> RPT
    }
    print "" >> RPT
    print "--- Classification (reset.txt / reinstall.txt) ---" >> RPT
    for (i = 1; i <= CN; i++) print RPTC[i] >> RPT
    print "" >> RPT
    print "--- Installed packages ---" >> RPT
    for (i = 1; i <= PN; i++) print RPTS[i] >> RPT
    print "" >> RPT
    print "--- Lifecycle hook audit ---" >> RPT
    for (i = 1; i <= FN; i++) print RPTF[i] >> RPT
    print "" >> RPT
    print "Levels: High = state outside the Scoop root; Review = stale path in config or installer side effects; Check = external directory touched." >> RPT
    print "Only reset.txt and reinstall.txt are final deliverables. Everything else lives in _temp and is kept." >> RPT
    print "" >> RPT
    print "Done. Read-only collection; no package was modified." >> RPT
}
AWKEOF

awk -v LISTFILE="$LIST" \
    -v FIELDCSV="$TEMP/fields.csv" \
    -v SUMMARYCSV="$TEMP/summary.csv" \
    -v FINDINGCSV="$TEMP/findings.csv" \
    -v HIGHCSV="$TEMP/high-review.csv" \
    -v PRIORITYCSV="$TEMP/priority-apps.csv" \
    -v JSONLFILE="$TEMP/collection.jsonl" \
    -v REPORTFILE="$TEMP/report.txt" \
    -v RESETRAW="$RESET_RAW" \
    -v REINSTALLRAW="$REINSTALL_RAW" \
    -v CLASSCSV="$TEMP/classification.tsv" \
    -v USERROOT="$ROOT" \
    -v GLOBALROOT="$GLOBAL_ROOT" \
    -v INCLUDEGLOBAL="$INCLUDE_GLOBAL" \
    -v OUTDIR="$OUT" \
    -v TEMPDIR="$TEMP" \
    -v SKIPPED="$SKIPPED" \
    -v VERBOSEFLAG="$VERBOSE" \
    -v CONSERVATIVEFLAG="$CONSERVATIVE" \
    -f "$AWKPROG" </dev/null
RC=$?

if [ "$RC" -ne 0 ]; then
    echo "ERROR: awk returned exit code $RC. Inspect $TEMP/report.txt" >&2
    exit "$RC"
fi

# Final lists: sorted, deduplicated, bare app names, no header, no BOM.
LC_ALL=C sort -u "$RESET_RAW" > "$RESET_FINAL"
LC_ALL=C sort -u "$REINSTALL_RAW" > "$REINSTALL_FINAL"

RESET_N="$(wc -l < "$RESET_FINAL" | tr -d ' ')"
REINSTALL_N="$(wc -l < "$REINSTALL_FINAL" | tr -d ' ')"

echo "Scoop installed-manifest collector"
echo "--------------------------------------------------------"
echo "User root      : $ROOT"
echo "Output         : $OUT"
echo "Intermediate   : $TEMP   (kept, not cleaned)"
echo "Packages       : $PKGCOUNT   skipped: $SKIPPED"
echo ""
echo "--- FINAL FILES -------------------------------------------------"
printf '  %-20s %5s package(s)\n' "reset.txt" "$RESET_N"
printf '  %-20s %5s package(s)\n' "reinstall.txt" "$REINSTALL_N"
echo "------------------------------------------------------------------"
if [ "$REINSTALL_N" -gt 0 ]; then
    echo "--- reinstall.txt ------------------------------------------------"
    sed 's/^/  /' "$REINSTALL_FINAL"
    echo "------------------------------------------------------------------"
fi
echo ""
echo "To apply (PowerShell):"
echo '  Get-Content .\reset.txt     | % { scoop reset $_ }'
echo '  Get-Content .\reinstall.txt | % { scoop uninstall $_; scoop install $_ }'
echo ""
echo "Done. Exit code 0. Only reset.txt / reinstall.txt are final outputs."
exit 0
