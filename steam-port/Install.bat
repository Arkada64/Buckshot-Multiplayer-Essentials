@echo off
rem Buckshot Multiplayer Essentials - Steam edition.
rem
rem One double-click: finds the game, asks which mods you want, copies them in
rem and patches the game's own executable so Steam's Play button loads them.
rem Everything here is plain PowerShell and plain text mod files.
setlocal
pushd "%~dp0"

powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0tools\install.ps1"
set "RC=%ERRORLEVEL%"

popd
if not "%RC%"=="0" pause
endlocal
