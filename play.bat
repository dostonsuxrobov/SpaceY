@echo off
REM Launch SpaceY.
setlocal
set "GODOT=godot"
where /q godot || set "GODOT=C:\Tools\godot.exe"
if not exist "%GODOT%" if "%GODOT%"=="C:\Tools\godot.exe" (
  echo Could not find Godot. Put godot.exe on your PATH or edit this file.
  pause
  exit /b 1
)
"%GODOT%" --path "%~dp0game"
