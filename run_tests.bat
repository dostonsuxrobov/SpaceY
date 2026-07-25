@echo off
REM Run the headless physics verification suite.
setlocal
set "GODOT=godot"
where /q godot || set "GODOT=C:\Tools\godot.exe"
"%GODOT%" --headless --path "%~dp0game" --script res://tests/test_physics.gd
echo.
pause
