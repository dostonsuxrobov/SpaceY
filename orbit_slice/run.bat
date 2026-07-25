@echo off
REM Launch the SpaceY orbital-launch slice.
REM   run.bat         play
REM   run.bat test    run the headless flight-model verification suite
REM   run.bat auto    play with the ascent autopilot already engaged
REM
REM This is a thin wrapper over run.ps1 so there is a single launcher
REM implementation. cmd's "start /wait" does not reliably block on Godot, which
REM is a GUI-subsystem binary, so the PowerShell version does the work.
setlocal

if /i "%1"=="test" (
  powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0run.ps1" -Test
  exit /b %ERRORLEVEL%
)
if /i "%1"=="auto" (
  powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0run.ps1" -Auto
  exit /b %ERRORLEVEL%
)
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0run.ps1"
exit /b %ERRORLEVEL%
