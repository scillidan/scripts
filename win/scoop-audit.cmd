@if (@X)==(@Y) @end /* cmd + WSH/JScript hybrid, Windows only
@echo off
setlocal
cscript //nologo //e:jscript "%~f0" %*
exit /b %errorlevel%

/* =====================================================================
   scoop-audit.cmd -- Classify INSTALLED Scoop manifests after a SCOOP root
   migration. Windows-only rewrite of scoop-audit (sh + awk).

   No PowerShell, no execution policy, no jq, no Python, no Git Bash.
   Only components shipped with Windows: cmd.exe, cscript.exe (WSH),
   JScript 5.8 (JSON), Scripting.FileSystemObject, ADODB.Stream.

   Read-only: it never installs, uninstalls, resets or modifies any package.

   Differences from the .sh version (all behaviour-preserving):
     * Paths are native Windows paths, so win2msys()/cygpath are unnecessary.
     * JSON.parse replaces the awk recursive-descent parser; ValueJson is
       re-serialized with JSON.stringify instead of slicing the raw text.
     * ERE audit patterns become JScript RegExp; the generated program kept
       in _temp is collect.cmd (counterpart of collect.awk).
     * Intermediate/final text uses CRLF; CSVs still carry a UTF-8 BOM,
       reset.txt / reinstall.txt stay BOM-free.

   Usage:
     scoop-audit.cmd
     scoop-audit.cmd -r E:/Scoop -o D:/scoop-audit-output -g -c

   Options:
     -r ROOT   Override the Scoop root (default: %SCOOP%, else %USERPROFILE%\scoop)
     -o DIR    Output directory (default: .\scoop-audit-output)
     -g        Also scan %SCOOP_GLOBAL%\apps (or %ProgramData%\scoop\apps)
     -c        Conservative: also reinstall packages with installer/innosetup
     -v        Verbose _temp report: full hook script text instead of a preview
     -h        Show this help
   ===================================================================== */

var NL = "\r\n";
var BS = "\\";
var fso = new ActiveXObject("Scripting.FileSystemObject");
var shell = new ActiveXObject("WScript.Shell");
var ENV = shell.Environment("Process");
var ARGS = WScript.Arguments;

