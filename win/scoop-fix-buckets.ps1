<#
.SYNOPSIS
    Read-only health check for the Scoop repo and all buckets.
    Detects corrupt Git objects and prints suggested fix commands,
    so you can decide manually which repo to repair.
    No repository is modified by this script.
.PARAMETER IncludeScoop
    Also check the Scoop core repo (enabled by default).
.PARAMETER Deep
    Additionally run 'git status' to report a dirty working tree (slower).
.EXAMPLE
    .\Test-ScoopRepos.ps1
    .\Test-ScoopRepos.ps1 -Deep
    .\Test-ScoopRepos.ps1 -IncludeScoop:$false
#>
[CmdletBinding()]
param(
    [switch]$IncludeScoop = $true,
    [switch]$Deep
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Continue'   # keep scanning even if one repo fails

# ---------- Locate Scoop directories ----------
$ScoopDir = if ($env:SCOOP) { $env:SCOOP } else { Join-Path $HOME 'scoop' }
$ScoopRepo  = Join-Path $ScoopDir 'apps\scoop\current'
$BucketsDir = Join-Path $ScoopDir 'buckets'

if (-not (Test-Path $ScoopDir)) { throw "Scoop directory not found: $ScoopDir" }

Write-Host "Scoop dir: $ScoopDir" -ForegroundColor Cyan
if (Test-Path $BucketsDir) { Write-Host "Buckents  : $BucketsDir" -ForegroundColor Cyan }
Write-Host ('=' * 70) -ForegroundColor DarkGray

# ---------- Inspect a single repository ----------
function Test-OneRepo {
    param([string]$Path, [string]$Name)

    $info = [ordered]@{
        Name        = $Name
        Path        = $Path
        IsRepo      = $false
        Head        = $null
        Branch      = $null
        Remote      = $null
        AheadBehind = $null
        Dirty       = $null
        BadObjects  = @()
        FsckRaw     = $null
        Healthy     = $null
    }

    # Not a git checkout at all
    if (-not (Test-Path (Join-Path $Path '.git'))) {
        $info.Healthy = 'NotARepo'
        return [pscustomobject]$info
    }

    # 'rev-parse' must succeed for this to count as a usable repo
    & git -C $Path rev-parse --git-dir 1>$null 2>&1
    if (-not $?) { $info.Healthy = 'BrokenRepo'; return [pscustomobject]$info }
    $info.IsRepo = $true

    # Basic identity info (a damaged repo may fail to report these, hence the tolerance)
    $info.Branch = (git -C $Path rev-parse --abbrev-ref HEAD 2>$null | Select-Object -First 1)
    $info.Head   = (git -C $Path rev-parse --short HEAD     2>$null | Select-Object -First 1)
    $info.Remote = (git -C $Path remote get-url origin      2>$null | Select-Object -First 1)

    # Optional: is the working tree dirty?
    if ($Deep) {
        $st = git -C $Path status --porcelain 2>$null
        $info.Dirty = [bool]($st | Where-Object { $_ -match '\S' })
    }

    # Core check: full object database integrity scan
    $raw = & git -C $Path fsck --full --no-dangling 2>&1 | Out-String
    $info.FsckRaw = $raw.Trim()

    # Extract bad hashes (corrupt / missing / broken objects)
    $hashes = @()
    $hashes += ([regex]::Matches($raw, 'loose object ([0-9a-f]{40})') |
                ForEach-Object { $_.Groups[1].Value })
    $hashes += ([regex]::Matches($raw, 'missing ([0-9a-f]{40})') |
                ForEach-Object { $_.Groups[1].Value })
    $info.BadObjects = @($hashes | Select-Object -Unique)

    # Classify health based on what fsck reported
    if     ($info.BadObjects.Count -gt 0) { $info.Healthy = 'Corrupt' }
    elseif ($raw -match 'fatal|error:')   { $info.Healthy = 'Suspicious' }
    else                                  { $info.Healthy = 'Healthy' }

    # Compare with remote (only meaningful for a healthy repo)
    if ($info.Healthy -eq 'Healthy' -and $info.Remote) {
        git -C $Path fetch --dry-run 1>$null 2>&1
        if ($?) {
            $info.AheadBehind = (git -C $Path rev-list --left-right --count 'HEAD...@{u}' 2>$null | Select-Object -First 1)
        }
    }

    return [pscustomobject]$info
}

# ---------- Collect scan targets ----------
$targets = @()
if ($IncludeScoop -and (Test-Path $ScoopRepo)) {
    $targets += [pscustomobject]@{ Name = 'Scoop'; Path = $ScoopRepo }
}
if (Test-Path $BucketsDir) {
    Get-ChildItem $BucketsDir -Directory | ForEach-Object {
        $targets += [pscustomobject]@{ Name = $_.Name; Path = $_.FullName }
    }
}

if ($targets.Count -eq 0) {
    Write-Host 'No Scoop / bucket directories found.' -ForegroundColor Yellow
    return
}

# ---------- Run the scan ----------
$results = @()
foreach ($t in $targets) {
    Write-Host "`n>>> Checking [$($t.Name)] ..." -ForegroundColor Yellow
    $r = Test-OneRepo -Path $t.Path -Name $t.Name
    $results += $r

    # Human-friendly label + color per health state
    $tag = switch ($r.Healthy) {
        'Healthy'     { '[OK] Healthy' }
        'Suspicious'  { '[!!] Warning (fsck reported error/fatal, but no bad object located)' }
        'Corrupt'     { '[XX] Corrupt objects' }
        'BrokenRepo'  { '[XX] Not a usable Git repo' }
        'NotARepo'    { '[--] Not a Git directory' }
    }
    $color = switch ($r.Healthy) {
        'Healthy'    { 'Green' }
        'Suspicious' { 'Yellow' }
        default      { 'Red' }
    }
    Write-Host "    $tag" -ForegroundColor $color
    if ($r.Head)        { Write-Host "    HEAD  : $($r.Head) @ $($r.Branch)" -ForegroundColor DarkGray }
    if ($r.Remote)      { Write-Host "    Remote: $($r.Remote)" -ForegroundColor DarkGray }
    if ($r.AheadBehind) { Write-Host "    Behind/Ahead vs upstream: $($r.AheadBehind)" -ForegroundColor DarkGray }
    if ($r.BadObjects.Count -gt 0) {
        Write-Host '    Bad objects:' -ForegroundColor Red
        $r.BadObjects | ForEach-Object { Write-Host "        $_" -ForegroundColor Red }
    }
    if ($r.Healthy -eq 'Suspicious' -and $r.FsckRaw) {
        Write-Host '    fsck excerpt:' -ForegroundColor Yellow
        ($r.FsckRaw -split "`n" | Select-Object -First 8) | ForEach-Object {
            Write-Host "        $_" -ForegroundColor DarkYellow
        }
    }
}

# ---------- Summary table ----------
Write-Host "`n$('=' * 70)" -ForegroundColor DarkGray
Write-Host 'Summary' -ForegroundColor Cyan
Write-Host ('{0,-16} {1,-12} {2,-10} {3}' -f 'Name','Health','BadObjs','HEAD') -ForegroundColor Gray
foreach ($r in $results) {
    Write-Host ('{0,-16} {1,-12} {2,-10} {3}' -f `
        $r.Name, $r.Healthy, $r.BadObjects.Count, $r.Head) -ForegroundColor `
        $(if ($r.Healthy -eq 'Healthy') {'Green'} elseif ($r.Healthy -eq 'Suspicious') {'Yellow'} else {'Red'})
}

# ---------- Print suggested commands (NOT executed) ----------
$bad = $results | Where-Object { $_.Healthy -eq 'Corrupt' -or $_.Healthy -eq 'BrokenRepo' -or $_.Healthy -eq 'Suspicious' }
if ($bad) {
    Write-Host "`nSuggested manual fixes (run them one at a time, at your own pace):" -ForegroundColor Cyan
    foreach ($r in $bad) {
        Write-Host "`n# ---- $($r.Name)  ($($r.Path)) ----" -ForegroundColor Yellow
        if ($r.BadObjects.Count -gt 0) {
            Write-Host "# Option A: quarantine the bad objects, then gc:" -ForegroundColor DarkGray
            Write-Host "cd '$($r.Path)'" -ForegroundColor White
            Write-Host "New-Item -ItemType Directory -Force -Path .git\bad-objects | Out-Null" -ForegroundColor White
            $r.BadObjects | ForEach-Object {
                $h = $_
                Write-Host "Move-Item '.git\objects\$($h.Substring(0,2))\$($h.Substring(2))' '.git\bad-objects\$h' -ErrorAction SilentlyContinue" -ForegroundColor White
            }
            Write-Host 'git gc --prune=now; git repack -a -d -f; git fsck --full' -ForegroundColor White
        }
        Write-Host "# Option B: rebuild (simplest and cleanest):" -ForegroundColor DarkGray
        if ($r.Name -eq 'Scoop') {
            Write-Host "cd '$((Split-Path $r.Path -Parent))'; Rename-Item current current.bak; git clone https://github.com/ScoopInstaller/Scoop.git current" -ForegroundColor White
        } else {
            $url = if ($r.Remote) { $r.Remote } else { "https://github.com/ScoopInstaller/$($r.Name).git" }
            Write-Host "cd '$((Split-Path $r.Path -Parent))'; Rename-Item '$($r.Name)' '$($r.Name).bak'; git clone '$url' '$($r.Name)'" -ForegroundColor White
        }
    }
} else {
    Write-Host "`nAll repositories are healthy. Nothing to repair." -ForegroundColor Green
}

Write-Host "`nNote: this script only performed read-only checks; no repository was modified." -ForegroundColor Cyan
