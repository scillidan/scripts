$startupDir = "$env:APPDATA\Microsoft\Windows\Start Menu\Programs\Startup"
$lnkPath = @(
    "$env:APPDATA\Microsoft\Windows\Start Menu\Programs\Scoop Apps\EarTrumpet.lnk",
    "$env:APPDATA\Microsoft\Windows\Start Menu\Programs\Scoop Apps\Espanso.lnk",
    "$env:APPDATA\Microsoft\Windows\Start Menu\Programs\Scoop Apps\Zeal.lnk"
    "$env:APPDATA\Microsoft\Windows\Start Menu\Programs\Scoop Apps\CopyQ.lnk"
    "$env:APPDATA\Microsoft\Windows\Start Menu\Programs\Scoop Apps\Everything.lnk"
    "$env:APPDATA\Microsoft\Windows\Start Menu\Programs\Scoop Apps\GoldenDict.lnk"
    "$env:APPDATA\Microsoft\Windows\Start Menu\Programs\Scoop Apps\Reduce Memory.lnk"
    "$env:APPDATA\Microsoft\Windows\Start Menu\Programs\Scoop Apps\Vicinae.lnk"
)

$binPath = @(
    # @{ Path = "$env:ProgramFiles\Clash Verge\clash-verge.exe"; Arguments = ""; WorkingDir = "" }
)

foreach ($app in $lnkPath) {
    Copy-Item -Path $app -Destination $startupDir -Force
}

foreach ($exe in $binPath) {
    $exePath = $exe.Path
    $exeArgs = $exe.Arguments
    $exeName = [System.IO.Path]::GetFileNameWithoutExtension($exePath)
    $shortcutPath = Join-Path -Path $startupDir -ChildPath "$exeName.lnk"
    $shell = New-Object -ComObject WScript.Shell
    $shortcut = $shell.CreateShortcut($shortcutPath)
    $shortcut.TargetPath = $exePath

    if ($exeArgs -ne "") {
        $shortcut.Arguments = $exeArgs
    }

    if ($exe.WorkingDir -ne "") {
        $shortcut.WorkingDirectory = $exe.WorkingDir
    }

    $shortcut.Save()
}

Read-Host -Prompt "Press Enter to exit"
