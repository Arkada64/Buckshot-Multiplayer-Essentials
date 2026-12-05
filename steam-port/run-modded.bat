@echo off
rem Installs the mods into the game and starts it, in one step.
rem
rem This is install-steam.bat followed by launching the game, which is the same
rem executable Steam's Play button starts - so from now on Play works too.
setlocal
pushd "%~dp0"

call "%~dp0install-steam.bat"
if errorlevel 1 goto :done

pushd "..\Buckshot Roulette_windows"
echo Starting Buckshot Roulette ...
start "" "Buckshot Roulette.exe"
popd

:done
popd
endlocal
