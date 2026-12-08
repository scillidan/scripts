[CmdletBinding()]
param([switch]$Force)

# PSReadLine rewrites ConsoleHost_history.txt on exit: no other terminal may be open.
$others = @(Get-Process powershell, pwsh, WindowsTerminal -ErrorAction SilentlyContinue |
            Where-Object Id -ne $PID)
if ($others.Count -gt 0 -and -not $Force) {
    Write-Warning "Close other PowerShell / Windows Terminal windows first, then rerun (or use -Force)."
    return
}

Import-Module PSReadLine -ErrorAction SilentlyContinue

# Cover 5.1, 7 and custom hosts behind the active option's path.
$paths = @()
try { $paths += (Get-PSReadLineOption).HistorySavePath } catch {}
$paths += @(
    "$env:APPDATA\Microsoft\Windows\PowerShell\PSReadLine\ConsoleHost_history.txt",
    "$env:APPDATA\Microsoft\PowerShell\PSReadLine\ConsoleHost_history.txt"
)

# Truncate instead of delete: PSReadLine recreates a deleted file.
$paths | Where-Object { $_ -and (Test-Path -LiteralPath $_) } | Select-Object -Unique | ForEach-Object {
    [IO.File]::WriteAllText($_, '')
    Write-Host "Cleared: $_"
}

Clear-History -ErrorAction SilentlyContinue
try { [Microsoft.PowerShell.PSConsoleReadLine]::ClearHistory() } catch {}
