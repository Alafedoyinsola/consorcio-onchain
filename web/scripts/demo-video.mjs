// Records the pitch demo on the LIVE site (Arbitrum Sepolia, real Chainlink VRF draw).
// A throwaway "presenter" wallet stands in for MetaMask (injected EIP-1193 provider); two tester
// wallets join from here so the group fills. Idle waits are cut afterwards with ffmpeg.
//
//   node scripts/demo-video.mjs [siteUrl]
// Output: ../demo/consorcio-demo.mp4 (+ raw .webm)
import { existsSync, mkdirSync, readFileSync, writeFileSync, readdirSync, renameSync } from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { execFileSync } from 'node:child_process';
import { chromium } from 'playwright-core';
import { createPublicClient, createWalletClient, http, parseEther, parseUnits, maxUint256, formatEther } from 'viem';
import { privateKeyToAccount, generatePrivateKey } from 'viem/accounts';
import { arbitrumSepolia } from 'viem/chains';

const web = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const outDir = path.resolve(web, '..', 'demo');
const SITE = process.argv[2] ?? 'https://consorcio-onchain.vercel.app';
const dep = JSON.parse(readFileSync(path.join(web, 'public', 'deployment.sepolia.json'), 'utf8'));
const abi = JSON.parse(readFileSync(path.join(web, 'src', 'abi.json'), 'utf8'));
const store = path.resolve(web, '..', 'contracts', '.testers.json');
const transport = http(dep.rpc);
const pub = createPublicClient({ chain: arbitrumSepolia, transport });

// ---------------------------------------------------------------- wallets
const keys = JSON.parse(readFileSync(store, 'utf8'));
while (keys.length < 5) keys.push(generatePrivateKey());
writeFileSync(store, JSON.stringify(keys, null, 2));
const [t0, t1, dealer, spare, presenter] = keys.map((k) => privateKeyToAccount(k));
const wc = (account) => createWalletClient({ account, chain: arbitrumSepolia, transport });

async function tx(account, address, a, functionName, args = []) {
  const hash = await wc(account).writeContract({ address, abi: a, functionName, args });
  const r = await pub.waitForTransactionReceipt({ hash });
  if (r.status !== 'success') throw new Error(`${functionName} reverted ${hash}`);
  return hash;
}

if ((await pub.getBalance({ address: presenter.address })) < parseEther('0.0002')) {
  console.log('funding presenter', presenter.address, 'from spare tester');
  const hash = await wc(spare).sendTransaction({ to: presenter.address, value: parseEther('0.0004') });
  await pub.waitForTransactionReceipt({ hash });
}
console.log('presenter', presenter.address, formatEther(await pub.getBalance({ address: presenter.address })), 'ETH');

// ---------------------------------------------------------------- browser
mkdirSync(outDir, { recursive: true });
const rawDir = path.join(outDir, 'raw');
mkdirSync(rawDir, { recursive: true });
const W = 1440, H = 900;
const browser = await chromium.launch({ channel: 'chrome', headless: true });
const ctx = await browser.newContext({ viewport: { width: W, height: H }, deviceScaleFactor: 1, recordVideo: { dir: rawDir, size: { width: W, height: H } }, locale: 'pt-BR' });
const startedAt = Date.now();
const now = () => (Date.now() - startedAt) / 1000;
const cuts = []; // [from, to] seconds to drop

await ctx.exposeBinding('__demoSend', async (_src, t) => {
  const hash = await wc(presenter).sendTransaction({
    to: t.to, data: t.data, value: t.value ? BigInt(t.value) : 0n, ...(t.gas ? { gas: BigInt(t.gas) } : {}),
  });
  return hash;
});
await ctx.addInitScript(({ addr, rpc }) => {
  const listeners = {};
  window.ethereum = {
    isMetaMask: true,
    on: (e, f) => ((listeners[e] ??= []).push(f)),
    removeListener: () => {},
    request: async ({ method, params }) => {
      if (method === 'eth_requestAccounts') { window.__demoConnected = true; return [addr]; }
      if (method === 'eth_accounts') return window.__demoConnected ? [addr] : [];
      if (method === 'eth_chainId') return '0x66eee';
      if (method === 'wallet_switchEthereumChain' || method === 'wallet_addEthereumChain') return null;
      if (method === 'eth_sendTransaction') return window.__demoSend(params[0]);
      const r = await fetch(rpc, { method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify({ jsonrpc: '2.0', id: 1, method, params: params ?? [] }) }).then((x) => x.json());
      if (r.error) throw Object.assign(new Error(r.error.message), { code: r.error.code, data: r.error.data });
      return r.result;
    },
  };
}, { addr: presenter.address, rpc: dep.rpc });

