# Makes a new site from the app's template, for a test of the Windows app.
#
#   packaging/windows/make-test-site.ps1 -Output D:\Garden.anglesite -Name 'Garden Club'
param([Parameter(Mandatory)][string]$Output, [Parameter(Mandatory)][string]$Name)
$ErrorActionPreference = 'Stop'
$source = "$Output\Source"
New-Item -ItemType Directory -Force $Output | Out-Null
Copy-Item -Recurse "$PSScriptRoot\..\..\Resources\Template" $source
@"
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>AnglesiteFormatVersion</key><integer>1</integer>
  <key>AnglesiteSiteID</key><string>$([guid]::NewGuid().ToString().ToUpper())</string>
  <key>AnglesiteDisplayName</key><string>$Name</string>
  <key>AnglesiteCreatedDate</key><date>2027-01-01T00:00:00Z</date>
</dict>
</plist>
"@ | Set-Content -Encoding utf8 "$Output\Info.plist"
git -C $source init -q -b main
git -C $source add -A
git -C $source -c user.name=Test -c user.email=test@example.invalid commit -q -m 'A test site'
if ($LASTEXITCODE) { throw 'git failed.' }
"Made $Output"
