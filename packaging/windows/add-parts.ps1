# Puts the parts that the app needs at run time next to a program that `swift build` made: Microsoft's
# library for WSL containers, and the app's own small git.
#
#   packaging/windows/add-parts.ps1 -Output .build\debug
param([Parameter(Mandatory)][string]$Output)
$ErrorActionPreference = 'Stop'
& "$PSScriptRoot\get-wslc-sdk.ps1"
Copy-Item "$PSScriptRoot\..\..\Sources\CWslc\sdk\lib\wslcsdk.dll" $Output
& "$PSScriptRoot\get-git.ps1" -Output $Output
