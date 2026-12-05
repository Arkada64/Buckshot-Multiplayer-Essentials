@echo off
rem Puts the original executable back and removes the mod files this installer
rem added. The modded build is not deleted - running Install.bat again restores
rem the mods without re-patching from scratch.
setlocal
pushd "%~dp0"

powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0tools\install.ps1" -Uninstall
set "RC=%ERRORLEVEL%"

popd
if not "%RC%"=="0" pause
endlocal
