# Builds the native kernel into addons/gams_godot_advanced_mesh_shatterer/bin.
# Needs: git, CMake and a C++ compiler (Visual Studio Build Tools on Windows).
param([ValidateSet("all", "template_debug", "template_release")] [string]$Target = "all")
$ErrorActionPreference = "Stop"
Set-Location $PSScriptRoot
if (-not (Test-Path "godot-cpp")) {
    git clone --depth 1 --branch godot-4.5-stable https://github.com/godotengine/godot-cpp godot-cpp
}
# A running Godot editor keeps the DLL locked. Windows still allows moving a
# loaded DLL, so move old builds out of the way before linking.
$old = Join-Path $PSScriptRoot "build/old"
New-Item -ItemType Directory -Force $old | Out-Null
Get-ChildItem "../addons/gams_godot_advanced_mesh_shatterer/bin" -Filter "*.dll" -ErrorAction SilentlyContinue | ForEach-Object {
    Move-Item $_.FullName (Join-Path $old ("{0}.{1}" -f $_.Name, (Get-Date -Format "yyyyMMddHHmmss"))) -Force
}
$targets = if ($Target -eq "all") { @("template_debug", "template_release") } else { @($Target) }
foreach ($t in $targets) {
    $dir = "build/$t"
    cmake -S . -B $dir "-DGODOTCPP_TARGET=$t"
    cmake --build $dir --config Release --parallel
}
