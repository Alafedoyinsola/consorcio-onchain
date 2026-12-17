// Throwaway Arbitrum Sepolia test wallets for filling demo groups.
// Keys are generated here and kept in contracts/.testers.json (gitignored). Testnet only.
//
//   node scripts/testers.mjs addresses        create wallets if needed, print addresses
//   node scripts/testers.mjs join [n]         first n wallets (default 3) get test USDG and join the sample group
//   node scripts/testers.mjs pay              every tester that owes this period pays it
//   node scripts/testers.mjs assembly         hold the assembly (when the period has ended)
//   node scripts/testers.mjs status           print group status
import { existsSync, readFileSync, writeFileSync } from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { createPublicClient, createWalletClient, http, parseUnits, maxUint256, formatEther } from 'viem';
import { privateKeyToAccount, generatePrivateKey } from 'viem/accounts';
import { arbitrumSepolia } from 'viem/chains';

const web = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const store = path.resolve(web, '..', 'contracts', '.testers.json');
const dep = JSON.parse(readFileSync(path.join(web, 'public', 'deployment.sepolia.json'), 'utf8'));
const abi = JSON.parse(readFileSync(path.join(web, 'src', 'abi.json'), 'utf8'));
const transport = http(dep.rpc);
const pub = createPublicClient({ chain: arbitrumSepolia, transport });

function wallets(count = 4) {
  let keys = existsSync(store) ? JSON.parse(readFileSync(store, 'utf8')) : [];
  while (keys.length < count) keys.push(generatePrivateKey());
  writeFileSync(store, JSON.stringify(keys, null, 2));
  return keys.map((k) => privateKeyToAccount(k));
}

async function send(account, address, a, functionName, args = []) {
  const w = createWalletClient({ account, chain: arbitrumSepolia, transport });
  const hash = await w.writeContract({ address, abi: a, functionName, args });
  const r = await pub.waitForTransactionReceipt({ hash });
  if (r.status !== 'success') throw new Error(`${functionName} reverted: ${hash}`);
  return hash;
}

const g = dep.sampleGroup;
const read = (fn, args = []) => pub.readContract({ address: g, abi: abi.group, functionName: fn, args });
const [cmd = 'addresses', arg] = process.argv.slice(2);
const accts = wallets();

if (cmd === 'addresses') {
  for (const a of accts) {
    const bal = await pub.getBalance({ address: a.address });
    console.log(a.address, formatEther(bal), 'ETH');
  }
} else if (cmd === 'join') {
  const n = Number(arg ?? 3);
  const members = (await read('getMembers')).map((m) => m.toLowerCase());
  for (const a of accts.slice(0, n)) {
    if (members.includes(a.address.toLowerCase())) { console.log(a.address, 'already a member'); continue; }
    await send(a, dep.usdg, abi.usdg, 'faucet', [a.address, parseUnits('10000', 6)]);
    await send(a, dep.usdg, abi.usdg, 'approve', [g, maxUint256]);
    const h = await send(a, g, abi.group, 'join');
    console.log(a.address, 'joined', `${dep.explorer}/tx/${h}`);
  }
} else if (cmd === 'pay') {
  const cp = await read('currentPeriod');
  for (const a of accts) {
    const m = await read('members', [a.address]);
    if (!m[0] || m[1] || m[4] === 0 || (await read('paidFor', [cp, a.address]))) continue;
    const h = await send(a, g, abi.group, 'pay', [1]);
    console.log(a.address, 'paid period', Number(cp) + 1, `${dep.explorer}/tx/${h}`);
  }
} else if (cmd === 'assembly') {
  const h = await send(accts[0], g, abi.group, 'holdAssembly');
  console.log('assembly held', `${dep.explorer}/tx/${h}`, 'request', await read('pendingRequestId'));
} else if (cmd === 'status') {
  const STATUS = ['Forming', 'Active', 'AwaitingDraw', 'Ended', 'Closed'];
  const members = await read('getMembers');
  console.log('status', STATUS[await read('status')], 'period', Number(await read('currentPeriod')) + 1,
    'members', members.length, 'contemplated', await read('contemplatedCount'));
  for (const m of members) {
    const x = await read('members', [m]);
    console.log(' ', m, ['-', 'DRAW', 'BID'][x[2]], 'remaining', x[4]);
  }
}
