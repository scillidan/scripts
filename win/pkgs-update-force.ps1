# vcredist-aio
# windowsdesktop-runtime-lts
Get-Process -Name keyboxd -ErrorAction SilentlyContinue | Stop-Process -Force
scoop update git

Get-Process -Name pwsh -ErrorAction SilentlyContinue | Stop-Process -Force
scoop update pwsh

Get-Process -Name msedgewebview2 -ErrorAction SilentlyContinue | Stop-Process -Force
scoop update webview2
