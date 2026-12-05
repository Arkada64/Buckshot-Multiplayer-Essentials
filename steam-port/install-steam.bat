@echo off
rem Makes Steam's Play button load the mods.
rem
rem Steam launches the game's own executable, so the patched build is installed
rem under that name and the untouched original is kept beside it as
rem "Buckshot Roulette (vanilla).exe". Nothing is deleted, and
rem restore-steam.bat (or Steam's "verify integrity of game files") puts the
rem original back.
rem
rem   install-steam.bat   patch in place - Play in Steam now loads the mods
rem   restore-steam.bat   put the original back
rem
rem No parenthesised if-blocks on purpose: these paths contain (x86) and
rem (vanilla), which cmd would read as block delimiters.
setlocal
pushd "%~dp0"

set "GAMEDIR=..\Buckshot Roulette_windows"
set "GAME=%GAMEDIR%\Buckshot Roulette.exe"
set "VANILLA=%GAMEDIR%\Buckshot Roulette (vanilla).exe"
set "PATCHED=build\BuckshotRoulette-modded.exe"

if not exist "%PATCHED%" goto :no_build
if not exist "%GAME%" goto :no_game

for %%A in ("%GAME%") do set "CUR_SIZE=%%~zA"
for %%A in ("%PATCHED%") do set "NEW_SIZE=%%~zA"
if "%CUR_SIZE%"=="%NEW_SIZE%" goto :already
if exist "%VANILLA%" goto :swap

echo Keeping the original beside it as "Buckshot Roulette (vanilla).exe" ...
move /Y "%GAME%" "%VANILLA%" >nul
if errorlevel 1 goto :busy

:swap
copy /Y "%PATCHED%" "%GAME%" >nul
if errorlevel 1 goto :busy
echo.
echo Installed. Pressing Play in Steam now launches the modded build.
echo   original kept : %VANILLA%
echo   now in use    : %GAME%
echo Undo with restore-steam.bat
popd
exit /b 0

:already
echo Already installed: Play in Steam loads the mods.
if not exist "%VANILLA%" echo   note: no original backup beside it - Steam's "verify integrity of game files" restores one.
popd
exit /b 0

:no_build
echo No patched build at %PATCHED%
echo Run build.sh first.
popd
pause
exit /b 1

:no_game
echo Could not find the game at: %GAME%
echo Edit GAMEDIR in this file if it lives somewhere else.
popd
pause
exit /b 1

:busy
echo Could not replace the executable. Is the game still running?
popd
pause
exit /b 1
