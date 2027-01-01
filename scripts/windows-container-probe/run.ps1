# Builds the container probe and opens a large made-up site with it. See README.md in this folder.
#
#   scripts/windows-container-probe/run.ps1 -Work D:\probe
#
# -Work gets the made-up site (about 5 GB) and the disk of the containers.
param(
  [Parameter(Mandatory)][string]$Work,
  [int]$Posts = 1900,
  [int]$Photos = 2000,
  [int]$PhotoBytes = 1073741
)
$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path "$PSScriptRoot/../..").Path
Set-Location $repo
New-Item -ItemType Directory -Force $Work | Out-Null

$env:ANGLESITE_WINDOWS_CONTAINER = '1'
packaging/windows/get-wslc-sdk.ps1
# Visual Studio 2026 refuses a compiler that it doesn't know, and Swift 6.4's is one.
scripts/windows-swift.ps1 -Log "$Work\swift.log" -Minutes 14 -Tries 3 -Arguments `
  'build', '-c', 'debug', '--product', 'anglesite-windows-container-probe', '-Xcxx', '-D_ALLOW_COMPILER_AND_STL_VERSION_MISMATCH'
if ($LASTEXITCODE) { throw 'The build failed.' }
packaging/windows/get-git.ps1 -Output .build\debug
Copy-Item Sources\CWslc\sdk\lib\wslcsdk.dll .build\debug
$probe = "$repo\.build\debug\anglesite-windows-container-probe.exe"

$site = "$Work\Probe.anglesite\Source"
if (-not (Test-Path $site)) {
  New-Item -ItemType Directory -Force (Split-Path $site) | Out-Null
  & $probe make-site "$repo\Resources\Template" $site $Posts $Photos $PhotoBytes
  if ($LASTEXITCODE) { throw 'Could not make the site.' }
}
Remove-Item -Recurse -Force "$Work\storage" -ErrorAction SilentlyContinue
& $probe open $site "$Work\storage" | Tee-Object "$Work\result.txt"
exit $LASTEXITCODE
