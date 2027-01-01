# Gets Microsoft's API for WSL containers, for the target AnglesiteWindowsContainer: its header, its
# library, and the DLL that must be next to the program.
#
#   packaging/windows/get-wslc-sdk.ps1
$ErrorActionPreference = 'Stop'
$version = '3.0.5'
$hash = '23e905e0f0925834d9960d4d752f8bedcbd34cb59a20fb0578c6336745f8e88f'
$folder = (Resolve-Path "$PSScriptRoot\..\..\Sources\CWslc").Path + '\sdk'
if ((Test-Path "$folder\version.txt") -and (Get-Content "$folder\version.txt") -eq $version) { return }

$zip = Join-Path ([IO.Path]::GetTempPath()) "wslc-sdk-$version.zip"
curl.exe -fsSL --retry 3 -o $zip "https://api.nuget.org/v3-flatcontainer/microsoft.wsl.containers/$version/microsoft.wsl.containers.$version.nupkg"
if ($LASTEXITCODE) { throw 'Could not download Microsoft.WSL.Containers.' }
if ((Get-FileHash $zip -Algorithm SHA256).Hash -ne $hash) { throw 'Microsoft.WSL.Containers has a different checksum.' }
if (Test-Path $folder) { Remove-Item -Recurse -Force $folder }
Expand-Archive $zip "$folder\package"
Remove-Item $zip

$arch = if ($env:PROCESSOR_ARCHITECTURE -eq 'ARM64') { 'win-arm64' } else { 'win-x64' }
New-Item -ItemType Directory -Force "$folder\lib" | Out-Null
Move-Item "$folder\package\include" "$folder\include"
Move-Item "$folder\package\NOTICE.txt" $folder
Move-Item "$folder\package\runtimes\$arch\wslcsdk.lib" "$folder\lib"
Move-Item "$folder\package\runtimes\$arch\native\wslcsdk.dll" "$folder\lib"
Remove-Item -Recurse -Force "$folder\package"
Set-Content "$folder\version.txt" $version
"Put Microsoft.WSL.Containers $version ($arch) in $folder"
