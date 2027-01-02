# Puts the parts that the app needs at run time next to a program that `swift build` made: Microsoft's
# library for WSL containers, the app's own small git, the list of CSS properties, the template, the app's
# version, and the block editor's script.
#
#   packaging/windows/add-parts.ps1 -Output .build\debug
param([Parameter(Mandatory)][string]$Output)
$ErrorActionPreference = 'Stop'
& "$PSScriptRoot\get-wslc-sdk.ps1"
Copy-Item "$PSScriptRoot\..\..\Sources\CWslc\sdk\lib\wslcsdk.dll" $Output
& "$PSScriptRoot\get-git.ps1" -Output $Output
$resources = "$PSScriptRoot\..\..\Resources"
New-Item -ItemType Directory -Force "$Output\CSSProperties" | Out-Null
Copy-Item "$resources\CSSProperties\properties.json" "$Output\CSSProperties"
# The safety check compares a site's files with these, so a developer's own build results stay out.
robocopy "$resources\Template" "$Output\Template" /MIR /XD node_modules dist .astro .wrangler /NFL /NDL /NJH /NJS /NP | Out-Null
if ($LASTEXITCODE -ge 8) { throw "The template was not copied (robocopy: $LASTEXITCODE)." }
$global:LASTEXITCODE = 0 # robocopy's 1 to 7 are kinds of success
$version = (Select-String "$PSScriptRoot\..\..\project.yml" -Pattern 'MARKETING_VERSION: "(.+)"' | Select-Object -First 1).Matches.Groups[1].Value
Set-Content "$Output\version.txt" $version -Encoding ascii
$engine = "$resources\wysiwyg-engine\engine.js"
if (Test-Path $engine) {
  New-Item -ItemType Directory -Force "$Output\wysiwyg-engine" | Out-Null
  Copy-Item $engine "$Output\wysiwyg-engine"
} else {
  Write-Warning 'The pages will only show, because the block editor is not built: bash scripts/build-wysiwyg-engine.sh'
}
