# Runs the addon tests headless. Usage: tests/run_tests.ps1 -Godot "C:\path\to\godot.exe"
param([string]$Godot = "godot")
$project = Split-Path $PSScriptRoot -Parent
& $Godot --headless --path $project --script res://tests/run_tests.gd
$geometry = $LASTEXITCODE
& $Godot --headless --path $project --script res://tests/scene_tests.gd
if ($geometry -ne 0) { exit $geometry }
exit $LASTEXITCODE
