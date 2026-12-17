# Publishes the Sepolia build of the app to Vercel as project "consorcio-onchain".
# First run: log in to Vercel in the browser window that opens (or choose a method in the menu).
$ErrorActionPreference = 'Stop'
Set-Location $PSScriptRoot
$v = 'vercel@69.4.0'

$auth = @("$env:APPDATA\com.vercel.cli\Data\auth.json", "$env:LOCALAPPDATA\com.vercel.cli\Data\auth.json", "$env:APPDATA\com.vercel.cli\auth.json") | Where-Object { Test-Path $_ }
if (-not $auth) {
  Write-Host 'Log in to Vercel (a browser window may open):' -ForegroundColor Green
  npx --yes $v login
  if ($LASTEXITCODE -ne 0) { throw 'Vercel login failed.' }
}
if (-not (Test-Path .vercel\project.json)) {
  npx --yes $v link --yes --project consorcio-onchain
  if ($LASTEXITCODE -ne 0) { throw 'Vercel link failed.' }
}
npx --yes $v deploy --prod --yes
if ($LASTEXITCODE -ne 0) { throw 'Vercel deploy failed.' }
Write-Host ''
Write-Host 'Deployed. Tell Claude "check".' -ForegroundColor Green
