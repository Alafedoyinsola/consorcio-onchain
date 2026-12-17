# Guided Arbitrum Sepolia deployment. Everything secret is typed by you into this terminal:
# Foundry stores the key encrypted in its keystore and asks for the password when signing.
$ErrorActionPreference = 'Stop'
Set-Location $PSScriptRoot
$bin  = Join-Path $env:USERPROFILE '.foundry\bin'
$cast = Join-Path $bin 'cast.exe'
$forge = Join-Path $bin 'forge.exe'
$account = 'deployer'

Write-Host ''
Write-Host '=== Consorcio Onchain: deploy to Arbitrum Sepolia ===' -ForegroundColor Green
Write-Host 'Use a wallet made only for testnets.'
Write-Host ''

# 1) Keystore
$keystore = Join-Path $env:USERPROFILE ".foundry\keystores\$account"
if (-not (Test-Path $keystore)) {
    Write-Host "Step 1: import your TESTNET wallet key into Foundry's encrypted keystore as '$account'." -ForegroundColor Yellow
    Write-Host 'Paste the private key when asked (input is hidden), then choose a password.'
    & $cast wallet import $account --interactive
    if ($LASTEXITCODE -ne 0) { throw 'Keystore import failed.' }
} else {
    Write-Host "Step 1: keystore '$account' already exists. Skipping import." -ForegroundColor Yellow
}
$addr = & $cast wallet address --account $account
if ($LASTEXITCODE -ne 0) { throw 'Could not unlock the keystore.' }
$balWei = & $cast balance $addr --rpc-url https://sepolia-rollup.arbitrum.io/rpc
$bal = & $cast from-wei $balWei
Write-Host "Deployer: $addr  balance: $bal ETH (Arbitrum Sepolia)"
if ([decimal]$bal -lt 0.001) {
    Write-Host 'Balance looks too low. Get test ETH at https://faucets.chain.link/arbitrum-sepolia and run this again.' -ForegroundColor Red
    return
}

# 2) VRF subscription
Write-Host ''
Write-Host 'Step 2: at https://vrf.chain.link (network: Arbitrum Sepolia) create a subscription and fund it with ~0.05 test ETH.' -ForegroundColor Yellow
$sub = Read-Host 'Paste the subscription ID'
$sub = $sub.Trim()
if ($sub -notmatch '^\d+$') { throw 'The subscription ID should be a number.' }
$env:VRF_SUB_ID = $sub

# 3) Deploy
Write-Host ''
Write-Host 'Step 3: deploying (Foundry will ask for your keystore password)...' -ForegroundColor Yellow
& $forge script script/Sepolia.s.sol:DeploySepolia --rpc-url arbitrum_sepolia --account $account --sender $addr --broadcast
if ($LASTEXITCODE -ne 0) { throw 'Deployment failed. Nothing more to do; fix the error above and run again.' }

# 4) App config
Push-Location ..\web
npm run sepolia:finish
Pop-Location

$dep = Get-Content ..\web\public\deployment.sepolia.json | ConvertFrom-Json
Write-Host ''
Write-Host '=== Deployed ===' -ForegroundColor Green
Write-Host "Factory:      https://sepolia.arbiscan.io/address/$($dep.factory)"
Write-Host "Sample group: https://sepolia.arbiscan.io/address/$($dep.sampleGroup)"
Write-Host ''
Write-Host 'LAST STEP: at vrf.chain.link, open your subscription and add this consumer:' -ForegroundColor Yellow
Write-Host "  $($dep.randomness)" -ForegroundColor Cyan
Write-Host 'Draws fail until it is added. Then run the app from consorcio/web with:  npm run dev:sepolia'
