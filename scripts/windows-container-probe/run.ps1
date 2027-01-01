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
$log = "$Work\loop.txt"
$process = Start-Process -PassThru -NoNewWindow -FilePath $probe -ArgumentList 'loop', $site, "$Work\storage" -RedirectStandardOutput $log -RedirectStandardError "$Work\loop.err"
$size = 0; $quiet = 0
while (-not $process.HasExited) {
  Start-Sleep 5
  $now = (Get-Item $log).Length
  if ($now -eq $size) { $quiet += 5 } else { $quiet = 0; $size = $now }
  if ($quiet -ge 240) {
    Get-Content $log | Select-String 'ROUND|STOP|FAILED'
    Get-Content $log -Tail 30
    '--- it hangs: the stacks'
    $lldb = (Get-Command lldb.exe).Source
    $lldb
    Start-Process -NoNewWindow -FilePath $lldb -ArgumentList '-b', '-p', $process.Id, '-o', '"thread backtrace all"', '-o', 'detach' -RedirectStandardOutput "$Work\stacks.txt" -RedirectStandardError "$Work\stacks.err" -PassThru | Wait-Process -Timeout 240
    Get-Content "$Work\stacks.txt" -Tail 900
    Get-Content "$Work\stacks.err" -Tail 40
    Get-Process | Where-Object Name -match 'wsl|vmmem|vmcompute' | Format-Table
    Stop-Process $process
    exit 1
  }
}
Get-Content $log | Select-String 'ROUND|STOP|FAILED'
Get-Content "$Work\loop.err" -Tail 20
exit 0
