# Builds the container proof and measures it on this PC. See README.md in this folder.
#
#   scripts/windows-container-proof/run.ps1 -Work D:\proof
#
# -Work gets Microsoft's package, the made-up site (about 5 GB) and the container's disk file.
param(
  [Parameter(Mandatory)][string]$Work,
  [int]$Posts = 1900,
  [int]$Photos = 2000,
  [int]$PhotoBytes = 1073741
)
$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path "$PSScriptRoot/../..").Path

# Microsoft's API for WSL containers, MIT license. The same version as the WSL app itself.
$version = '3.0.5'
$sha256 = '23e905e0f0925834d9960d4d752f8bedcbd34cb59a20fb0578c6336745f8e88f'
$sdk = "$Work\wslc-sdk"
if (-not (Test-Path $sdk)) {
  New-Item -ItemType Directory -Force $Work | Out-Null
  $zip = "$Work\wslc-sdk.zip"
  curl.exe -fsSL --retry 3 -o $zip "https://api.nuget.org/v3-flatcontainer/microsoft.wsl.containers/$version/microsoft.wsl.containers.$version.nupkg"
  if ($LASTEXITCODE) { throw 'Could not download Microsoft.WSL.Containers.' }
  if ((Get-FileHash $zip -Algorithm SHA256).Hash -ne $sha256) { throw 'Microsoft.WSL.Containers has a different checksum.' }
  Expand-Archive $zip $sdk
}
$arch = if ($env:PROCESSOR_ARCHITECTURE -eq 'ARM64') { 'win-arm64' } else { 'win-x64' }

$build = 'build', '-c', 'release', '--package-path', $PSScriptRoot, '--scratch-path', "$Work\build",
  '-Xcc', "-I$sdk\include", '-Xlinker', "-L$sdk\runtimes\$arch"
& "$repo\scripts\windows-swift.ps1" -Log "$Work\swift.log" -Minutes 10 -Tries 3 -Arguments $build
if ($LASTEXITCODE) { throw 'The build failed.' }
$proof = (Get-ChildItem "$Work\build" -Recurse -Filter container-proof.exe | Select-Object -First 1).FullName
Copy-Item "$sdk\runtimes\$arch\native\wslcsdk.dll" (Split-Path $proof)

$site = "$Work\site"
if (-not (Test-Path $site)) {
  $begin = Get-Date
  & $proof make-site "$repo\Resources\Template" $site $Posts $Photos $PhotoBytes
  if ($LASTEXITCODE) { throw 'Could not make the site.' }
  "Made the site in $([int]((Get-Date) - $begin).TotalSeconds) s"
}
Remove-Item -Recurse -Force "$Work\storage" -ErrorAction SilentlyContinue
$image = Get-Content "$repo\container\CANONICAL_IMAGE_DIGEST" | Where-Object { $_ -match '@sha256:' } | Select-Object -First 1
& $proof measure $site "$Work\storage" $image | Tee-Object "$Work\result.txt"
exit $LASTEXITCODE
