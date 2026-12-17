# Consórcio Onchain

**Brazil's consórcio, rebuilt on Arbitrum: transparent draws, bids that can't be rigged, and a fund anyone can audit, settled in USDG.**

Built for the Arbitrum Open House São Paulo buildathon (Feb 8–28, 2027).

## Live on Arbitrum Sepolia

**Code: https://github.com/Alafedoyinsola/consorcio-onchain**

**Demo video (2:24, with English voice-over): [demo/consorcio-demo.mp4](demo/consorcio-demo.mp4)**, recorded on the live site: create a group, buy
a quota, bid, hold the assembly, Chainlink VRF draws the winner, the losing bid is refunded, the credit goes to the seller.
Re-record with `node scripts/demo-video.mjs` from `web/`.

**App: https://consorcio-onchain.vercel.app** (connect MetaMask on Arbitrum Sepolia; **+ 5.000 USDG de teste** gives
test dollars).

Deployed Dec 17, 2026 (chain 421614), with draws from **Chainlink VRF v2.5**.

| Contract | Address |
|---|---|
| ConsorcioFactory | [`0xfE00C541DD9F85c20beB29f44753Ec559a39FeE2`](https://sepolia.arbiscan.io/address/0xfE00C541DD9F85c20beB29f44753Ec559a39FeE2) |
| Sample group "Moto 0km - Grupo 001" | [`0x53f2A3270f181156A3C74FB7a292Fdffb2836f67`](https://sepolia.arbiscan.io/address/0x53f2A3270f181156A3C74FB7a292Fdffb2836f67) |
| VRFRandomness (Chainlink router) | [`0x6C94179aaf4e5E0F6377a9af1EEa46Ab69201d3d`](https://sepolia.arbiscan.io/address/0x6C94179aaf4e5E0F6377a9af1EEa46Ab69201d3d) |
| MockUSDG (test dollars, open faucet) | [`0x88693815E7433aFFa2b52b41eF702264C00a0957`](https://sepolia.arbiscan.io/address/0x88693815E7433aFFa2b52b41eF702264C00a0957) |
| Chainlink VRF v2.5 coordinator | [`0x5CE8D5A2BC84beb22a398CCA51996F7930313D61`](https://sepolia.arbiscan.io/address/0x5CE8D5A2BC84beb22a398CCA51996F7930313D61) |

All four contracts are **source-verified** on Arbiscan (open an address, then the *Contract* tab) and as exact matches
on Sourcify. `contracts/verify-arbiscan.ps1` re-runs the verification.

The sample group has 4 quotas, a 500 USDG fund portion per installment (570 USDG with 12% administration fee and 2%
reserve), a 2,000 USDG credit letter, and 5-minute "months".

**First real draw, end to end:**

| Step | Transaction |
|---|---|
| 4th member joins, group starts | [`0x003e60b5…`](https://sepolia.arbiscan.io/tx/0x003e60b5b1aa47706507682f4ac36aead54223a5c6c2aed37b085ebc0b48a03b) |
| Month 1 assembly requests randomness from Chainlink | [`0x3ca81083…`](https://sepolia.arbiscan.io/tx/0x3ca8108328de59f18b5cddd1da6148dc818e715aba143ff89adc24c14bee4c11) |
| Chainlink's node answers; one member is contemplated by draw | [`0x75e1b52c…`](https://sepolia.arbiscan.io/tx/0x75e1b52c70fb7803cccf35bc917d253b9f3909fd5ea3c36b627c7d027ec1fd92) |

The answer arrived within seconds of the assembly. `VRFRandomness` only accepts callbacks from the coordinator, and
its `Forwarded` event shows the group applied the result.

## Why

A *consórcio* is how millions of Brazilians buy cars, motorcycles and homes without paying interest. A group of people
each pay a monthly installment into a common fund. Every month an assembly (*assembleia*) hands one member the full
credit by **random draw** (*sorteio*), and another by **highest bid** (*lance*, prepaying future installments). Everyone
keeps paying until the end, so everyone gets their credit eventually.

It is a large, regulated market (Banco Central do Brasil, Lei 11.795/2008): 13.9 million active participants and
R$ 454 billion in credits sold in the first nine months of 2026, per ABAC (see [Pitch](#pitch-in-one-line)). But members have to trust the administrator
with three things they can't see:

1. **The draw.** Results come from the administrator's systems or an offline lottery reading.
2. **The fund.** Members can't see in real time how much money is pooled, how much the reserve holds, or where fees go.
3. **Exits.** Members who drop out wait until the group ends for a refund that is hard to verify.

Consórcio Onchain puts all three in a smart contract. The draw uses verifiable randomness, bids are sealed in escrow and
refunded automatically when they lose, and every dollar (USDG) in the group is visible onchain.

A GitHub search in Dec 2026 found no onchain consórcio code among public Open House repos or Arbitrum/Robinhood Chain
projects (only one 2025 pitch repo with no contracts).

## How it works

| Real consórcio | Here |
|---|---|
| Cota (quota) | `join()`: buy a seat and pay the 1st installment |
| Parcela (installment) | `pay(n)`: fund portion + taxa de administração + fundo de reserva |
| Assembleia (assembly) | `holdAssembly()`: anyone can call it once the month ends |
| Sorteio (draw) | Async randomness callback (Chainlink VRF v2.5 adapter included) |
| Lance (bid) | `placeBid(k)`: prepay k installments into escrow; the highest bid wins if the fund can pay a 2nd credit; ties are broken by the same random word |
| Carta de crédito (credit letter) | Credit held in the contract. The administrator releases it straight to the seller (e.g. a car dealer) once the guarantee is registered; a fully paid member can withdraw it alone |
| Fundo de reserva (reserve fund) | Covers contemplated members who miss a month; they then owe the reserve (`payArrears`) |
| Inadimplência (default) | A non-contemplated member is excluded after `maxMissed`+1 consecutive misses |
| Encerramento (closing) | `close()`: refunds members never contemplated, then excluded members (minus the exit penalty), then splits what is left |

Invariant, fuzz-tested: contract USDG balance == fund + reserve + bid escrow + unreleased credits + claimable refunds.

## Repo

```
contracts/   Foundry project
  src/ConsorcioGroup.sol     one group: payments, bids, assemblies, credit, closing
  src/ConsorcioFactory.sol   creates groups; the creator is the administrator
  src/VRFRandomness.sol      Chainlink VRF v2.5 router (fork-tested against the Arbitrum Sepolia coordinator)
  src/demo/                  MockUSDG (faucet) + DemoRandomness (NOT secure, local demo only)
  script/Deploy.s.sol        local demo deployment
  script/Sepolia.s.sol       Arbitrum Sepolia deployment (VRF router + factory + sample group)
  script/Setup.s.sol         post-deploy: add VRF consumer + fund tester wallets, in one signature
  deploy-sepolia.ps1         guided Sepolia deploy (keystore import, balance check, deploy, app config)
  create-vrf-sub.ps1         create + fund a VRF subscription from the terminal (no website or MetaMask)
  setup-sepolia.ps1          runs Setup.s.sol with the deployed addresses
  verify-arbiscan.ps1        verifies all four contracts on Arbiscan + Sourcify (asks for an Etherscan API key)
  test/                      19 tests incl. a fuzzed money-conservation invariant, plus an opt-in fork test
web/         Vite + viem app, Portuguese UI
  scripts/deploy-local.mjs   deploys to anvil, exports ABIs, seeds a 6-quota group with 5 members
  scripts/sepolia-finish.mjs exports ABIs and records the deployment block after a Sepolia deploy
  scripts/testers.mjs        throwaway Sepolia wallets that join, pay and hold assemblies
  public/deployment*.json    addresses the app reads (local / Sepolia)
```

## Run the demo locally

Requirements: Foundry, Node 20+.

```powershell
anvil
```

In a second terminal:

```powershell
cd consorcio/contracts; npm install; forge test
```

```powershell
cd consorcio/web; npm install; npm run deploy:local; npm run dev
```

Open http://127.0.0.1:5173. The account picker switches between anvil's public test accounts: *Administradora*,
*Membro 1–5* (already in the sample group) and *Visitante A/B*.

**2-minute demo script**

1. Switch to *Visitante A* → **Comprar cota**. The group fills up and starts.
2. **Oferecer lance** (2 installments).
3. **Avançar 1 período** → **Realizar assembleia** → **Sortear**. One member wins the draw; the bid is refunded
   because the fund can only pay one credit this month (see *Histórico onchain*).
4. **Todos os membros pagam** → advance → assembly → draw again.
5. Switch to *Administradora* → **Liberar ao vendedor** sends a credit straight to a dealer's address.

The sample group uses 120-second "months" (`PERIOD_SECONDS`), so a whole consórcio fits in a pitch.

## Deploying to Arbitrum Sepolia (Chainlink VRF)

`script/Sepolia.s.sol` deploys MockUSDG (test dollars with a faucet), `VRFRandomness` wired to the Arbitrum Sepolia
VRF v2.5 coordinator, the factory, and a 4-quota sample group with 5-minute "months". Any group the factory creates can
request a draw. The live deploy used 7.3M gas (≈0.00015 test ETH).

Every step below signs with Foundry's encrypted keystore in the terminal, so neither the VRF website nor MetaMask is
needed to deploy.

> On Windows, `forge` may resolve to another tool with the same name (for example Atlassian Forge). The commands below
> call Foundry by its full path.

1. **Wallet.** Use a fresh wallet just for testnets. Get Arbitrum Sepolia ETH from https://faucets.chain.link/arbitrum-sepolia.
2. **Keystore.** Import that wallet's key into Foundry's encrypted keystore. You type the key and a password yourself:
   ```powershell
   & "$env:USERPROFILE\.foundry\bin\cast.exe" wallet import deployer --interactive
   ```
3. **VRF subscription** (from `contracts/`). Creates a subscription and funds it with 0.05 test ETH; the ID is saved
   to `vrf-sub-id.txt`:
   ```powershell
   powershell -ExecutionPolicy Bypass -File .\create-vrf-sub.ps1
   ```
   (Or use https://vrf.chain.link: switch to Arbitrum Sepolia, *Create subscription*, *Fund* with native ETH.)
4. **Deploy** (from `contracts/`). Shows your balance, asks for the subscription ID, deploys, and writes
   `web/public/deployment.sepolia.json` with the deployment block:
   ```powershell
   powershell -ExecutionPolicy Bypass -File .\deploy-sepolia.ps1
   ```
5. **Add consumer + fund test wallets** (from `contracts/`). One signature adds `VRFRandomness` as a consumer of the
   subscription and sends 0.001 test ETH to each of 4 throwaway tester wallets. Draws revert until the consumer is added:
   ```powershell
   powershell -ExecutionPolicy Bypass -File .\setup-sepolia.ps1
   ```
6. **App** (from `web/`):
   ```powershell
   npm run dev:sepolia
   ```
   Connect MetaMask; the app adds/switches to Arbitrum Sepolia. Use **+ 5.000 USDG de teste** to get test dollars.
   `npm run build:sepolia` produces a static `dist/` you can host anywhere; `.\deploy-vercel.ps1` publishes it to
   Vercel (`vercel.json` holds the build settings). If MetaMask transactions never reach the
   network, set its Arbitrum Sepolia RPC URL to `https://sepolia-rollup.arbitrum.io/rpc` (chain ID 421614).

### Filling a group with test wallets

`web/scripts/testers.mjs` drives throwaway wallets so a group can run without four real people. Keys are generated
locally into `contracts/.testers.json` (gitignored, testnet only). From `web/`:

```powershell
node scripts/testers.mjs addresses   # create the wallets if needed, show addresses and ETH balances
node scripts/testers.mjs join 3      # first 3 wallets claim test USDG and join the sample group
node scripts/testers.mjs pay         # every tester that owes this month pays
node scripts/testers.mjs assembly    # hold the assembly once the month has ended
node scripts/testers.mjs status      # group status and who was contemplated
```

With 5-minute months, one `pay` + `assembly` cycle every 5 minutes runs the whole 4-month group in about 20 minutes.

On Sepolia the draw happens automatically when Chainlink answers, usually within a minute of **Realizar assembleia**.
If an answer never arrives, anyone can press **Pedir sorteio de novo** after an hour (`retryDraw`).

**What was verified before shipping:** a fork test against the live Arbitrum Sepolia coordinator
(`RUN_FORK=true forge test --match-contract VRFForkTest`) creates a real subscription, adds the adapter as consumer
and has the coordinator accept the request. A full rehearsal on a fork deployed with this script, requested a
draw from the real coordinator, delivered the random word with the 2M callback gas limit (the draw used ~136k gas),
and recovered a stuck draw with `retryDraw`. The live deployment then closed the last gap: Chainlink's node answered a
real request on Arbitrum Sepolia (see [Live on Arbitrum Sepolia](#live-on-arbitrum-sepolia)).

## Honest limits (MVP)

- **Unaudited.** Do not use with real money.
- **Randomness:** the local demo source is predictable; Sepolia uses Chainlink VRF v2.5.
- **Guarantees stay offchain:** like a real consórcio, the administrator releases the credit after registering a
  guarantee (alienação fiduciária of the car or home). The contract enforces *who* can release, not the lien itself.
- **Regulation:** running a consórcio for the public in Brazil requires Banco Central authorization. The realistic path
  is software for licensed administradoras, or a pilot with one, not a permissionless product.
- Groups are capped at 100 members (assemblies loop over members).

## Roadmap (milestones for the grant)

1. **Technical:** ~~Chainlink VRF live on Arbitrum Sepolia~~ (done, Dec 2026); ~~source verified on Arbiscan~~ (done);
   audit-ready test suite; quota transfer (selling a seat).
2. **Yield:** idle fund and reserve deposited in an ERC-4626 vault, returned to the group.
3. **Pix on-ramp:** pay installments with Pix and settle in USDG (partner with a BRL ramp).
4. **Robinhood Chain:** *consórcio de ações*, where the credit letter buys a basket of stock tokens that stays locked
   as collateral until the member finishes paying, so the guarantee becomes onchain too.
5. **Distribution:** white-label for licensed administradoras and cooperatives (cooperativas de crédito).

## Pitch in one line

> R$ 454 bilhões em cartas de consórcio vendidas em nove meses e 13,9 milhões de participantes, e ninguém consegue
> auditar o sorteio. Nós colocamos o consórcio inteiro onchain.

**Market (ABAC, Jan–Sep 2026):** 13.93 million active participants (+14.2% YoY); R$ 454.13 billion in credits sold
(+23.7%); 4.37 million quotas sold; 1.33 million members contemplated; R$ 97.83 billion in credit paid out. Real estate is
the largest segment by value (R$ 275 billion), light vehicles by participants (5.72 million). Source:
[ABAC, Sistema de Consórcios em setembro 2026](https://blog.abac.org.br/drops-de-mercado/sistema-de-consorcios-em-setembro-2026-dados-economicos).
