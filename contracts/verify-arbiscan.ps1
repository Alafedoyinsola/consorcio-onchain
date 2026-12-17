# Verifies the Arbitrum Sepolia contracts on Arbiscan (Etherscan API v2).
# Needs a free API key from https://etherscan.io/myapikey (one key works for Arbiscan too).
# The key is typed here, hidden, and lives only in this process; it is not saved.
$ErrorActionPreference = 'Stop'
Set-Location $PSScriptRoot
$forge = Join-Path $env:USERPROFILE '.foundry\bin\forge.exe'
$cast = Join-Path $env:USERPROFILE '.foundry\bin\cast.exe'
$dep = Get-Content ..\web\public\deployment.sepolia.json | ConvertFrom-Json

if (-not $env:ETHERSCAN_API_KEY) {
  $s = Read-Host 'Paste your Etherscan API key (hidden)' -AsSecureString
  $env:ETHERSCAN_API_KEY = [Runtime.InteropServices.Marshal]::PtrToStringAuto([Runtime.InteropServices.Marshal]::SecureStringToBSTR($s))
}

$coord = '0x5CE8D5A2BC84beb22a398CCA51996F7930313D61'
$keyHash = '0x1770bdc7eec7771f7ba4ffd640f34260d7f095b79c92d34a5b2551d6f6cfd2be'
$subId = (Get-Content vrf-sub-id.txt).Trim()

$jobs = @(
  @{ addr = $dep.usdg;        id = 'src/demo/MockUSDG.sol:MockUSDG';           args = '' },
  @{ addr = $dep.randomness;  id = 'src/VRFRandomness.sol:VRFRandomness';      args = (& $cast abi-encode 'f(address,bytes32,uint256,bool)' $coord $keyHash $subId true) },
  @{ addr = $dep.factory;     id = 'src/ConsorcioFactory.sol:ConsorcioFactory'; args = (& $cast abi-encode 'f(address,address)' $dep.usdg $dep.randomness) },
  @{ addr = $dep.sampleGroup; id = 'src/ConsorcioGroup.sol:ConsorcioGroup';     args = (Get-Content group-args.txt).Trim() }
)

$failed = 0
foreach ($j in $jobs) {
  Write-Host ''
  Write-Host "=== $($j.id) at $($j.addr)" -ForegroundColor Green
  $a = @('verify-contract', $j.addr, $j.id, '--chain', '421614', '--watch')
  if ($j.args) { $a += @('--constructor-args', $j.args) }
  & $forge @a
  if ($LASTEXITCODE -ne 0) { $failed++ }
}
Write-Host ''
if ($failed) { Write-Host "$failed contract(s) failed. Tell Claude." -ForegroundColor Yellow }
else { Write-Host 'All verified. Tell Claude "check".' -ForegroundColor Green }
