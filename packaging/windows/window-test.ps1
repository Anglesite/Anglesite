# Opens the Windows test window on this PC, waits for what it writes, and saves a picture of it.
#
#   packaging/windows/window-test.ps1                      the built-in test page
#   packaging/windows/window-test.ps1 -LanHost 10.211.55.2 a site on another computer
#
# It is for GitHub's machines. On your own PC, `swift run anglesite-windows` is enough.
param(
  [string]$LanHost = '',
  [string]$Picture = "$env:RUNNER_TEMP\window.png",
  [string]$Expect = 'page shows answer 1: Swift on Windows got',
  [int]$Seconds = 60
)
$ErrorActionPreference = 'Stop'
$exe = (Get-ChildItem .build -Recurse -Filter anglesite-windows.exe | Select-Object -First 1).FullName
$env:ANGLESITE_LAN_HOST = $LanHost
$env:WEBVIEW2_USER_DATA_FOLDER = "$env:TEMP\anglesite-webview2"
$log = "$env:TEMP\window.err"
$process = Start-Process $exe -PassThru -RedirectStandardOutput "$env:TEMP\window.out" -RedirectStandardError $log
$null = $process.Handle
$end = (Get-Date).AddSeconds($Seconds)
do {
  Start-Sleep 1
  $found = Select-String -Path $log -Pattern $Expect -Quiet
} until ($found -or $process.HasExited -or (Get-Date) -gt $end)
Start-Sleep 3 # The page is drawn a moment after it says so.

Add-Type -AssemblyName System.Windows.Forms, System.Drawing
$screen = [Windows.Forms.Screen]::PrimaryScreen.Bounds
$bitmap = [Drawing.Bitmap]::new($screen.Width, $screen.Height)
[Drawing.Graphics]::FromImage($bitmap).CopyFromScreen($screen.Location, [Drawing.Point]::Empty, $screen.Size)
$bitmap.Save($Picture, [Drawing.Imaging.ImageFormat]::Png)
$running = -not $process.HasExited
if ($running) { taskkill /T /F /PID $process.Id | Out-Null }
Get-Content "$env:TEMP\window.out", $log | ForEach-Object { "W| $_" }
if (-not $running) { throw "The window stopped with exit code $($process.ExitCode)." }
if (-not $found) { throw "The window did not write '$Expect' in $Seconds seconds." }
