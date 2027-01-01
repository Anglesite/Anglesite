# Serves the app's template from our container image, on the ports that `anglesite-lan-host` uses on a
# Mac. Only for the Windows window workflow.
$ErrorActionPreference = 'Stop'
$wslc = 'C:\Program Files\WSL\wslc.exe'
$repo = (Resolve-Path "$PSScriptRoot/../..").Path
$image = Get-Content "$repo\container\CANONICAL_IMAGE_DIGEST" | Where-Object { $_ -match '@sha256:' } | Select-Object -First 1

# The same commands as in PodmanContainerControl, without the copy from git.
$share = "$env:RUNNER_TEMP\serve"
New-Item -ItemType Directory -Force $share | Out-Null
[IO.File]::WriteAllText("$share\serve.sh", @'
set -e
printf '127.0.0.1\tlocalhost\n' > /etc/hosts
mkdir -p /workspace
cp -r /run/template /workspace/site
cd /workspace/site
git init -q
/usr/local/bin/anglesite-hydrate /workspace/site
export ANGLESITE_MCP_TRANSPORT=http ANGLESITE_MCP_HOST=0.0.0.0 ANGLESITE_MCP_PORT=4399 ANGLESITE_PROJECT_ROOT=/workspace/site
node /usr/local/lib/anglesite-mcp/server/index.mjs &
exec npx astro dev --port 4321 --host 0.0.0.0
'@.Replace("`r`n", "`n"))
& $wslc run -d --name site -p 4321:4321 -p 4399:4399 -v "$repo\Resources\Template:/run/template:ro" -v "${share}:/run/serve:ro" $image sh /run/serve/serve.sh
if ($LASTEXITCODE) { throw 'The container did not start.' }

$end = (Get-Date).AddMinutes(5)
while ($true) {
  try { if ((Invoke-WebRequest http://127.0.0.1:4321/ -TimeoutSec 20).StatusCode -eq 200) { break } } catch { Start-Sleep 2 }
  if ((Get-Date) -gt $end) { & $wslc logs site; throw 'The template did not open in 5 minutes.' }
}
'The template is on http://127.0.0.1:4321/'
