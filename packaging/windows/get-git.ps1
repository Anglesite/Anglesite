# Gets the small git that the app brings, MinGit from Git for Windows, and puts it where the app
# looks for it: in the folder `git` next to the program. See HostTool.swift.
#
#   packaging/windows/get-git.ps1 -Output .build\debug
#
# Git has the license GPL-2.0, and the other programs in the folder have their own. All texts are in
# the folder: LICENSE.txt and ucrt64\share\licenses (on ARM clangarm64\share\licenses). The app only
# starts git as a program of its own.
param([Parameter(Mandatory)][string]$Output)
$ErrorActionPreference = 'Stop'

# To change the version, take the checksums from the release's own page:
# https://github.com/git-for-windows/git/releases
$version = '2.56.1'
$release = "v$version.windows.1"
$arch, $hash = if ($env:PROCESSOR_ARCHITECTURE -eq 'ARM64') {
  'arm64', '96571e442e90523a90e5fd8661b4c4e43bc192910f3c6db938816e6955b4cc8c'
} else {
  '64-bit', '4a92850b6e917da4fd010669b614b55dccf5b0ec333a534cc4be4700dfefdafd'
}

$folder = Join-Path $Output 'git'
if ((Test-Path "$folder\version.txt") -and (Get-Content "$folder\version.txt") -eq "$version $arch") { return }
$zip = Join-Path ([IO.Path]::GetTempPath()) "MinGit-$version-$arch.zip"
curl.exe -fsSL --retry 3 -o $zip "https://github.com/git-for-windows/git/releases/download/$release/MinGit-$version-$arch.zip"
if ($LASTEXITCODE) { throw "Could not download MinGit $version." }
if ((Get-FileHash $zip -Algorithm SHA256).Hash -ne $hash) { throw 'MinGit has a different checksum.' }
if (Test-Path $folder) { Remove-Item -Recurse -Force $folder }
Expand-Archive $zip $folder
Remove-Item $zip

# Its own setup reads the setup of a Git that the person installed, and opens a window to sign in.
# The app's git must do the same on each computer, and the app signs in itself.
Set-Content "$folder\etc\gitconfig" -Encoding ascii @'
[core]
	symlinks = false
	autocrlf = false
	eol = lf
	longpaths = true
'@
Set-Content "$folder\version.txt" "$version $arch"
"Put git $version ($arch) in $folder"