function echo(s) { WScript.Echo(s); }
function die(s, code) { WScript.StdErr.WriteLine(s); WScript.Quit(code); }
function argAt(i) { try { return ARGS.Item(i); } catch (e) { return ARGS(i); } }
function envVar(n) {
    var v = "";
    try { v = ENV.Item(n); } catch (e) { try { v = ENV(n); } catch (e2) { v = ""; } }
    return v ? String(v) : "";
}
function cwd() { return shell.CurrentDirectory; }
function winpath(p) {
    p = String(p).replace(/\//g, "\\");
    while (p.length > 1 && p.charAt(p.length - 1) == "\\") p = p.substr(0, p.length - 1);
    return p;
}
function join(a, b) {
    a = winpath(a); b = String(b).replace(/\//g, "\\");
    return (a == "" ? "" : a + "\\") + b;
}
function folderExists(p) { return fso.FolderExists(p); }
function fileExists(p) { return fso.FileExists(p); }
/* Not FSO.GetBaseName: that strips a trailing ".ext" and would mangle
   version directories like 1.2.3. Mirrors GNU basename instead. */
function basename(p) {
    p = winpath(p);
    var i = p.lastIndexOf("\\");
    return i < 0 ? p : p.substr(i + 1);
}
function dirname(p) {
    p = winpath(p);
    var i = p.lastIndexOf("\\");
    if (i < 0) return ".";
    if (i == 2 && /^[A-Za-z]:$/.test(p.substr(0, 2))) return p.substr(0, 3);
    return p.substr(0, i);
}
function mkdirp(p) {
    if (folderExists(p)) return;
    var parent = dirname(p);
    if (parent && !folderExists(parent)) mkdirp(parent);
    fso.CreateFolder(p);
}
function subFolders(p) {
    var out = [], e = new Enumerator(fso.GetFolder(p).SubFolders);
    for (; !e.atEnd(); e.moveNext()) out.push(e.item());
    return out;
}

/* ---- UTF-8 I/O (ADODB.Stream) ---- */
function readUtf8(p) {
    var st = new ActiveXObject("ADODB.Stream");
    st.Type = 2; st.Charset = "utf-8"; st.Open();
    var s = "";
    try { st.LoadFromFile(p); s = st.ReadText(); } catch (e) { s = ""; }
    st.Close();
    if (s.length && s.charCodeAt(0) == 0xFEFF) s = s.substr(1);
    return s;
}
function writeUtf8(p, text, withBom) {
    var st = new ActiveXObject("ADODB.Stream");
    st.Type = 2; st.Charset = "utf-8"; st.Open(); st.WriteText(String(text));
    if (withBom) { st.SaveToFile(p, 2); st.Close(); return; }
    /* switch to binary, skip the 3-byte UTF-8 BOM, write raw bytes */
    st.Position = 0; st.Type = 1; st.Position = 3;
    var bytes = st.Read(); st.Close();
    var out = new ActiveXObject("ADODB.Stream");
    out.Type = 1; out.Open(); out.Write(bytes);
    out.SaveToFile(p, 2); out.Close();
}

/* ---- buffered intermediate outputs ---- */
var OUTS = {}, BOMS = {};
function touch(p) { if (!OUTS[p]) OUTS[p] = []; }
function emit(p, line) { if (!OUTS[p]) OUTS[p] = []; OUTS[p].push(line); }
function markBom(p) { BOMS[p] = true; }
function flush() {
    for (var p in OUTS) {
        if (!Object.prototype.hasOwnProperty.call(OUTS, p)) continue;
        var a = OUTS[p];
        writeUtf8(p, a.join(NL) + (a.length ? NL : ""), !!BOMS[p]);
    }
}

/* ---- formatting helpers ---- */
function pr(s, n) { s = String(s); while (s.length < n) s += " "; return s; }
function pl(s, n) { s = String(s); while (s.length < n) s = " " + s; return s; }
function pad2(n) { return (n < 10 ? "0" : "") + n; }

/* ---- CSV / JSON helpers (single-pass, as in the awk version) ---- */
function csv(v) {
    var s = String(v), out = "", c, i;
    for (i = 0; i < s.length; i++) {
        c = s.charAt(i);
        if (c == "\"") out += "\"\"";
        else if (c == "\r") out += BS + "r";
        else if (c == "\n") out += BS + "n";
        else if (c == "\t") out += BS + "t";
        else out += c;
    }
    return "\"" + out + "\"";
}
function jstr(v) {
    var s = String(v), out = "", c, i;
    for (i = 0; i < s.length; i++) {
        c = s.charAt(i);
        if (c == BS) out += BS + BS;
        else if (c == "\"") out += BS + "\"";
        else if (c == "\r") out += BS + "r";
        else if (c == "\n") out += BS + "n";
        else if (c == "\t") out += BS + "t";
        else out += c;
    }
    return "\"" + out + "\"";
}
/* Compact JSON serialization, so ValueJson does not depend on the
   JScript version's JSON object (JScript 5.7 has none). */
function stringify(v) {
    if (v === null || typeof v == "undefined") return "null";
    if (typeof v == "string") return jstr(v);
    if (typeof v == "number" || typeof v == "boolean") return String(v);
    var a = [], i, k;
    if (Object.prototype.toString.call(v) == "[object Array]") {
        for (i = 0; i < v.length; i++) a.push(stringify(v[i]));
        return "[" + a.join(",") + "]";
    }
    if (typeof v == "object") {
        for (k in v)
            if (Object.prototype.hasOwnProperty.call(v, k))
                a.push(jstr(k) + ":" + stringify(v[k]));
        return "{" + a.join(",") + "}";
    }
    return "null";
}
function row() {
    var a = [], i;
    for (i = 0; i < arguments.length; i++) a.push(csv(arguments[i]));
    return a.join(",");
}

/* ---- Field groups ---- */
function groupof(f) {
    if (f == "bin" || f == "shortcuts" || f == "env_add_path" || f == "env_set" ||
        f == "persist" || f == "architecture") return "G1-LinkingAndActivation";
    if (f == "installer" || f == "uninstaller" || f == "pre_install" ||
        f == "post_install" || f == "pre_uninstall" || f == "post_uninstall")
        return "G2-LifecycleHooks";
    if (f == "url" || f == "hash" || f == "extract_dir" || f == "extract_to" ||
        f == "innosetup") return "G3-AcquisitionAndExtraction";
    if (f == "depends" || f == "suggest") return "G4-DependenciesAndSuggestions";
    if (f == "psmodule" || f == "notes") return "G5-ShellIntegrationAndNotes";
    if (f == "version" || f == "description" || f == "homepage" || f == "license" ||
        f == "checkver" || f == "autoupdate" || f == "cookie" || f == "$schema" ||
        f == "##" || f == "_comment" || f == "msi") return "G6-MetadataAndMaintenance";
    return "G7-Unclassified";
}
var GORDER = "G1-LinkingAndActivation G2-LifecycleHooks G3-AcquisitionAndExtraction G4-DependenciesAndSuggestions G5-ShellIntegrationAndNotes G6-MetadataAndMaintenance G7-Unclassified".split(" ");

/* ---- Audit groups: awk ERE -> JScript RegExp ---- */
var ATAG = [], ARE = [], ALEVEL = [], AN = 8;
function init_audit() {
    ATAG[1]="A1-Registry"; ARE[1]=/hkcu:|hklm:|hkcr:|hkey_current_user|hkey_local_machine|hkey_classes_root|registry::|reg\.exe|reg add|reg import|reg delete|reg query|new-itemproperty|remove-itemproperty|set-itemproperty|get-itemproperty|set-item \$rkey|\$\{hive\}|\$hive/; ALEVEL[1]="High";
    ATAG[2]="A2-ServiceAndTask"; ARE[2]=/new-service|get-service|stop-service|sc\.exe|sc create|sc delete|sc qc|sc stop|schtasks|register-scheduledtask|regsvr32|rundll32|netsh|set-executionpolicy|(^|[^a-z])assoc([^a-z]|$)|(^|[^a-z])ftype([^a-z]|$)/; ALEVEL[2]="High";
    ATAG[3]="A3-EnvironmentAndPath"; ARE[3]=/set-envvar|get-envvar|add-path|remove-path|setenvironmentvariable|getenvironmentvariables|\$env:path|\$\{path\}|\$env:(cmder_root|dotnet_root|gopath|gradle_user_home|scoop|scoop_global|duplicati_svc_installed)|%[a-z_]*(root|launcher)%/; ALEVEL[3]="High";
    ATAG[4]="A4-ExternalDirectories"; ARE[4]=/\$env:(appdata|localappdata|userprofile|programdata|programfiles|public|temp|tmp|systemroot|windir)|%appdata%|%localappdata%|%userprofile%|%programdata%|start menu|commonstartmenu|specialfolder|getfolderpath|roaming|system32|program files/; ALEVEL[4]="Check";
    ATAG[5]="A5-ShortcutAndCOM"; ARE[5]=/wscript\.shell|createshortcut|targetpath|workingdirectory|iconlocation|\.lnk|\.url|startmenu_shortcut|shortcut_folder|new-object[ \t]+-com/; ALEVEL[5]="High";
    ATAG[6]="A6-PathBakedIntoConfig"; ARE[6]=/\{\{[a-z_]*_dir\}\}|\$dir[ \t]*-replace|\$root[ \t]*=[ \t]*"\$dir"|setup_path=|writealltext|forward_slash_dir|\$app_path|\$git_path|\$7zip_dir|c:\/apache24|c:\\python27/; ALEVEL[6]="Review";
    ATAG[7]="A7-HardcodedDrivePath"; ARE[7]=null; ALEVEL[7]="Review";
    ATAG[8]="A8-InstallerAndMSI"; ARE[8]=/expand-msiarchive|msiexec|innosetup|installdir|datadir|targetdir/; ALEVEL[8]="Review";
}
function rank(l) { if (l == "High") return 3; if (l == "Review") return 2; if (l == "Check") return 1; return 0; }
function maxlevel(a, b) { return rank(a) >= rank(b) ? a : b; }
function hits(s, re) {
    var out = "", cnt = 0, acc = s, m;
    while ((m = re.exec(acc)) !== null) {
        if (m[0] == "") break;
        if (out.indexOf(m[0]) < 0) out += (out == "" ? "" : ", ") + m[0];
        cnt++;
        acc = acc.substr(m.index + m[0].length);
        if (cnt > 40) break;
    }
    return out;
}
function a7hits(s) {
    /* Drive-letter absolute path literal, without relying on bracket
       expressions of a backslash (mawk vs gawk differ in the sh version). */
    var out = "", i, c, d, e, m, prev2;
    for (i = 1; i <= s.length - 3; i++) {
        c = s.charAt(i);
        if (c != ":") continue;
        d = s.charAt(i + 1); e = s.charAt(i + 2);
        prev2 = (i >= 2 ? s.charAt(i - 2) : " ");
        if ((d == "/" || d == BS) && /[a-z0-9]/.test(e) &&
            /[a-z]/.test(s.charAt(i - 1)) && /[^a-z]/.test(prev2)) {
            m = s.substr(i - 1, 3);
            if (out.indexOf(m) < 0) out += (out == "" ? "" : ", ") + m;
            i += 2;
        }
    }
    return out;
}
var A_TAGS = "", A_LEVEL = "", A_KWS = "";
function run_audit(text) {
    var tags = "", kws = "", lvl = "None", lc = text.toLowerCase(), probe, k, i;
    for (i = 1; i <= AN; i++) {
        probe = lc;
        if (ATAG[i] == "A7-HardcodedDrivePath") {
            probe = probe.replace(/https?:\/\//g, " ");
            k = a7hits(probe);
        } else k = hits(probe, ARE[i]);
        if (k != "") {
            tags += (tags == "" ? "" : ", ") + ATAG[i];
            kws  += (kws  == "" ? "" : " | ") + ATAG[i] + ": " + k;
            lvl = maxlevel(lvl, ALEVEL[i]);
        }
    }
    A_TAGS = tags; A_LEVEL = lvl; A_KWS = kws;
}

/* ---- Variable / helper references ---- */
var PATHV, NPV, OTHERV, NOV, HELPER, NH;
function init_vars() {
    PATHV = "dir persist_dir original_dir scoopdir globaldir bucketsdir cachedir modulesdir cfgpath oldscoopdir".split(" "); NPV = PATHV.length;
    OTHERV = "app architecture cmd cfg global manifest version fname purge true false null".split(" "); NOV = OTHERV.length;
    HELPER = "appdir versiondir shimdir persistdir basedir shortcut_folder startmenu_shortcut friendly_path get_config Invoke-ExternalCommand Expand-MsiArchive Invoke-HookScript persist_data unlink_persist_data Add-Path Remove-Path Set-EnvVar Get-EnvVar shim rm_shim ensure is_admin substitute install_info installed_manifest current_version Select-CurrentVersion Get-CommandPath".split(" "); NH = HELPER.length;
}
function inlist(name, arr, n) {
    var i; name = name.toLowerCase();
    for (i = 0; i < n; i++) if (arr[i].toLowerCase() == name) return true;
    return false;
}
var R_PV, R_OV, R_EV, R_H;
function refs(text) {
    var pv = "", ov = "", ev = "", helpers = "", rest = text, m, nm, lc2, i;
    var re = /\$[{]?[A-Za-z_][A-Za-z0-9_]*(?::[A-Za-z_][A-Za-z0-9_]*)?[}]?/;
    while ((m = re.exec(rest)) !== null) {
        if (m[0] == "") break;
        nm = m[0].replace(/\$/g, "").replace(/[{}]/g, "");
        if (nm.indexOf("env:") === 0) {
            if (ev.indexOf(nm) < 0) ev += (ev == "" ? "" : ", ") + nm;
        } else if (inlist(nm, PATHV, NPV)) {
            if (pv.indexOf(nm) < 0) pv += (pv == "" ? "" : ", ") + nm;
        } else if (inlist(nm, OTHERV, NOV)) {
            if (ov.indexOf(nm) < 0) ov += (ov == "" ? "" : ", ") + nm;
        }
        rest = rest.substr(m.index + m[0].length);
    }
    lc2 = text.toLowerCase();
    for (i = 0; i < NH; i++) {
        if (lc2.indexOf(HELPER[i].toLowerCase()) >= 0 &&
            helpers.indexOf(HELPER[i]) < 0)
            helpers += (helpers == "" ? "" : ", ") + HELPER[i];
    }
    R_PV = pv; R_OV = ov; R_EV = ev; R_H = helpers;
}

/* ---- JSON -> field records + leaf records (mirrors the awk pobj/pval) ---- */
var FR = [], LE = [], VERSION = "";
function addField(loc, field, scope, kind) {
    FR.push({ loc: loc, field: field, scope: scope, kind: kind, value: null });
    return FR.length - 1;
}
function addLeaf(path, loc, field, scope, val, kind) {
    LE.push({ path: path, loc: loc, field: field, scope: scope, val: val, kind: kind });
}
function typeOf(v) {
    if (v === null) return "Scalar";
    if (typeof v == "string") return "String";
    if (Object.prototype.toString.call(v) == "[object Array]") return "Array";
    if (typeof v == "object") return "Object";
    return "Scalar";
}
function walk(node, path, loc, field, scope, role) {
    var k, cl, cf, cs, cr, cp, fr, child;
    if (typeof node == "string" || typeof node == "number" ||
        typeof node == "boolean" || node === null) {
        var kind = (typeof node == "string") ? "str" : "scalar";
        var v = (node === null) ? "null" : String(node);
        addLeaf(path, loc, field, scope, v, kind);
        return;
    }
    if (Object.prototype.toString.call(node) == "[object Array]") {
        for (var i = 0; i < node.length; i++)
            walk(node[i], path + "[" + i + "]", loc, field, scope, "FIELD");
        return;
    }
    for (k in node) {
        if (!Object.prototype.hasOwnProperty.call(node, k)) continue;
        child = node[k];
        fr = -1; cl = loc; cf = field; cs = scope; cr = "FIELD";
        cp = (path == "" ? k : path + "." + k);
        if (role == "TOP") {
            cf = k; cl = "Root"; cs = "Runtime";
            if (k == "autoupdate") cr = "AUTO";
            else if (k == "architecture") cr = "ARCH";
            fr = addField(cl, cf, cs, "");
        } else if (role == "ARCH") {
            cr = "ARCHCHILD"; cl = "Architecture." + k; cs = "Runtime"; cp = k;
        } else if (role == "AUTOARCH") {
            cr = "ARCHCHILD"; cl = "Autoupdate.Architecture." + k; cs = "Template"; cp = k;
        } else if (role == "AUTO") {
            cf = k; cl = "Autoupdate"; cs = "Template";
            if (k == "architecture") cr = "AUTOARCH";
            fr = addField(cl, cf, cs, "");
        } else if (role == "ARCHCHILD") {
            cf = k; fr = addField(cl, cf, cs, "");
        }
        walk(child, cp, cl, cf, cs, cr);
        if (fr >= 0) { FR[fr].kind = typeOf(child); FR[fr].value = child; }
    }
}
function parseManifest(text) {
    var obj = null;
    try {
        if (typeof JSON !== "undefined" && JSON.parse) obj = JSON.parse(text);
        else obj = eval("(" + text + ")");
    } catch (e) { return false; }
    if (obj === null || typeof obj != "object") return false;
    FR = []; LE = [];
    VERSION = (typeof obj.version == "string") ? obj.version : "";
    walk(obj, "", "", "", "Runtime", "TOP");
    return true;
}

/* ---- version sort, equivalent of "sort -V | tail -n 1" ---- */
function versionCompare(a, b) {
    var pa = String(a).match(/[0-9]+|[^0-9]+/g) || [];
    var pb = String(b).match(/[0-9]+|[^0-9]+/g) || [];
    var i, x, y, na, nb;
    for (i = 0; i < pa.length && i < pb.length; i++) {
        x = pa[i]; y = pb[i];
        na = /^[0-9]+$/.test(x); nb = /^[0-9]+$/.test(y);
        if (na && nb) {
            var da = parseInt(x, 10), db = parseInt(y, 10);
            if (da != db) return da < db ? -1 : 1;
        } else if (x != y) return x < y ? -1 : 1;
    }
    if (pa.length != pb.length) return pa.length < pb.length ? -1 : 1;
    return 0;
}

/* ---- globals set by main ---- */
var ROOT, GLOBAL_ROOT, OUT, TEMP, STAMP, LIST;
var RESET_FINAL, REINSTALL_FINAL, RESET_RAW, REINSTALL_RAW;
var FIELDS_CSV, SUMMARY_CSV, FINDING_CSV, HIGH_CSV, PRIORITY_CSV;
var JSONL_FILE, REPORT, CLASS_TSV, COLLECT;
var INCLUDE_GLOBAL = 0, VERBOSE = 0, CONSERVATIVE = 0;
var SKIPPED = 0, PKGS = [], APPS = 0, FIELDS_TOTAL = 0, HOOKS_TOTAL = 0;
var PN = 0, FN = 0, CN = 0, N_RESET = 0, N_REINSTALL = 0;
var RPTS = [], RPTF = [], RPTC = [];
var GCOUNT = {}, GAPPN = {};

var HELP = [
"Scoop installed-manifest collector (cmd + WSH/JScript, Windows only)",
"",
"  Classify INSTALLED Scoop manifests after a SCOOP root migration.",
"  Read-only: never installs, uninstalls, resets or modifies any package.",
"",
"Usage:",
"  scoop-audit.cmd",
"  scoop-audit.cmd -r E:/Scoop -o D:/scoop-audit-output -g -c",
"",
"Options:",
"  -r ROOT   Override the Scoop root (default: %SCOOP%, else %USERPROFILE%\\scoop)",
"  -o DIR    Output directory (default: .\\scoop-audit-output)",
"  -g        Also scan %SCOOP_GLOBAL%\\apps (or %ProgramData%\\scoop\\apps)",
"  -c        Conservative: also reinstall packages with installer/innosetup",
"  -v        Verbose _temp report: full hook script text instead of a preview",
"  -h        Show this help",
"",
"Output layout (intermediate files are kept, never auto-cleaned):",
"  scoop-audit-output\\",
"    reset.txt          FINAL - one pkg name per line",
"    reinstall.txt      FINAL - one pkg name per line",
"    _temp\\<stamp>\\    INTERMEDIATE - all other artifacts",
"      classification.tsv   app / action / reason / level / audit tags",
"      report.txt           full human readable report",
"      summary.csv          one row per installed package",
"      fields.csv           one row per manifest field instance",
"      findings.csv         one row per runtime hook script line",
"      high-review.csv      findings.csv filtered to High / Review",
"      priority-apps.csv    summary.csv filtered to High / Review",
"      collection.jsonl     one JSON object per package",
"      reset.raw            unsorted names before dedup",
"      reinstall.raw        unsorted names before dedup",
"      manifests.tsv        scanned input list",
"      collect.cmd          the program itself (counterpart of collect.awk)",
"",
"Ready for: Get-Content .\\reset.txt | % { scoop reset $_ }"
].join(NL);

/* ---- input list: one row per installed package ---- */
function readArch(installdir) {
    var names = ["scoop-install.json", "install.json"], i, p, txt, m;
    for (i = 0; i < names.length; i++) {
        p = join(installdir, names[i]);
        if (!fileExists(p)) continue;
        txt = readUtf8(p);
        m = /"architecture"\s*:\s*"([^"]*)"/.exec(txt);
        return m ? m[1] : "";
    }
    return "";
}
function scan_apps(base, scope) {
    if (!folderExists(base)) return;
    var dirs = subFolders(base), i, d, app, mf, installdir, arch, cands, j, vd, c1, c2;
    for (i = 0; i < dirs.length; i++) {
        d = dirs[i].Path;
        app = basename(d);
        if (app == "scoop") continue;

        /* Same precedence as Scoop's installed_manifest(). */
        mf = "";
        c1 = join(join(d, "current"), "scoop-manifest.json");
        c2 = join(join(d, "current"), "manifest.json");
        if (fileExists(c1)) mf = c1;
        else if (fileExists(c2)) mf = c2;
        if (mf == "") {
            cands = [];
            var subs = subFolders(d);
            for (j = 0; j < subs.length; j++) {
                vd = subs[j].Path;
                if (fileExists(join(vd, "scoop-manifest.json"))) cands.push([basename(vd), join(vd, "scoop-manifest.json")]);
                if (fileExists(join(vd, "manifest.json")))        cands.push([basename(vd), join(vd, "manifest.json")]);
            }
            if (cands.length) {
                cands.sort(function (x, y) {
                    var c = versionCompare(x[0], y[0]);
                    if (c != 0) return c;
                    return x[1] < y[1] ? -1 : (x[1] > y[1] ? 1 : 0);
                });
                mf = cands[cands.length - 1][1];
            }
        }
        if (mf == "" || !fileExists(mf)) { SKIPPED++; continue; }

        installdir = dirname(mf);
        arch = readArch(installdir);
        PKGS.push({ app: app, scope: scope, path: mf, arch: arch });
        emit(LIST, [app, scope, mf, arch].join("\t"));
    }
}

/* ---- per-package processing ---- */
function process(p) {
    var APP = p.app, SCOPE = p.scope, MPATH = p.path, RECARCH = p.arch;
    var S = readUtf8(MPATH);
    if (!parseManifest(S)) return;

    var groups = "", fields = "", vj, g, i, k, n, seen;
    var has_ps = 0, has_inst = 0, has_inno = 0, g1 = 0;
    for (i = 0; i < FR.length; i++) {
        vj = stringify(FR[i].value);
        g = groupof(FR[i].field);
        emit(FIELDS_CSV, row(APP, SCOPE, VERSION, g, FR[i].field, FR[i].loc, FR[i].scope, FR[i].kind, vj));
        GCOUNT[g] = (GCOUNT[g] || 0) + 1;
        if (groups.indexOf(g) < 0) groups += (groups == "" ? "" : ", ") + g;
        if (fields.indexOf(FR[i].field) < 0) fields += (fields == "" ? "" : ", ") + FR[i].field;
        if (FR[i].scope == "Runtime") {
            if (FR[i].field == "psmodule") has_ps = 1;
            if (FR[i].field == "installer") has_inst = 1;
            if (FR[i].field == "innosetup") has_inno = 1;
            if (g == "G1-LinkingAndActivation") g1++;
        }
    }
    if (groups != "") {
        seen = groups.split(", ");
        for (i = 0; i < seen.length; i++) GAPPN[seen[i]] = (GAPPN[seen[i]] || 0) + 1;
    }

    /* ---- hook findings ---- */
    var hooks = 0, tags = "", level = "None";
    var script, tag, lvl, kws, pv, ov, ev, helpers, preview, line;
    for (k = 0; k < LE.length; k++) {
        if (LE[k].kind != "str") continue;
        if (LE[k].scope != "Runtime") continue;
        if (groupof(LE[k].field) != "G2-LifecycleHooks") continue;
        if (LE[k].path.indexOf(".keep") > 0 || LE[k].path.indexOf("._comment") > 0 ||
            LE[k].path.indexOf(".##") > 0) continue;

        script = LE[k].val;
        run_audit(script);
        refs(script);
        tag = A_TAGS; lvl = A_LEVEL; kws = A_KWS;
        pv = R_PV; ov = R_OV; ev = R_EV; helpers = R_H;

        line = row(APP, SCOPE, VERSION, LE[k].field, LE[k].loc, lvl, tag, kws, pv, ov, ev, helpers, script);
        emit(FINDING_CSV, line);
        if (lvl == "High" || lvl == "Review") emit(HIGH_CSV, line);

        hooks++;
        level = maxlevel(level, lvl);
        if (tag != "") {
            seen = tag.split(", ");
            for (i = 0; i < seen.length; i++)
                if (tags.indexOf(seen[i]) < 0) tags += (tags == "" ? "" : ", ") + seen[i];
        }
        preview = VERBOSE ? script : script.substr(0, 150) + (script.length > 150 ? "..." : "");
        RPTF.push("  [" + pr(lvl, 6) + "] " + pr(APP, 28) + " " + pr(LE[k].field, 16) + " " + pr(tag, 26) + " " + preview);
        if (pv != "" || ev != "" || helpers != "")
            RPTF[RPTF.length - 1] += NL + "            path-vars: " + pv + " | env-vars: " + ev + " | helpers: " + helpers;
        FN++;
    }

    /* ---- classification: exactly one final list per package ---- */
    var action, reason;
    if (level == "High" || level == "Review") {
        action = "reinstall";
        reason = "hook side effects reset cannot restore (" + level + "): " + tags;
    } else if (has_ps) {
        action = "reinstall";
        reason = "psmodule: PSModulePath junction is not rebuilt by reset";
    } else if (CONSERVATIVE && (has_inst || has_inno)) {
        action = "reinstall";
        reason = "conservative: installer/innosetup field present";
    } else {
        action = "reset";
        reason = (g1 > 0 ? "G1 linking/activation fields need re-linking" : "current junction / default re-link");
        if (level == "Check") reason += "; A4 one-time data copy only";
    }
    emit((action == "reset" ? RESET_RAW : REINSTALL_RAW), APP);
    emit(CLASS_TSV, [APP, SCOPE, VERSION, action, reason, level, tags].join("\t"));
    RPTC.push("  " + pr(action, 8) + " " + pr(APP, 30) + " " + pr(level, 6) + " " + reason);
    CN++;
    if (action == "reset") N_RESET++; else N_REINSTALL++;

    var srow = row(APP, SCOPE, VERSION, RECARCH, MPATH, groups, fields, FR.length, hooks, tags, level);
    emit(SUMMARY_CSV, srow);
    if (level == "High" || level == "Review") emit(PRIORITY_CSV, srow);

    emit(JSONL_FILE,
        "{\"app\":" + jstr(APP) + ",\"scope\":" + jstr(SCOPE) + ",\"version\":" + jstr(VERSION) +
        ",\"recordedArchitecture\":" + jstr(RECARCH) + ",\"manifestPath\":" + jstr(MPATH) +
        ",\"groupsPresent\":" + jstr(groups) + ",\"presentFields\":" + jstr(fields) +
        ",\"fieldCount\":" + FR.length + ",\"hookScriptCount\":" + hooks +
        ",\"auditTags\":" + jstr(tags) + ",\"maxLevel\":" + jstr(level) +
        ",\"action\":" + jstr(action) + ",\"reason\":" + jstr(reason) + "}");

    RPTS.push("  [" + pr(level, 6) + "] " + pr(APP, 30) + " v" + pr(VERSION, 20) +
              " fields=" + pr(FR.length, 4) + " hooks=" + pr(hooks, 4) + " " + tags);
    PN++; APPS++; FIELDS_TOTAL += FR.length; HOOKS_TOTAL += hooks;
}

/* ---- report ---- */
function build_report() {
    var i, g;
    emit(REPORT, "Scoop installed-manifest collector (standalone cmd + WSH/JScript)");
    emit(REPORT, "--------------------------------------------------------");
    emit(REPORT, "User root    : " + ROOT);
    if (INCLUDE_GLOBAL != 0) emit(REPORT, "Global root  : " + GLOBAL_ROOT);
    emit(REPORT, "Output       : " + OUT);
    emit(REPORT, "Temp         : " + TEMP);
    emit(REPORT, "Packages     : " + APPS);
    emit(REPORT, "Field records: " + FIELDS_TOTAL);
    emit(REPORT, "Hook scripts : " + HOOKS_TOTAL);
    emit(REPORT, "Skipped dirs : " + SKIPPED + " (no installed manifest found)");
    emit(REPORT, "Action reset : " + N_RESET);
    emit(REPORT, "Action reinstall: " + N_REINSTALL);
    emit(REPORT, "");
    emit(REPORT, "--- Field group coverage across installed packages ---");
    for (i = 0; i < GORDER.length; i++) {
        g = GORDER[i];
        emit(REPORT, "  " + pr(g, 34) + " " + pl(GCOUNT[g] || 0, 5) + " instances / " + pl(GAPPN[g] || 0, 4) + " apps");
    }
    emit(REPORT, "");
    emit(REPORT, "--- Classification (reset.txt / reinstall.txt) ---");
    for (i = 0; i < RPTC.length; i++) emit(REPORT, RPTC[i]);
    emit(REPORT, "");
    emit(REPORT, "--- Installed packages ---");
    for (i = 0; i < RPTS.length; i++) emit(REPORT, RPTS[i]);
    emit(REPORT, "");
    emit(REPORT, "--- Lifecycle hook audit ---");
    for (i = 0; i < RPTF.length; i++) emit(REPORT, RPTF[i]);
    emit(REPORT, "");
    emit(REPORT, "Levels: High = state outside the Scoop root; Review = stale path in config or installer side effects; Check = external directory touched.");
    emit(REPORT, "Only reset.txt and reinstall.txt are final deliverables. Everything else lives in _temp and is kept.");
    emit(REPORT, "");
    emit(REPORT, "Done. Read-only collection; no package was modified.");
}
function uniqSorted(a) {
    var seen = {}, out = [], i, s;
    for (i = 0; i < a.length; i++) {
        s = a[i];
        if (s == "" || seen["k" + s]) continue;
        seen["k" + s] = 1; out.push(s);
    }
    out.sort();
    return out;
}

function main() {
    var outbase = join(cwd(), "scoop-audit-output"), rootopt = "", i, a, o;
    for (i = 0; i < ARGS.length; i++) {
        a = String(argAt(i));
        if (a.charAt(0) != "-") break;               /* getopts stops at first non-option */
        switch (a.substr(1)) {
            case "r":
            case "o":
                if (i + 1 >= ARGS.length) die("ERROR: -" + a.substr(1) + " needs an argument", 1);
                o = String(argAt(++i));
                if (a.substr(1) == "r") rootopt = o; else outbase = o;
                break;
            case "g": INCLUDE_GLOBAL = 1; break;
            case "c": CONSERVATIVE = 1; break;
            case "v": VERBOSE = 1; break;
            case "h": echo(HELP); WScript.Quit(0); break;
            default: die("ERROR: unknown option -" + a.substr(1), 1);
        }
    }

    if (rootopt != "") ROOT = winpath(rootopt);
    else if (envVar("SCOOP") != "") ROOT = winpath(envVar("SCOOP"));
    else if (envVar("USERPROFILE") != "") ROOT = winpath(join(envVar("USERPROFILE"), "scoop"));
    else ROOT = winpath(envVar("HOMEDRIVE") + envVar("HOMEPATH") + "\\scoop");

    if (envVar("SCOOP_GLOBAL") != "") GLOBAL_ROOT = winpath(envVar("SCOOP_GLOBAL"));
    else if (envVar("ProgramData") != "") GLOBAL_ROOT = winpath(join(envVar("ProgramData"), "scoop"));
    else GLOBAL_ROOT = "C:\\ProgramData\\scoop";

    OUT = winpath(outbase);
    if (!folderExists(join(ROOT, "apps"))) {
        die("ERROR: apps directory not found: " + join(ROOT, "apps") + NL +
            "       Use -r to point at your Scoop root, e.g. -r E:/Scoop", 1);
    }

    var d = new Date();
    STAMP = "" + d.getFullYear() + pad2(d.getMonth() + 1) + pad2(d.getDate()) + "-" +
            pad2(d.getHours()) + pad2(d.getMinutes()) + pad2(d.getSeconds());
    TEMP = join(join(OUT, "_temp"), STAMP);
    if (folderExists(TEMP)) {
        var n = 2;
        while (folderExists(TEMP + "-" + n)) n++;
        TEMP = TEMP + "-" + n;
    }
    try { mkdirp(TEMP); } catch (e) { die("ERROR: cannot create " + TEMP, 1); }
    /* NOTE: no cleanup. Every intermediate file is intentionally kept. */

    LIST = join(TEMP, "manifests.tsv");
    COLLECT = join(TEMP, "collect.cmd");
    RESET_FINAL = join(OUT, "reset.txt");
    REINSTALL_FINAL = join(OUT, "reinstall.txt");
    RESET_RAW = join(TEMP, "reset.raw");
    REINSTALL_RAW = join(TEMP, "reinstall.raw");
    FIELDS_CSV = join(TEMP, "fields.csv");
    SUMMARY_CSV = join(TEMP, "summary.csv");
    FINDING_CSV = join(TEMP, "findings.csv");
    HIGH_CSV = join(TEMP, "high-review.csv");
    PRIORITY_CSV = join(TEMP, "priority-apps.csv");
    JSONL_FILE = join(TEMP, "collection.jsonl");
    REPORT = join(TEMP, "report.txt");
    CLASS_TSV = join(TEMP, "classification.tsv");

    touch(LIST); touch(RESET_RAW); touch(REINSTALL_RAW); touch(REPORT);
    touch(JSONL_FILE); touch(CLASS_TSV);
    emit(CLASS_TSV, ["App", "Scope", "Version", "Action", "Reason", "Level", "AuditTags"].join("\t"));

    /* UTF-8 BOM + headers, so Excel on Windows opens the intermediate CSVs. */
    var h1 = "App,Scope,Version,RecordedArchitecture,ManifestPath,GroupsPresent,PresentFields,FieldCount,HookScriptCount,AuditTags,MaxLevel";
    var h2 = "App,Scope,Version,Group,Field,Location,ScopeKind,ValueType,ValueJson";
    var h3 = "App,Scope,Version,Hook,Location,Level,AuditTags,Keywords,PathVariables,OtherVariables,EnvVariables,Helpers,Script";
    emit(FIELDS_CSV, h2);   markBom(FIELDS_CSV);
    emit(SUMMARY_CSV, h1);  markBom(SUMMARY_CSV);
    emit(FINDING_CSV, h3);  markBom(FINDING_CSV);
    emit(HIGH_CSV, h3);     markBom(HIGH_CSV);
    emit(PRIORITY_CSV, h1); markBom(PRIORITY_CSV);

    init_audit(); init_vars();
    scan_apps(join(ROOT, "apps"), "User");
    if (INCLUDE_GLOBAL == 1) scan_apps(join(GLOBAL_ROOT, "apps"), "Global");
    var PKGCOUNT = PKGS.length;

    for (i = 0; i < PKGS.length; i++) process(PKGS[i]);
    build_report();
    flush();
    try { fso.CopyFile(WScript.ScriptFullName, COLLECT, true); } catch (e) { /* best effort */ }

    /* Final lists: sorted, deduplicated, bare app names, no header, no BOM. */
    writeUtf8(RESET_FINAL, uniqSorted(OUTS[RESET_RAW]).join(NL) + (OUTS[RESET_RAW].length ? NL : ""), false);
    writeUtf8(REINSTALL_FINAL, uniqSorted(OUTS[REINSTALL_RAW]).join(NL) + (OUTS[REINSTALL_RAW].length ? NL : ""), false);
    var RESET_N = uniqSorted(OUTS[RESET_RAW]).length, REINSTALL_N = uniqSorted(OUTS[REINSTALL_RAW]).length;

    echo("Scoop installed-manifest collector");
    echo("--------------------------------------------------------");
    echo("User root      : " + ROOT);
    echo("Output         : " + OUT);
    echo("Intermediate   : " + TEMP + "   (kept, not cleaned)");
    echo("Packages       : " + PKGCOUNT + "   skipped: " + SKIPPED);
    echo("");
    echo("--- FINAL FILES -------------------------------------------------");
    echo("  " + pr("reset.txt", 20) + " " + pl(RESET_N, 5) + " package(s)");
    echo("  " + pr("reinstall.txt", 20) + " " + pl(REINSTALL_N, 5) + " package(s)");
    echo("------------------------------------------------------------------");
    if (REINSTALL_N > 0) {
        echo("--- reinstall.txt ------------------------------------------------");
        var rr = uniqSorted(OUTS[REINSTALL_RAW]);
        for (i = 0; i < rr.length; i++) echo("  " + rr[i]);
        echo("------------------------------------------------------------------");
    }
    echo("");
    echo("To apply (PowerShell):");
    echo("  Get-Content .\\reset.txt     | % { scoop reset $_ }");
    echo("  Get-Content .\\reinstall.txt | % { scoop uninstall $_; scoop install $_ }");
    echo("");
    echo("Done. Exit code 0. Only reset.txt / reinstall.txt are final outputs.");
    WScript.Quit(0);
}

main();
