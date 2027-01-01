# Puts the built app and all that it needs in one folder, so that a PC or a virtual machine
# without Swift can open it. The product's package (MSIX) comes later (#569).
#
#   packaging/windows/pack-test-window.ps1 -Output D:\window
param([Parameter(Mandatory)][string]$Output)
$ErrorActionPreference = 'Stop'
$arch = if ($env:PROCESSOR_ARCHITECTURE -eq 'ARM64') { 'arm64' } else { 'x64' }
$build = Split-Path (Get-ChildItem .build -Recurse -Filter anglesite-windows.exe | Select-Object -First 1).FullName
New-Item -ItemType Directory -Force $Output | Out-Null
Copy-Item "$build\anglesite-windows.exe" $Output
Get-ChildItem $build -Directory | Where-Object { $_.Name -match '\.(resources|bundle)$' } | Copy-Item -Destination $Output -Recurse
& "$PSScriptRoot\add-parts.ps1" -Output $Output

# The libraries of Swift and of Visual C++, which their licenses permit an app to ship.
$swift = Split-Path (Get-Command swiftCore.dll -ErrorAction Stop).Source
Copy-Item "$swift\*.dll" $Output
$studio = & "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe" -latest -products * -property installationPath
Get-ChildItem "$studio\VC\Redist\MSVC\*\$arch\Microsoft.VC*.CRT\*.dll" | Copy-Item -Destination $Output

Copy-Item "$PSScriptRoot\install-runtime.ps1" $Output
Set-Content "$Output\Start.cmd" -Encoding ascii @'
@echo off
rem Start.cmd               opens the app
rem Start.cmd 10.211.55.2   opens it with the site that a Mac serves (see README.md in the repository)
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0install-runtime.ps1" || (pause & exit /b 1)
set ANGLESITE_LAN_HOST=%1
start "" /D "%~dp0" "%~dp0anglesite-windows.exe"
'@
"Packed $((Get-ChildItem $Output -Recurse -File | Measure-Object Length -Sum).Sum / 1MB) MB in $Output"