const page = await ctx.newPage();
page.on('dialog', (d) => d.accept(dealer.address));

// ---------------------------------------------------------------- overlay helpers
const OVERLAY_CSS = `
#demo-cap{position:fixed;left:50%;bottom:28px;transform:translateX(-50%);max-width:1100px;z-index:99999;
  background:rgba(17,24,39,.92);color:#fff;font:600 22px/1.35 system-ui,Segoe UI,sans-serif;padding:14px 22px;border-radius:12px;
  box-shadow:0 8px 30px rgba(0,0,0,.25);text-align:center;transition:opacity .3s}
#demo-cap small{display:block;font-weight:400;font-size:16px;opacity:.8;margin-top:4px}
#demo-card{position:fixed;inset:0;z-index:100000;display:flex;flex-direction:column;align-items:center;justify-content:center;
  background:#0b3d2e;color:#fff;font-family:system-ui,Segoe UI,sans-serif;text-align:center;gap:18px}
#demo-card h1{font-size:64px;margin:0} #demo-card p{font-size:26px;margin:0;opacity:.9;max-width:1000px}
#demo-card .links{font-size:22px;line-height:1.8;opacity:.95}
.demo-hl{outline:4px solid #f5b301 !important;outline-offset:3px;border-radius:8px;transition:outline .2s}`;
async function css() { await page.addStyleTag({ content: OVERLAY_CSS }).catch(() => {}); }
async function caption(text, sub = '') {
  await page.evaluate(([t, s]) => {
    let c = document.getElementById('demo-cap');
    if (!c) { c = document.createElement('div'); c.id = 'demo-cap'; document.body.appendChild(c); }
    c.innerHTML = t + (s ? `<small>${s}</small>` : '');
  }, [text, sub]);
}
async function card(html, secs) {
  await page.evaluate((h) => { const d = document.createElement('div'); d.id = 'demo-card'; d.innerHTML = h; document.body.appendChild(d); }, html);
  await page.waitForTimeout(secs * 1000);
  await page.evaluate(() => document.getElementById('demo-card')?.remove());
}
async function highlight(sel) {
  await page.locator(sel).first().scrollIntoViewIfNeeded();
  await page.evaluate((s) => document.querySelector(s)?.classList.add('demo-hl'), sel);
  await page.waitForTimeout(900);
}
async function click(sel) { await page.waitForSelector(sel, { timeout: 60000 }); await highlight(sel); await page.click(sel); }
async function toast(re, timeout = 120000) {
  await page.waitForFunction((r) => { const t = document.getElementById('toast'); return t && t.className.includes('show') && new RegExp(r).test(t.textContent); }, re, { timeout });
}
/// Wait for a condition; if it takes long, cut the idle middle from the final video.
async function waitCut(fn, arg, timeout = 300000, keep = 2) {
  const a = now();
  await page.waitForFunction(fn, arg, { timeout, polling: 500 });
  const b = now();
  if (b - a > keep * 2 + 1) cuts.push([a + keep, b - keep]);
}
const text = (s) => page.evaluate((x) => document.body.innerText.includes(x), s);

// ---------------------------------------------------------------- scenes
await page.goto(SITE, { waitUntil: 'networkidle' });
await page.waitForSelector('.group-list button');
await css();
await card(`<h1>Consórcio Onchain</h1><p>Brazil's consórcio, rebuilt on Arbitrum: draws nobody can rig, escrowed bids and a fund anyone can audit, in USDG.</p><p style="font-size:20px;opacity:.7">Live demo · Arbitrum Sepolia · Chainlink VRF v2.5</p>`, 5);

await caption('A consórcio: members pay a monthly installment into a common fund.', 'Every month an assembly gives the full credit to one member by random draw, and another by highest bid.');
await page.waitForTimeout(6000);
await caption('This group is live on Arbitrum Sepolia: 4 members, month 2 of 4.', 'Its month-1 winner was drawn by Chainlink VRF. Every step is in the onchain history on the right.');
await highlight('.feed');
await page.waitForTimeout(6000);

await caption('Let\'s run a new group from scratch.', 'Connect a wallet and grab test USDG.');
await click('#connect');
await page.waitForSelector('#faucet');
await click('#faucet');
await toast('Recebeu');

