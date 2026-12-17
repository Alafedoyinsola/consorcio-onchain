# Adds the VRF consumer and funds the throwaway tester wallets in one signed batch (one password prompt).
$ErrorActionPreference = 'Stop'
Set-Location $PSScriptRoot
$forge = Join-Path $env:USERPROFILE '.foundry\bin\forge.exe'
$dep = Get-Content ..\web\public\deployment.sepolia.json | ConvertFrom-Json
$env:VRF_SUB_ID = (Get-Content vrf-sub-id.txt).Trim()
$env:RANDOMNESS = $dep.randomness
$env:TESTERS = ((node ..\web\scripts\testers.mjs addresses) | ForEach-Object { ($_ -split ' ')[0] }) -join ','

Write-Host ''
Write-Host '=== Setup: add VRF consumer + send 0.001 test ETH to 4 tester wallets ===' -ForegroundColor Green
Write-Host "Consumer: $env:RANDOMNESS"
Write-Host "Testers:  $env:TESTERS"
Write-Host 'Enter your keystore password when asked.'
& $forge script script/Setup.s.sol:Setup --rpc-url arbitrum_sepolia --account deployer --sender 0x548c2aB49A592c288F69F9B618A723DA47e56F89 --broadcast
if ($LASTEXITCODE -ne 0) { throw 'Setup failed.' }
Write-Host ''
Write-Host 'Done. Tell Claude "check".' -ForegroundColor Green
