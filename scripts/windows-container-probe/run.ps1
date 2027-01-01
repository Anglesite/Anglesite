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

# One close of a site in 81 never came to its end, and nobody knows why yet (#569). So when the
# probe writes nothing for four minutes, this shows where each of its threads is, and stops it.
$result = "$Work\result.txt"
$process = Start-Process -PassThru -NoNewWindow -FilePath $probe -ArgumentList 'open', $site, "$Work\storage" `
  -RedirectStandardOutput $result -RedirectStandardError "$Work\errors.txt"
$null = $process.Handle # without this, there is no exit code at the end
$shown = 0
$quiet = [Diagnostics.Stopwatch]::StartNew()
do {
  $ended = $process.WaitForExit(2000)
  $lines = @(Get-Content $result)
  if ($lines.Count -gt $shown) {
    $lines[$shown..($lines.Count - 1)]
    $shown = $lines.Count
    $quiet.Restart()
  }
  if (-not $ended -and $quiet.Elapsed.TotalMinutes -gt 4) {
    'FAILED: the probe hangs. Its threads:'
    $lldb = Start-Process -PassThru -NoNewWindow -FilePath lldb.exe -RedirectStandardOutput "$Work\threads.txt" `
      -ArgumentList '-p', $process.Id, '-o', '"thread backtrace all"', '-o', 'detach', '-o', 'quit'
    if (-not $lldb.WaitForExit(300000)) { $lldb.Kill() }
    Get-Content "$Work\threads.txt"
    $process.Kill()
    exit 1
  }
} until ($ended)
Get-Content "$Work\errors.txt"
exit $process.ExitCode
