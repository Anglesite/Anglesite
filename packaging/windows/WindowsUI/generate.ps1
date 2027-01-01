# Makes the Swift code for Microsoft's window parts. See README.md in this folder.
#
#   packaging/windows/WindowsUI/generate.ps1
$ErrorActionPreference = 'Stop'
$packages = "$PSScriptRoot\.packages"
$generated = "$PSScriptRoot\Sources\Generated"

# The Windows App SDK is one NuGet package that only names others. These are the ones with a
# description of the window parts (winmd files). To change the version, change it in all lines, and
# in WindowsAppRuntime.swift.
$pins = @(
  @{ Id = 'Microsoft.WindowsAppSDK.WinUI'; Version = '2.7.2'; Hash = '59eda5a550a80c0613d4ad8529b51241fbbbcec20da8a029fd9931e71f2b6435' }
  @{ Id = 'Microsoft.WindowsAppSDK.InteractiveExperiences'; Version = '2.7.2'; Hash = '0c13e1aa123401481ae230b313d40304084002256013925aee96c89f372744b5' }
  @{ Id = 'Microsoft.WindowsAppSDK.Foundation'; Version = '2.7.2'; Hash = 'a9adc6a1b868aa3ff4b726a27998f2c6d40de025ca3aa5f695d7d93b04062b38' }
  # The version that Microsoft.WindowsAppSDK.WinUI names.
  @{ Id = 'Microsoft.Web.WebView2'; Version = '1.0.3719.77'; Hash = '2f6be3a10a1a8d6d1fde986af4131dab344f8181fffe75590824e0f4b037ed73' }
  # The tool that makes the Swift code.
  @{ Id = 'TheBrowserCompany.SwiftWinRT'; Version = '0.6.0'; Hash = '7262333b4a1dcf5d6ad0f4ed14736eaa860bab99daf8ed9e35ddce63b21b679f' }
)
New-Item -ItemType Directory -Force $packages | Out-Null
foreach ($pin in $pins) {
  $folder = "$packages\$($pin.Id)"
  if (Test-Path $folder) { continue }
  $id = $pin.Id.ToLower()
  $zip = "$packages\$id.zip"
  curl.exe -fsSL --retry 3 -o $zip "https://api.nuget.org/v3-flatcontainer/$id/$($pin.Version)/$id.$($pin.Version).nupkg"
  if ($LASTEXITCODE) { throw "Could not download $($pin.Id)." }
  if ((Get-FileHash $zip -Algorithm SHA256).Hash -ne $pin.Hash) { throw "$($pin.Id) has a different checksum." }
  Expand-Archive $zip $folder
  Remove-Item $zip
}

$inputs = @(
  "$packages\Microsoft.WindowsAppSDK.WinUI\metadata"
  "$packages\Microsoft.WindowsAppSDK.InteractiveExperiences\metadata\10.0.18362.0"
  "$packages\Microsoft.WindowsAppSDK.Foundation\metadata"
  "$packages\Microsoft.Web.WebView2\lib"
) | ForEach-Object { Get-ChildItem $_ -Filter *.winmd } | ForEach-Object { "-input `"$($_.FullName)`"" }
# Windows' own types, from the Windows SDK that Swift needs anyway.
$inputs += '-input 10.0.26100.0'
$includes = Get-Content "$PSScriptRoot\types.txt" | Where-Object { $_ -and $_ -notlike '#*' } | ForEach-Object { "-include $_" }
$excludes = Get-Content "$PSScriptRoot\excluded-types.txt" | Where-Object { $_ -and $_ -notlike '#*' } | ForEach-Object { "-exclude $_" }

$output = "$packages\output"
Remove-Item -Recurse -Force $output, $generated -ErrorAction SilentlyContinue
$arguments = "$packages\arguments.rsp"
@("-output `"$output`"") + $inputs + $includes + $excludes | Set-Content -Encoding ascii $arguments
& "$packages\TheBrowserCompany.SwiftWinRT\bin\swiftwinrt.exe" "@$arguments"
if ($LASTEXITCODE) { throw 'swiftwinrt failed.' }
Move-Item "$output\Sources" $generated

# For a property that is an array of objects the tool writes [Type!], which Swift does not allow.
foreach ($file in Get-ChildItem "$generated\WinUI" -Filter *.swift) {
  $code = [IO.File]::ReadAllText($file.FullName)
  $fixed = $code -replace '(?m)^(    public var \w+ : \[[\w.]+)!\] \{', '$1?] {'
  if ($fixed -ne $code) { [IO.File]::WriteAllText($file.FullName, $fixed) }
}

$arch = if ($env:PROCESSOR_ARCHITECTURE -eq 'ARM64') { 'win-arm64' } else { 'win-x64' }
$resources = "$PSScriptRoot\Sources\WindowsUISupport\Generated"
New-Item -ItemType Directory -Force $resources | Out-Null
Copy-Item "$packages\Microsoft.WindowsAppSDK.Foundation\runtimes\$arch\native\Microsoft.WindowsAppRuntime.Bootstrap.dll" $resources
Copy-Item "$packages\Microsoft.Web.WebView2\runtimes\$arch\native_uap\Microsoft.Web.WebView2.Core.dll" $resources
'Made the Swift code for: ' + ((Get-ChildItem $generated -Directory).Name -join ', ')
