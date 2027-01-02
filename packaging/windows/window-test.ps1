# Opens the Windows app on this PC, does the steps of a test with the keyboard, and closes the app.
#
#   packaging/windows/window-test.ps1 -Arguments D:\My.anglesite -Steps {
#     Wait-Line 'preview ready' 300
#     Focus-Item 'About'; Press-Keys '{ENTER}'
#     Save-Picture $env:RUNNER_TEMP\about.png
#   }
#
# It is for GitHub's machines, because it presses keys. On your own PC, `swift run anglesite-windows`
# is enough.
param([string[]]$Arguments = @(), [string]$LanHost = '', [Parameter(Mandatory)][scriptblock]$Steps)
$ErrorActionPreference = 'Stop'
$exe = (Get-ChildItem .build -Recurse -Filter anglesite-windows.exe | Select-Object -First 1).FullName
$env:ANGLESITE_LAN_HOST = $LanHost
$env:WEBVIEW2_USER_DATA_FOLDER = "$env:TEMP\anglesite-webview2"
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes, System.Windows.Forms, System.Drawing
Add-Type -Namespace Anglesite -Name Win32 -MemberDefinition @'
[StructLayout(LayoutKind.Sequential)] public struct Rect { public int Left, Top, Right, Bottom; }
[DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr window, out Rect rect);
[DllImport("user32.dll")] public static extern bool PrintWindow(IntPtr window, IntPtr target, uint flags);
[DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr window);
'@
$uia = [Windows.Automation.AutomationElement]
$walker = [Windows.Automation.TreeWalker]::ControlViewWalker

