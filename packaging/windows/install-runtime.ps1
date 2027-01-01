# Installs the Windows App Runtime, which holds the window parts, for this user. The version must be
# the one in WindowsUI/generate.ps1. The MSIX package of the app will name it instead, and Windows
# then gets it by itself.
#
#   packaging/windows/install-runtime.ps1
$ErrorActionPreference = 'Stop'
$version = '2.7.2'
$hash = '635593bfb285050f72806e50fe2d0d29a2a4371bc89348c446df49dde91ad4a2'
$folder = "$env:TEMP\anglesite-windows-app-runtime-$version"
if (Get-AppxPackage Microsoft.WindowsAppRuntime.2 | Where-Object { [version]$_.Version -ge [version]"$version.0" }) { return }
if (-not (Test-Path $folder)) {
  New-Item -ItemType Directory -Force (Split-Path $folder) | Out-Null
  $zip = "$folder.zip"
  curl.exe -fsSL --retry 3 -o $zip "https://api.nuget.org/v3-flatcontainer/microsoft.windowsappsdk.runtime/$version/microsoft.windowsappsdk.runtime.$version.nupkg"
  if ($LASTEXITCODE) { throw 'Could not download the Windows App Runtime.' }
  if ((Get-FileHash $zip -Algorithm SHA256).Hash -ne $hash) { throw 'The Windows App Runtime has a different checksum.' }
  Expand-Archive $zip $folder
  Remove-Item $zip
}
$arch = if ($env:PROCESSOR_ARCHITECTURE -eq 'ARM64') { 'win10-arm64' } else { 'win10-x64' }
# The framework first, because the others need it.
foreach ($name in 'Microsoft.WindowsAppRuntime.2', 'Microsoft.WindowsAppRuntime.Main.2', 'Microsoft.WindowsAppRuntime.Singleton.2', 'Microsoft.WindowsAppRuntime.DDLM.2') {
  Add-AppxPackage "$folder\tools\MSIX\$arch\$name.msix" -ForceUpdateFromAnyVersion
  "Installed $name"
}
