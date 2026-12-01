@echo off
set "CONFIG=%USERHOME%\Share\dotfiles\.config\alacritty\alacritty.toml"
call alacritty-theme --config-file "%CONFIG%" --working-directory "%USERHOME%\Downloads" %ALC_ARGS% --command cmd.exe /K "%~dp0alacritty-shell.cmd"
exit /b