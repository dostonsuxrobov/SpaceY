#!/usr/bin/env pwsh
# Launch the SpaceY orbital-launch slice.
#   .\run.ps1            play
#   .\run.ps1 -Test      run the headless flight-model verification suite
#   .\run.ps1 -Auto      play with the ascent autopilot already engaged
param(
    [switch]$Test,
    [switch]$Auto,
    [string]$Godot = "C:\Tools\godot.exe"
)

$ErrorActionPreference = "Stop"
$project = $PSScriptRoot

if (-not (Test-Path $Godot)) {
    Write-Error "Godot not found at $Godot. Pass -Godot <path to godot.exe>."
}

# godot.exe is a GUI-subsystem binary, so calling it directly returns
# immediately and the launcher would exit before the run finishes, losing both
# the output and the exit code. Start-Process -Wait is what actually blocks.
function Invoke-Godot([string[]] $GodotArgs) {
    $proc = Start-Process -FilePath $Godot -ArgumentList $GodotArgs -NoNewWindow -Wait -PassThru
    return $proc.ExitCode
}

if ($Test) {
    $code = Invoke-Godot @("--headless", "--path", $project, "--script", "res://tools/test_physics.gd")
    if ($code -eq 0) { Write-Host "`nflight model verified." -ForegroundColor Green }
    else { Write-Host "`nverification FAILED (exit $code)." -ForegroundColor Red }
    exit $code
}

if ($Auto) {
    exit (Invoke-Godot @("--path", $project, "--", "--auto"))
}
exit (Invoke-Godot @("--path", $project))
