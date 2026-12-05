Option Explicit

Dim WshShell, baseDir, cfgPath
Set WshShell = CreateObject("WScript.Shell")

baseDir = WshShell.ExpandEnvironmentStrings("%USERHOME%")

WshShell.CurrentDirectory = baseDir & "\Scoop\apps\llama-swap\current"
cfgPath = baseDir & "\Share\dotfiles\.config\llama-swap\config-cpu.yaml"

WshShell.Run _
  "cmd /c llama-swap.exe -config """ & cfgPath & """ -listen 127.0.0.1:8010", _
  0, _
  False

Set WshShell = Nothing