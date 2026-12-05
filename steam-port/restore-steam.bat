@echo off
rem Puts the original game executable back, so Steam's Play button is vanilla
rem again. The patched build stays in build\ and can be reinstalled at any time
rem with install-steam.bat.
rem
rem No parenthesised if-blocks on purpose: these paths contain (x86) and
rem (vanilla), which cmd would read as block delimiters.
setlocal
pushd "%~dp0"

set "GAMEDIR=..\Buckshot Roulette_windows"
set "GAME=%GAMEDIR%\Buckshot Roulette.exe"
set "VANILLA=%GAMEDIR%\Buckshot Roulette (vanilla).exe"

if not exist "%VANILLA%" goto :no_backup

copy /Y "%VANILLA%" "%GAME%" >nul
if errorlevel 1 goto :busy
echo.
echo Restored. Play in Steam is vanilla again.
echo   original : %GAME%
echo   kept     : %VANILLA%
echo Run install-steam.bat to load the mods again.
popd
exit /b 0

:no_backup
echo No original found at: %VANILLA%
echo Either the modded build was never installed in place, or the backup was
echo removed. Steam's "verify integrity of game files" also restores it.
popd
pause
exit /b 1

:busy
echo Could not restore the original. Is the game still running?
popd
pause
exit /b 1
