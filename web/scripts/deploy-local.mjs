// Deploys the demo stack to a local anvil node, exports ABIs for the web app,
// and seeds the sample group with 5 of its 6 members (one seat left for the live demo).
//
//   anvil                      (in another terminal)
//   npm run deploy:local
import { execFileSync } from 'node:child_process';
import { readFileSync, writeFileSync } from 'node:fs';
import path from 'node:path';
import os from 'node:os';
import { fileURLToPath } from 'node:url';
import { createPublicClient, createWalletClient, http, parseUnits, maxUint256 } from 'viem';
import { privateKeyToAccount } from 'viem/accounts';
import { foundry } from 'viem/chains';
import { ANVIL_KEYS } from '../src/anvil-keys.js';
import { exportAbi } from './export-abi.mjs';

const here = path.dirname(fileURLToPath(import.meta.url));
const web = path.resolve(here, '..');
const contracts = path.resolve(web, '..', 'contracts');
const RPC = process.env.RPC_URL || 'http://127.0.0.1:8545';
const forge =
  process.env.FORGE || path.join(os.homedir(), '.foundry', 'bin', process.platform === 'win32' ? 'forge.exe' : 'forge');

console.log('> forge script Deploy (period =', process.env.PERIOD_SECONDS || '120', 's)');
const out = execFileSync(
  forge,
  ['script', 'script/Deploy.s.sol:Deploy', '--rpc-url', RPC, '--private-key', ANVIL_KEYS[0], '--broadcast'],
  { cwd: contracts, env: { ...process.env, PERIOD_SECONDS: process.env.PERIOD_SECONDS || '120' }, encoding: 'utf8' },
);
const addr = {};
for (const m of out.matchAll(/(USDG|RANDOMNESS|FACTORY|SAMPLE_GROUP)\s+(0x[0-9a-fA-F]{40})/g)) addr[m[1]] = m[2];
if (!addr.FACTORY) {
  console.error(out);
  throw new Error('Could not read deployed addresses');
}

exportAbi();

const deployment = {
  chainId: 31337,
  rpc: RPC,
  mode: 'local',
  usdg: addr.USDG,
  randomness: addr.RANDOMNESS,
  factory: addr.FACTORY,
  sampleGroup: addr.SAMPLE_GROUP,
};
writeFileSync(path.join(web, 'public', 'deployment.json'), JSON.stringify(deployment, null, 2));
console.log(deployment);

// Seed: accounts 1..5 get test USDG and join the sample group.
const abi = JSON.parse(readFileSync(path.join(web, 'src', 'abi.json'), 'utf8'));
const pub = createPublicClient({ chain: foundry, transport: http(RPC) });
for (let i = 1; i < ANVIL_KEYS.length; i++) {
  const account = privateKeyToAccount(ANVIL_KEYS[i]);
  const wallet = createWalletClient({ account, chain: foundry, transport: http(RPC) });
  const send = async (address, a, functionName, args) => {
    const hash = await wallet.writeContract({ address, abi: a, functionName, args });
    await pub.waitForTransactionReceipt({ hash });
  };
  await send(addr.USDG, abi.usdg, 'faucet', [account.address, parseUnits('20000', 6)]);
  if (i <= 5) {
    await send(addr.USDG, abi.usdg, 'approve', [addr.SAMPLE_GROUP, maxUint256]);
    await send(addr.SAMPLE_GROUP, abi.group, 'join', []);
    console.log(`  membro ${i} entrou: ${account.address}`);
  }
}
console.log('Pronto. Run `npm run dev` and open the app.');
