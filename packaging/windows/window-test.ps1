# Opens the Windows test window on this PC, waits for what it writes, and saves a picture of it.
#
#   packaging/windows/window-test.ps1                      the built-in test page
#   packaging/windows/window-test.ps1 -LanHost 10.211.55.2 a site on another computer
#
# It is for GitHub's machines. On your own PC, `swift run anglesite-windows` is enough.
param(
  [string]$LanHost = '',
  [string]$Picture = "$env:RUNNER_TEMP\window.png",
  # A page in the tree to open with the keyboard. The name is the one that a screen reader says.
  [string]$Open = '',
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
function Wait-Line([string]$pattern) {
  $end = (Get-Date).AddSeconds($Seconds)
  do {
    Start-Sleep 1
    $found = Select-String -Path $log -Pattern $pattern -Quiet
  } until ($found -or $process.HasExited -or (Get-Date) -gt $end)
  $found
}
$found = Wait-Line $Expect
if ($found -and $Open) {
  Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes, System.Windows.Forms
  $handle = (Get-Process -Id $process.Id).MainWindowHandle
  $item = [Windows.Automation.AutomationElement]::FromHandle($handle).FindFirst('Descendants',
    [Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::NameProperty, $Open))
  if ($item) {
    $item.SetFocus()
    [Windows.Forms.SendKeys]::SendWait('{ENTER}')
  }
  $Expect = "$([regex]::Escape($Open)) opened"
  $found = Wait-Line $Expect
}
Start-Sleep 3 # The page is drawn a moment after it says so.

# The window draws itself into the picture, because Windows' own setup screen can cover it on a new
# machine. 2 is PW_RENDERFULLCONTENT, which the web view needs.
Add-Type -AssemblyName System.Drawing
Add-Type -Namespace Anglesite -Name Win32 -MemberDefinition @'
[StructLayout(LayoutKind.Sequential)] public struct Rect { public int Left, Top, Right, Bottom; }
[DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr window, out Rect rect);
[DllImport("user32.dll")] public static extern bool PrintWindow(IntPtr window, IntPtr target, uint flags);
'@
$window = (Get-Process -Id $process.Id -ErrorAction SilentlyContinue).MainWindowHandle
if ($window) {
  $rect = [Anglesite.Win32+Rect]::new()
  $null = [Anglesite.Win32]::GetWindowRect($window, [ref]$rect)
  $bitmap = [Drawing.Bitmap]::new($rect.Right - $rect.Left, $rect.Bottom - $rect.Top)
  $graphics = [Drawing.Graphics]::FromImage($bitmap)
  $target = $graphics.GetHdc()
  $null = [Anglesite.Win32]::PrintWindow($window, $target, 2)
  $graphics.ReleaseHdc($target)
  $bitmap.Save($Picture, [Drawing.Imaging.ImageFormat]::Png)
}
$running = -not $process.HasExited
if ($running) { taskkill /T /F /PID $process.Id | Out-Null }
Get-Content "$env:TEMP\window.out", $log | ForEach-Object { "W| $_" }
if (-not $running) { throw "The window stopped with exit code $($process.ExitCode)." }
if (-not $found) { throw "The window did not write '$Expect' in $Seconds seconds." }