function Start-App([string[]]$with, [string]$log) {
  $options = @{ FilePath = $exe; PassThru = $true; RedirectStandardOutput = "$log.out"; RedirectStandardError = $log }
  if ($with) { $options.ArgumentList = $with | ForEach-Object { "`"$_`"" } }
  $started = Start-Process @options
  $null = $started.Handle # without this, there is no exit code at the end
  $started
}

# The number of lines with $pattern in the app's log.
function Measure-Line([string]$pattern) { @(Select-String -Path $log -Pattern $pattern).Count }

# Waits until the log has $pattern, $count times.
function Wait-Line([string]$pattern, [int]$seconds = 30, [int]$count = 1) {
  $end = (Get-Date).AddSeconds($seconds)
  while ((Measure-Line $pattern) -lt $count) {
    if ($app.HasExited) { throw "The app stopped with exit code $($app.ExitCode)." }
    if ((Get-Date) -gt $end) { throw "The app did not write '$pattern' $count times in $seconds seconds." }
    Start-Sleep -Milliseconds 300
  }
}

# Waits until a file has $pattern $count times. The app saves each change of a page in the site's files.
function Wait-File([string]$path, [string]$pattern, [int]$count = 1, [int]$seconds = 30) {
  $start = Get-Date
  while (($found = ([regex]::Matches("$(Get-Content -Raw $path -ErrorAction SilentlyContinue)", $pattern)).Count) -ne $count) {
    if (((Get-Date) - $start).TotalSeconds -gt $seconds) {
      Get-Content $path
      throw "The file has '$pattern' $found times, and not $count."
    }
    Start-Sleep -Milliseconds 100
  }
  "SAVED | $pattern, $count times | $([math]::Round(((Get-Date) - $start).TotalSeconds, 1)) s"
}

# Waits until a file is there, or is gone.
function Wait-Path([string]$path, [bool]$isThere, [int]$seconds = 30) {
  $end = (Get-Date).AddSeconds($seconds)
  while ((Test-Path $path) -ne $isThere) {
    if ((Get-Date) -gt $end) { throw "'$path' is $(if ($isThere) { 'not there' } else { 'still there' })." }
    Start-Sleep -Milliseconds 200
  }
}

function Get-AppWindows {
  $own = [Windows.Automation.PropertyCondition]::new($uia::ProcessIdProperty, $app.Id)
  @($uia::RootElement.FindAll('Children', $own) | Where-Object { $_.Current.ClassName -eq 'WinUIDesktopWin32WindowClass' })
}

# Finds the first part that $condition is true for. Windows' own search ends at the web view, so this one
# goes around it: the parts of the window are three levels down.
function Find-Item($parent, $condition, [int]$depth = 0) {
  $child = $walker.GetFirstChild($parent)
  while ($child) {
    if ($child.Current.ClassName -notlike '*WebView2') {
      $item = if ($depth -lt 2) { Find-Item $child $condition ($depth + 1) } else { $child.FindFirst('Subtree', $condition) }
      if ($item) { return $item }
    }
    $child = $walker.GetNextSibling($child)
  }
}

# Gives the keyboard to the part with this name, as a screen reader says it, in the window $title. A part
# whose name changes has an id too.
function Focus-Item([string]$name, [string]$title = '', [int]$seconds = 20) {
  # The title of a field has the same name as the field.
  $named = [Windows.Automation.AndCondition]::new(
    [Windows.Automation.OrCondition]::new(
      [Windows.Automation.PropertyCondition]::new($uia::NameProperty, $name),
      [Windows.Automation.PropertyCondition]::new($uia::AutomationIdProperty, $name)),
    [Windows.Automation.PropertyCondition]::new($uia::IsKeyboardFocusableProperty, $true))
  $end = (Get-Date).AddSeconds($seconds)
  do {
    foreach ($window in Get-AppWindows | Where-Object { $_.Current.Name -like "$title*" }) {
      $item = Find-Item $window $named
      if ($item) {
        $null = [Anglesite.Win32]::SetForegroundWindow($window.Current.NativeWindowHandle)
        try { $item.SetFocus(); return } catch { }
      }
    }
    Start-Sleep -Milliseconds 500
  } until ((Get-Date) -gt $end)
  $canFocus = [Windows.Automation.PropertyCondition]::new($uia::IsKeyboardFocusableProperty, $true)
  $names = foreach ($window in Get-AppWindows) { $window.FindAll('Descendants', $canFocus) | ForEach-Object { "'$($_.Current.Name)'" } }
  throw "The window has nothing with the name '$name' that can have the focus. It has $($names -join ', ')."
}

function Press-Keys([string]$keys) {
  [Windows.Forms.SendKeys]::SendWait($keys)
  Start-Sleep -Milliseconds 500
}

# Goes down in an open menu until the item with this name has the keyboard, and presses it. Focus-Item can't
# do it: a menu is a window of its own, which loses the keys when the app's window comes to the front.
function Choose-Item([string]$name) {
  foreach ($try in 1..40) {
    if ($uia::FocusedElement.Current.Name -eq $name) { Press-Keys '{ENTER}'; return }
    [Windows.Forms.SendKeys]::SendWait('{DOWN}')
    Start-Sleep -Milliseconds 200
  }
  throw "The menu has no '$name'. The keyboard is at '$($uia::FocusedElement.Current.Name)'."
}

# The window draws itself into the picture, because Windows' own setup screen can cover it on a new
# machine. 2 is PW_RENDERFULLCONTENT, which the web view needs.
function Save-Picture([string]$path, [string]$title = '') {
  Start-Sleep 2 # A page is drawn a moment after it says so.
  $window = [IntPtr](Get-AppWindows | Where-Object { $_.Current.Name -like "$title*" } | Select-Object -First 1).Current.NativeWindowHandle
  $rect = [Anglesite.Win32+Rect]::new()
  $null = [Anglesite.Win32]::GetWindowRect($window, [ref]$rect)
  $bitmap = [Drawing.Bitmap]::new($rect.Right - $rect.Left, $rect.Bottom - $rect.Top)
  $graphics = [Drawing.Graphics]::FromImage($bitmap)
  $target = $graphics.GetHdc()
  $null = [Anglesite.Win32]::PrintWindow($window, $target, 2)
  $graphics.ReleaseHdc($target)
  $bitmap.Save($path, [Drawing.Imaging.ImageFormat]::Png)
}

function Close-Window([string]$title = '') {
  Get-AppWindows | Where-Object { $_.Current.Name -like "$title*" } |
    ForEach-Object { $_.GetCurrentPattern([Windows.Automation.WindowPattern]::Pattern).Close() }
}

$log = "$env:TEMP\anglesite-window.log"
$app = Start-App $Arguments $log
try {
  . $Steps
  # Each window closes, and the app ends by itself, with no container left.
  Close-Window
  if (-not $app.WaitForExit(60000)) { throw 'The app did not end one minute after its last window closed.' }
  if ($app.ExitCode) { throw "The app ended with exit code $($app.ExitCode)." }
  'The app ended.'
} catch {
  $focused = $uia::FocusedElement.Current
  "The keyboard is at '$($focused.Name)' ($($focused.ClassName)) of process $($focused.ProcessId), and the app is $($app.Id)."
  if (-not $app.HasExited) { Save-Picture "$env:RUNNER_TEMP\9-failure.png" }
  throw
} finally {
  if (-not $app.HasExited) { taskkill /T /F /PID $app.Id | Out-Null }
  Get-Content "$log.out", $log | ForEach-Object { "W| $_" }
}
