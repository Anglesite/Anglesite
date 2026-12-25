# Runs `swift` for the Windows workflow (.github/workflows/windows.yml), with a time limit.
#
# Why not call `swift` in the workflow step itself: on Windows, Swift 6.4's build system sometimes
# stops for ever while it plans the build, and sometimes fails because one of its own steps still
# holds a file open ("used by another process"). A process that outlives `swift` can also keep a
# pipe open, and then the step does not end. So this script gives `swift` files to write to, shows
# them as they grow, stops all of its processes at the time limit, and can try again.
#
# It tries again only when there is no compiler error, because a compiler error stays.
#
#   scripts/windows-swift.ps1 -Log swift.log -Minutes 12 -Tries 3 -Arguments 'build', '-c', 'debug'
#
# -Log gets the output of the last try, without color codes.
param(
  [Parameter(Mandatory)][string]$Log,
  [Parameter(Mandatory)][int]$Minutes,
  [Parameter(Mandatory)][string[]]$Arguments,
  [int]$Tries = 1
)
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.Encoding]::UTF8

function Open-Growing([string]$path) {
  [IO.StreamReader]::new([IO.File]::Open($path, 'Open', 'Read', 'ReadWrite, Delete'), [Text.Encoding]::UTF8)
}

foreach ($try in 1..$Tries) {
  $files = "$Log.$try.out", "$Log.$try.err"
  $process = Start-Process swift -ArgumentList $Arguments -NoNewWindow -PassThru `
    -RedirectStandardOutput $files[0] -RedirectStandardError $files[1]
  $null = $process.Handle # Without this, ExitCode stays empty.
  $readers = $files | ForEach-Object { Open-Growing $_ }
  $end = (Get-Date).AddMinutes($Minutes)
  $stopped = $false
  do {
    $exited = $process.WaitForExit(2000)
    if (-not $exited -and (Get-Date) -gt $end) {
      taskkill /T /F /PID $process.Id | Out-Null
      $process.WaitForExit()
      $exited = $stopped = $true
    }
    foreach ($reader in $readers) { [Console]::Out.Write($reader.ReadToEnd()) }
  } until ($exited)
  $readers | ForEach-Object { $_.Dispose() }

  # The error file last, so that the reason for a failure is at the end of the log.
  $text = ($files | ForEach-Object { [IO.File]::ReadAllText($_) }) -join "`n"
  [IO.File]::WriteAllText($Log, ($text -replace "\x1b\[[0-9;]*m", ''))

  if (-not $stopped -and $process.ExitCode -eq 0) { exit 0 }
  $reason = if ($stopped) { "did not end in $Minutes minutes" } else { "failed with exit code $($process.ExitCode)" }
  "::warning::swift $($Arguments[0]) $reason (try $try of $Tries)."
  # An error in a macro, such as #expect, has "macro expansion #expect" in place of the file.
  if (Select-String -Path $Log -Pattern '(\.swift|macro expansion [^:]+):\d+:\d+: error:' -Quiet) { break }
}
exit 1
