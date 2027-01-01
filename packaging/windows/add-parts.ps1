# Puts the parts that the app needs at run time next to a program that `swift build` made: Microsoft's
# library for WSL containers, the app's own small git, and the block editor's script.
#
#   packaging/windows/add-parts.ps1 -Output .build\debug
param([Parameter(Mandatory)][string]$Output)
$ErrorActionPreference = 'Stop'
& "$PSScriptRoot\get-wslc-sdk.ps1"
Copy-Item "$PSScriptRoot\..\..\Sources\CWslc\sdk\lib\wslcsdk.dll" $Output
& "$PSScriptRoot\get-git.ps1" -Output $Output
$engine = "$PSScriptRoot\..\..\Resources\wysiwyg-engine\engine.js"
if (Test-Path $engine) {
  New-Item -ItemType Directory -Force "$Output\wysiwyg-engine" | Out-Null
  Copy-Item $engine "$Output\wysiwyg-engine"
} else {
  Write-Warning 'The pages will only show, because the block editor is not built: bash scripts/build-wysiwyg-engine.sh'
}
