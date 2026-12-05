@echo off
rem Installs the patched copy next to the Steam build and starts it.
rem The Steam installation and its original exe are never modified: this copies
rem build\BuckshotRoulette-modded.exe into the game folder under its own name.
rem
rem Mods are read from ..\steam-port\mods at launch (and from .\mods if you
rem put a copy next to the game for other people). Editing a .gd file only
rem needs the game restarted - no rebuild.
setlocal
pushd "%~dp0"

set "GAMEDIR=..\Buckshot Roulette_windows"
set "PATCHED=build\BuckshotRoulette-modded.exe"
set "TARGET=%GAMEDIR%\Buckshot Roulette Modded.exe"

if not exist "%GAMEDIR%\Buckshot Roulette.exe" (
    echo Could not find "Buckshot Roulette.exe" in %GAMEDIR%
    popd
    pause
    exit /b 1
)
if not exist "%PATCHED%" (
    echo No patched exe yet. Run build.sh first.
    popd
    pause
    exit /b 1
)

copy /Y "%PATCHED%" "%TARGET%" >nul
if errorlevel 1 (
    echo Could not copy the patched exe into the game folder.
    popd
    pause
    exit /b 1
)

echo Starting Buckshot Roulette (modded)...
start "" "%TARGET%"
popd