await caption('Anyone can open a group and become its administrator.', '3 quotas · 100 USDG per month + 12% admin fee + 2% reserve · 60-second "months" for the demo');
const form = page.locator('#create');
await form.scrollIntoViewIfNeeded();
await highlight('#create');
for (const [n, v] of [['name', 'Celular - Grupo Demo'], ['n', '3'], ['inst', '100'], ['adm', '12'], ['res', '2'], ['period', '60']]) {
  await form.locator(`input[name="${n}"]`).fill('');
  await form.locator(`input[name="${n}"]`).pressSequentially(v, { delay: 40 });
}
await page.waitForTimeout(800);
await click('#create button[type="submit"]');
await toast('Grupo criado');
await page.waitForFunction(() => document.querySelector('#detail h2')?.textContent.includes('Celular'));
const group = (await pub.readContract({ address: dep.factory, abi: abi.factory, functionName: 'allGroups' })).at(-1);
console.log('demo group', group);

await caption('Buy a quota by paying the first installment.', 'USDG goes straight into the contract: fund, admin fee and reserve are tracked separately.');
await click('#join');
await toast('Cota comprada');
await page.waitForTimeout(1500);

await caption('Two more members join… the group is full and month 1 starts.', 'Each one is a real transaction on Arbitrum Sepolia.');
const joinStart = now();
for (const t of [t0, t1]) {
  await tx(t, dep.usdg, abi.usdg, 'approve', [group, maxUint256]);
  await tx(t, group, abi.group, 'join');
}
if (now() - joinStart > 6) cuts.push([joinStart + 2, now() - 1]);
await waitCut(() => document.body.innerText.includes('Grupo completo'), null, 60000);
await page.waitForTimeout(2500);

await caption('Want the credit sooner? Offer a bid: prepay future installments.', 'The bid sits in escrow in the contract and comes back automatically if it does not win.');
await page.waitForSelector('#bidk');
await page.fill('#bidk', '2');
await click('#bid');
await toast('Lance de 2');
await page.waitForTimeout(2500);

await caption('Month 1 ends. Anyone can call the assembly: no back office, no closed-door draw.');
await waitCut(() => { const b = document.getElementById('assembly'); return b && !b.disabled; }, null, 180000);
await click('#assembly');
await toast('Assembleia realizada');
await caption('The contract asks Chainlink VRF for a verifiable random number…', 'Status: waiting for Chainlink. The answer arrives as an onchain callback.');
await page.waitForTimeout(3000);
await waitCut(() => document.body.innerText.includes('contemplado por'), null, 600000);
await caption('Chainlink answered: a member is contemplated by draw.', 'The losing bid was refunded to the bidder automatically. All of it verifiable on Arbiscan.');
await highlight('.feed');
await page.waitForTimeout(7000);

await caption('The administrator releases the credit straight to the seller,', 'e.g. a phone shop or car dealer, after registering the guarantee, as in a regulated consórcio.');
await page.waitForSelector('[data-release]');
await click('[data-release]');
await toast('Carta liberada');
await page.waitForTimeout(3000);
await highlight('.feed');
await page.waitForTimeout(4000);

await page.evaluate(() => document.getElementById('demo-cap')?.remove());
await card(`<h1>Consórcio Onchain</h1>
  <p>Transparent draws (Chainlink VRF) · escrowed bids · auditable fund · USDG on Arbitrum</p>
  <div class="links">App: consorcio-onchain.vercel.app<br>Code: github.com/Alafedoyinsola/consorcio-onchain<br>Contracts verified on Arbiscan (Arbitrum Sepolia)</div>`, 6);

const total = now();
await ctx.close();
await browser.close();

// ---------------------------------------------------------------- edit
const raw = readdirSync(rawDir).filter((f) => f.endsWith('.webm')).map((f) => path.join(rawDir, f)).at(-1);
const rawOut = path.join(outDir, 'consorcio-demo-raw.webm');
renameSync(raw, rawOut);
const mp4 = path.join(outDir, 'consorcio-demo.mp4');
const drop = cuts.map(([a, b]) => `between(t,${a.toFixed(2)},${b.toFixed(2)})`).join('+') || '0';
execFileSync('ffmpeg', ['-y', '-i', rawOut,
  '-vf', `select='not(${drop})',setpts=N/FRAME_RATE/TB,fps=30`,
  '-an', '-c:v', 'libx264', '-preset', 'medium', '-crf', '20', '-pix_fmt', 'yuv420p', '-movflags', '+faststart', mp4], { stdio: 'inherit' });
writeFileSync(path.join(outDir, 'cuts.json'), JSON.stringify({ total, cuts, group }, null, 2));
console.log('raw', total.toFixed(1), 's; cut', cuts.map(([a, b]) => (b - a).toFixed(1)).join(', '), 's ->', mp4);
