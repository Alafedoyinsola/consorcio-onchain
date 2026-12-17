# Creates a Chainlink VRF v2.5 subscription on Arbitrum Sepolia and funds it with 0.05 test ETH,
# signed by the 'deployer' keystore (asks for its password twice: create, then fund).
$ErrorActionPreference = 'Stop'
$cast = Join-Path $env:USERPROFILE '.foundry\bin\cast.exe'
$rpc = 'https://sepolia-rollup.arbitrum.io/rpc'
$coordinator = '0x5CE8D5A2BC84beb22a398CCA51996F7930313D61'
$amount = '0.05ether'

Write-Host ''
Write-Host '=== Create VRF subscription on Arbitrum Sepolia ===' -ForegroundColor Green
Write-Host "Coordinator $coordinator, funding $amount (test ETH). Enter your keystore password when asked."

$receipt = & $cast send $coordinator 'createSubscription()' --account deployer --rpc-url $rpc --json | ConvertFrom-Json
if ($receipt.status -ne '0x1') { throw 'createSubscription failed.' }
$topic = & $cast keccak 'SubscriptionCreated(uint256,address)'
$log = $receipt.logs | Where-Object { $_.topics[0] -eq $topic } | Select-Object -First 1
$subId = & $cast to-dec $log.topics[1]
Write-Host "Created. tx https://sepolia.arbiscan.io/tx/$($receipt.transactionHash)"

$fund = & $cast send $coordinator 'fundSubscriptionWithNative(uint256)' $subId --value $amount --account deployer --rpc-url $rpc --json | ConvertFrom-Json
if ($fund.status -ne '0x1') { throw 'Funding failed.' }
Write-Host "Funded.  tx https://sepolia.arbiscan.io/tx/$($fund.transactionHash)"

Write-Host ''
Write-Host 'SUBSCRIPTION ID (paste this into the deploy tab):' -ForegroundColor Yellow
Write-Host $subId -ForegroundColor Cyan
Set-Content -Path (Join-Path $PSScriptRoot 'vrf-sub-id.txt') -Value $subId -Encoding ascii
