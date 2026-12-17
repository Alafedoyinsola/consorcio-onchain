import {
  createPublicClient,
  createWalletClient,
  createTestClient,
  custom,
  http,
  formatUnits,
  parseUnits,
  maxUint256,
  type Address,
  type Hex,
  type WalletClient,
} from 'viem';
import { privateKeyToAccount } from 'viem/accounts';
import { foundry, arbitrumSepolia } from 'viem/chains';
import abis from './abi.json';

// ------------------------------------------------------------------ setup

type Deployment = {
  chainId: number;
  rpc: string;
  mode: 'local' | 'wallet';
  usdg: Address;
  randomness: Address;
  factory: Address;
  sampleGroup?: Address;
  fromBlock?: number;
  explorer?: string;
};

const DEPLOYMENT_FILE = import.meta.env.VITE_DEPLOYMENT || 'deployment.json';
const dep: Deployment = await fetch(`${import.meta.env.BASE_URL}${DEPLOYMENT_FILE}`).then((r) => r.json());
// Anvil's public test keys: loaded only for the local demo, never in a hosted (wallet-mode) build.
const ANVIL_KEYS: string[] =
  import.meta.env.MODE !== 'sepolia' && dep.mode === 'local' ? (await import('./anvil-keys.js')).ANVIL_KEYS : [];
const ZERO = '0x0000000000000000000000000000000000000000' as Address;
const chain = dep.chainId === foundry.id ? foundry : arbitrumSepolia;
const pub = createPublicClient({ chain, transport: http(dep.rpc) });
const test = dep.mode === 'local' ? createTestClient({ chain: foundry, mode: 'anvil', transport: http(dep.rpc) }) : null;

const ABI = abis as unknown as { group: any; factory: any; usdg: any; randomness: any };
const STATUS = ['Formando grupo', 'Ativo', 'Aguardando sorteio', 'Encerrado (aguardando fechamento)', 'Fechado'];
const LABELS = ['Administradora', 'Membro 1', 'Membro 2', 'Membro 3', 'Membro 4', 'Membro 5', 'Visitante A', 'Visitante B'];

let me: Address = ZERO;
let wallet: WalletClient | undefined;
const connected = () => me !== ZERO;
let selected: Address | undefined = dep.sampleGroup;
let busy = false;
let lastKey = '';
let chainOffset = 0;

function tickCountdown() {
  const now = Math.floor(Date.now() / 1000) + chainOffset;
  document.querySelectorAll<HTMLElement>('[data-end]').forEach((el) => {
    el.textContent = dur(Number(el.dataset.end) - now);
  });
}
setInterval(tickCountdown, 1000);

/// Local: pick one of anvil's test accounts. Wallet: use the browser wallet; `ask` opens its connect prompt.
async function connect(index = 0, ask = false) {
  if (dep.mode === 'local') {
    const account = privateKeyToAccount(ANVIL_KEYS[index] as Hex);
    wallet = createWalletClient({ account, chain, transport: http(dep.rpc) });
    me = account.address;
    return;
  }
  const eth = (window as any).ethereum;
  if (!eth) {
    if (ask) toast('Instale uma carteira (ex.: MetaMask) para participar.', true);
    return;
  }
  const accounts: Address[] = await eth.request({ method: ask ? 'eth_requestAccounts' : 'eth_accounts' });
  if (!accounts.length) {
    me = ZERO;
    wallet = undefined;
    return;
  }
  wallet = createWalletClient({ account: accounts[0], chain, transport: custom(eth) });
  me = accounts[0];
  if (!(connect as any).listening) {
    (connect as any).listening = true;
    eth.on?.('accountsChanged', async () => { await connect(); lastKey = ''; await render(); });
    eth.on?.('chainChanged', () => location.reload());
  }
}

/// Make sure the browser wallet is on the deployment's chain (adds Arbitrum Sepolia if missing).
async function ensureChain() {
  if (dep.mode === 'local' || !wallet) return;
  if ((await wallet.getChainId()) === chain.id) return;
  try {
    await wallet.switchChain({ id: chain.id });
  } catch {
    await wallet.addChain({ chain });
  }
}

// ------------------------------------------------------------------ helpers

const $ = (id: string) => document.getElementById(id)!;
const esc = (s: string) =>
  s.replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' })[c]!);
const short = (a: string) => `${a.slice(0, 6)}…${a.slice(-4)}`;
const usd = (v: bigint) =>
  Number(formatUnits(v, 6)).toLocaleString('pt-BR', { minimumFractionDigits: 2, maximumFractionDigits: 2 });
const who = (a: string) => {
  if (dep.mode !== 'local') return short(a);
  const i = ANVIL_KEYS.findIndex((k: string) => privateKeyToAccount(k as Hex).address.toLowerCase() === a.toLowerCase());
  return i >= 0 ? LABELS[i] : short(a);
};
const dur = (s: number) => {
  if (s <= 0) return 'agora';
  const d = Math.floor(s / 86400), h = Math.floor((s % 86400) / 3600), m = Math.floor((s % 3600) / 60);
  if (d) return `${d}d ${h}h`;
  if (h) return `${h}h ${m}min`;
  return m ? `${m}min ${s % 60}s` : `${s}s`;
};

function toast(msg: string, err = false) {
  const t = $('toast');
  t.textContent = msg;
  t.className = 'show' + (err ? ' err' : '');
  clearTimeout((toast as any).t);
  (toast as any).t = setTimeout(() => (t.className = ''), err ? 6000 : 3000);
}

async function send(address: Address, abi: any, functionName: string, args: unknown[] = [], ok?: string) {
  if (busy) return;
  busy = true;
  try {
    if (!wallet) {
      await connect(0, true);
      if (!wallet) throw new Error('Conecte a carteira primeiro.');
    }
    await ensureChain();
    const hash = await wallet.writeContract({ address, abi, functionName, args, account: wallet.account!, chain });
    const r = await pub.waitForTransactionReceipt({ hash });
    if (r.status !== 'success') throw new Error('Transação revertida');
    if (ok) toast(ok);
  } catch (e: any) {
    const msg = e?.shortMessage || e?.message || String(e);
    toast(msg.split('\n')[0], true);
    throw e;
  } finally {
    busy = false;
    await render();
  }
}

const read = (address: Address, functionName: string, args: unknown[] = []) =>
  pub.readContract({ address, abi: ABI.group, functionName, args }) as Promise<any>;

async function ensureAllowance(group: Address, amount: bigint) {
  const allowance = (await pub.readContract({
    address: dep.usdg, abi: ABI.usdg, functionName: 'allowance', args: [me, group],
  })) as bigint;
  if (allowance < amount) {
    busy = false;
    await send(dep.usdg, ABI.usdg, 'approve', [group, maxUint256]);
  }
}

// ------------------------------------------------------------------ data

async function loadGroup(g: Address) {
  const fields = [
    'name', 'status', 'memberCount', 'installment', 'installmentTotal', 'creditValue', 'currentPeriod',
    'startTime', 'periodDuration', 'fundBalance', 'reserveBalance', 'contemplatedCount', 'administrator',
    'pendingRequestId', 'getMembers', 'adminFeeBps', 'reserveFeeBps', 'bidEscrow', 'creditsOutstanding',
    'drawRequestedAt',
  ] as const;
  const vals = await Promise.all(fields.map((f) => read(g, f)));
  const s = Object.fromEntries(fields.map((f, i) => [f, vals[i]])) as Record<(typeof fields)[number], any>;
  const cp = Number(s.currentPeriod);
  const members = await Promise.all(
    (s.getMembers as Address[]).map(async (a) => {
      const [m, paid, bid, credit, claim] = await Promise.all([
        read(g, 'members', [a]), read(g, 'paidFor', [BigInt(cp), a]), read(g, 'bidOf', [BigInt(cp), a]),
        read(g, 'creditOf', [a]), read(g, 'claimable', [a]),
      ]);
      return {
        address: a, excluded: m[1] as boolean, contemplation: Number(m[2]), released: m[3] as boolean,
        remaining: Number(m[4]), missed: Number(m[5]), contemplatedPeriod: Number(m[6]), fundPaid: m[7] as bigint,
        arrears: m[8] as bigint, paid: paid as boolean, bid: Number(bid), credit: credit as bigint, claimable: claim as bigint,
      };
    }),
  );
  const myClaim = (await read(g, 'claimable', [me])) as bigint;
  const block = await pub.getBlock({ blockTag: dep.mode === 'local' ? 'pending' : 'latest' });
  const periodEnd = Number(s.startTime) + (cp + 1) * Number(s.periodDuration);
  const events = await pub.getContractEvents({ address: g, abi: ABI.group, fromBlock: BigInt(dep.fromBlock ?? 0) });
  const times = new Map<bigint, number>();
  // Anvil only mines on demand, so the latest block lags behind; its pending block carries the real chain clock.
  const now = Number(block.timestamp);
  return { ...s, cp, members, myClaim, now, periodEnd, events, times, address: g };
}

// ------------------------------------------------------------------ render

async function renderAccount() {
  const net = dep.mode === 'local' ? 'Rede local' : 'Arbitrum Sepolia';
  if (!connected()) {
    $('account').innerHTML = `<span class="pill gray">${net}</span>
      <button class="btn small" id="connect">Conectar carteira</button>`;
    $('connect').onclick = async () => { await connect(0, true); await ensureChain().catch(() => {}); lastKey = ''; await render(); };
    return;
  }
  const bal = (await pub.readContract({ address: dep.usdg, abi: ABI.usdg, functionName: 'balanceOf', args: [me] })) as bigint;
  const picker =
    dep.mode === 'local'
      ? `<label class="sr">Conta <select id="acct">${LABELS.map(
          (l, i) => `<option value="${i}" ${privateKeyToAccount(ANVIL_KEYS[i] as Hex).address === me ? 'selected' : ''}>${l}</option>`,
        ).join('')}</select></label>`
      : `<span class="pill gray">${net}</span><a class="addr" target="_blank" rel="noopener" href="${dep.explorer}/address/${me}">${short(me)}</a>`;
  $('account').innerHTML = `${picker}
    <span class="balance">${usd(bal)} USDG</span>
    <button class="btn ghost small" id="faucet">+ 5.000 USDG de teste</button>`;
  $('faucet').onclick = () =>
    send(dep.usdg, ABI.usdg, 'faucet', [me, parseUnits('5000', 6)], 'Recebeu 5.000 USDG de teste');
  const sel = document.getElementById('acct') as HTMLSelectElement | null;
  if (sel) sel.onchange = async () => { await connect(Number(sel.value)); await render(); };
}

async function renderSidebar() {
  const groups = (await pub.readContract({ address: dep.factory, abi: ABI.factory, functionName: 'allGroups' })) as Address[];
  const info = await Promise.all(
    groups.map(async (g) => {
      const [name, status, n, members, credit] = await Promise.all([
        read(g, 'name'), read(g, 'status'), read(g, 'memberCount'), read(g, 'getMembers'), read(g, 'creditValue'),
      ]);
      return { g, name, status: Number(status), n: Number(n), joined: (members as Address[]).length, credit: credit as bigint };
    }),
  );
  if (!selected && groups.length) selected = groups[0];
  $('sidebar').innerHTML = `
    <div class="card">
      <h2>Grupos</h2>
      <ul class="group-list">${
        info.length
          ? info.map((x) => `<li><button data-g="${x.g}" aria-current="${x.g === selected}">
              <span class="gname">${esc(x.name)}</span>
              <span class="gmeta">Carta de ${usd(x.credit)} USDG · ${x.joined}/${x.n} cotas · ${STATUS[x.status]}</span>
            </button></li>`).join('')
          : '<li class="note">Nenhum grupo ainda.</li>'
      }</ul>
    </div>
    <div class="card">
      <h2>Criar grupo</h2>
      <form class="form" id="create">
        <label>Nome <input name="name" required maxlength="60" value="Carro 0km - Grupo 002" /></label>
        <div class="row">
          <label>Cotas (meses) <input name="n" type="number" min="2" max="100" value="6" /></label>
          <label>Parcela (USDG) <input name="inst" type="number" min="1" step="0.01" value="500" /></label>
        </div>
        <div class="row">
          <label>Taxa adm. (%) <input name="adm" type="number" min="0" max="30" step="0.1" value="12" /></label>
          <label>Fundo reserva (%) <input name="res" type="number" min="0" max="30" step="0.1" value="2" /></label>
        </div>
        <label>Duração do período (segundos; 2592000 = 30 dias) <input name="period" type="number" min="10" value="${dep.mode === 'local' ? 120 : 300}" /></label>
        <button class="btn" type="submit">Criar como administradora</button>
        <p class="note">Quem cria o grupo é a administradora: recebe a taxa de administração e libera as cartas de crédito.</p>
      </form>
    </div>`;
  document.querySelectorAll<HTMLButtonElement>('.group-list button').forEach((b) => {
    b.onclick = () => { selected = b.dataset.g as Address; render(); };
  });
  ($('create') as HTMLFormElement).onsubmit = async (e) => {
    e.preventDefault();
    const f = new FormData(e.target as HTMLFormElement);
    const bps = (k: string) => Math.round(Number(f.get(k)) * 100);
    await send(dep.factory, ABI.factory, 'createGroup', [
      String(f.get('name')), Number(f.get('n')), parseUnits(String(f.get('inst')), 6),
      bps('adm'), bps('res'), BigInt(f.get('period') as string), 2, 1000,
    ], 'Grupo criado');
    const all = (await pub.readContract({ address: dep.factory, abi: ABI.factory, functionName: 'allGroups' })) as Address[];
    selected = all[all.length - 1];
    await render();
  };
}

function memberStatus(m: any, cp: number, status: number) {
  if (m.excluded) return '<span class="pill red">Excluído</span>';
  if (m.remaining === 0) return '<span class="pill">Quitado</span>';
  if (status === 0) return '<span class="pill gray">Aguardando grupo</span>';
  if (m.paid) return '<span class="pill">Em dia</span>';
  if (m.missed > 0) return `<span class="pill red">${m.missed} atraso(s)</span>`;
  return '<span class="pill gray">Parcela em aberto</span>';
}

function contemplationLabel(m: any) {
  if (m.contemplation === 0) return '—';
  const how = m.contemplation === 1 ? 'Sorteio' : 'Lance';
  return `<span class="pill gold">${how} · mês ${m.contemplatedPeriod + 1}</span>`;
}

function eventLine(ev: any): { text: string; win?: boolean } | null {
  const a = ev.args ?? {};
  switch (ev.eventName) {
    case 'Joined': return { text: `${who(a.member)} comprou a cota nº ${a.seat}` };
    case 'GroupStarted': return { text: 'Grupo completo, consórcio iniciado' };
    case 'BidPlaced': return { text: `${who(a.member)} ofereceu lance de ${a.installments} parcela(s) no mês ${Number(a.period) + 1}` };
    case 'Contemplated':
      return {
        text: `🎉 ${who(a.member)} contemplado por ${Number(a.how) === 1 ? 'sorteio' : `lance (${a.bidInstallments} parcelas)`} no mês ${Number(a.period) + 1}`,
        win: true,
      };
    case 'Missed': return { text: `${who(a.member)} não pagou o mês ${Number(a.period) + 1}${a.coveredByReserve ? ' (coberto pelo fundo de reserva)' : ''}` };
    case 'BidRefunded': return { text: `Lance de ${who(a.member)} não venceu; ${usd(a.amount)} USDG liberados para saque` };
    case 'Excluded': return { text: `${who(a.member)} foi excluído por inadimplência` };
    case 'CreditReleased': return { text: `Carta de crédito de ${who(a.member)} liberada: ${usd(a.amount)} USDG para ${who(a.payee)}` };
    case 'AssemblyHeld': return { text: `Assembleia do mês ${Number(a.period) + 1} realizada (${a.eligible} aptos ao sorteio)` };
    case 'GroupClosed': return { text: `Grupo encerrado. ${usd(a.distributed)} USDG devolvidos aos participantes` };
    default: return null;
  }
}

async function renderDetail() {
  if (!selected) {
    $('detail').innerHTML = '<div class="card empty">Crie um grupo para começar.</div>';
    return;
  }
  const s = await loadGroup(selected);
  const status = Number(s.status);
  const n = Number(s.memberCount);
  const mine = s.members.find((m) => m.address.toLowerCase() === me.toLowerCase());
  const isAdmin = (s.administrator as string).toLowerCase() === me.toLowerCase();
  const left = s.periodEnd - s.now;
  const contemplated = Number(s.contemplatedCount);
  const totalInst = s.installmentTotal as bigint;

  const periodLabel =
    status === 0 ? `${s.members.length}/${n} cotas vendidas` :
    status >= 3 ? `${n}/${n} meses` : `Mês ${s.cp + 1} de ${n}`;
  const periodSub =
    status === 1 ? (left > 0 ? `assembleia em <span data-end="${s.periodEnd}">${dur(left)}</span>` : 'assembleia liberada') :
    status === 2 ? (dep.mode === 'local' ? 'sorteio em andamento' : 'aguardando Chainlink VRF') : '';
  const retryAt = Number(s.drawRequestedAt) + 3600;
  const canRetry = status === 2 && dep.mode !== 'local' && s.now >= retryAt;

  // Personal panel
  let you = '';
  if (!connected()) {
    you = '<p class="note">Conecte a carteira para comprar uma cota, pagar parcelas e dar lances.</p>';
  } else if (!mine) {
    you = status === 0
      ? `<p class="note">Compre uma cota pagando a 1ª parcela: <b>${usd(totalInst)} USDG</b>.</p>
         <div class="actions"><button class="btn" id="join">Comprar cota</button></div>`
      : '<p class="note">Você não participa deste grupo.</p>';
  } else {
    const canBid = status === 1 && mine.contemplation === 0 && !mine.excluded && mine.paid && mine.remaining > 0;
    you = `
      <div class="line"><span>Situação</span>${memberStatus(mine, s.cp, status)}</div>
      <div class="line"><span>Contemplação</span>${contemplationLabel(mine)}</div>
      <div class="line"><span>Parcelas restantes</span><b>${mine.remaining} × ${usd(totalInst)} USDG</b></div>
      ${mine.credit > 0n ? `<div class="line"><span>Carta de crédito</span><b>${usd(mine.credit)} USDG</b></div>` : ''}
      ${mine.arrears > 0n ? `<div class="line"><span>Devido ao fundo de reserva</span><b>${usd(mine.arrears)} USDG</b></div>` : ''}
      ${mine.bid > 0 ? `<div class="line"><span>Seu lance neste mês</span><b>${mine.bid} parcela(s)</b></div>` : ''}
      <div class="actions">
        ${status === 1 && !mine.paid && mine.remaining > 0 && !mine.excluded ? '<button class="btn" id="pay">Pagar parcela do mês</button>' : ''}
        ${status === 1 && mine.paid && mine.remaining > 0 && !mine.excluded ? '<button class="btn ghost" id="prepay">Antecipar 1 parcela</button>' : ''}
        ${mine.arrears > 0n ? '<button class="btn gold" id="arrears">Pagar atraso</button>' : ''}
        ${mine.credit > 0n && mine.remaining === 0 && mine.arrears === 0n ? '<button class="btn gold" id="self-release">Sacar carta de crédito</button>' : ''}
      </div>
      ${canBid ? `<div class="actions">
          <span>Lance:</span><input id="bidk" type="number" min="1" max="${mine.remaining}" value="${Math.min(2, mine.remaining)}" />
          <span class="note" style="margin:0">parcelas</span>
          <button class="btn gold" id="bid">Oferecer lance</button>
        </div>
        <p class="note">O valor fica guardado no contrato e volta para você se o lance não for o maior.</p>` : ''}`;
  }
  if (s.myClaim > 0n) {
    you += `<div class="actions"><span>Disponível para saque: <b>${usd(s.myClaim)} USDG</b></span>
      <button class="btn small" id="withdraw">Sacar</button></div>`;
  }

  // Admin panel
  const pendingCredits = s.members.filter((m) => m.credit > 0n);
  const adminPanel = isAdmin
    ? `<div class="card"><h3>Administradora</h3>
        ${pendingCredits.length
          ? `<table><tr><th>Contemplado</th><th>Carta</th><th></th></tr>${pendingCredits.map((m) => `
              <tr><td>${who(m.address)}</td><td>${usd(m.credit)} USDG</td>
              <td><button class="btn small" data-release="${m.address}">Liberar ao vendedor</button></td></tr>`).join('')}</table>
             <p class="note">Libere depois de registrar a garantia (alienação fiduciária do bem). O valor vai direto ao vendedor.</p>`
          : '<p class="note">Nenhuma carta de crédito aguardando liberação.</p>'}
      </div>`
    : '';

  // Feed
  const feed = s.events
    .map((e: any) => eventLine(e))
    .filter(Boolean)
    .reverse()
    .slice(0, 25) as { text: string; win?: boolean }[];

  chainOffset = s.now - Math.floor(Date.now() / 1000);
  const html = `
    <div class="card">
      <div class="hero">
        <div>
          <h2>${esc(s.name as string)}</h2>
          <span class="pill ${status === 2 ? 'gold' : status >= 3 ? 'gray' : ''}">${STATUS[status]}</span>
          <span class="note">· administradora ${who(s.administrator)}</span>
          ${dep.explorer ? `<span class="note">· <a target="_blank" rel="noopener" href="${dep.explorer}/address/${s.address}">ver contrato</a></span>` : ''}
        </div>
        <div class="actions">
          ${status === 1 ? `<button class="btn" id="assembly" ${left > 0 || !connected() ? 'disabled' : ''}>Realizar assembleia</button>` : ''}
          ${status === 2 && dep.mode === 'local' ? '<button class="btn gold" id="draw">Sortear</button>' : ''}
          ${status === 2 && dep.mode !== 'local' ? (canRetry && connected()
            ? '<button class="btn gold" id="retry">Pedir sorteio de novo</button>'
            : `<span class="note">Sorteio verificável via Chainlink VRF; resultado em instantes. Se não chegar, dá para pedir de novo em <span data-end="${retryAt}">${dur(retryAt - s.now)}</span>.</span>`) : ''}
          ${status === 3 ? '<button class="btn" id="close">Fechar grupo e devolver saldos</button>' : ''}
        </div>
      </div>
      <div class="stats">
        <div class="stat"><div class="k">Carta de crédito</div><div class="v">${usd(s.creditValue)}</div><div class="s">USDG por contemplado</div></div>
        <div class="stat"><div class="k">Parcela mensal</div><div class="v">${usd(totalInst)}</div>
          <div class="s">${usd(s.installment)} fundo + ${(Number(s.adminFeeBps) / 100).toLocaleString('pt-BR')}% adm + ${(Number(s.reserveFeeBps) / 100).toLocaleString('pt-BR')}% reserva</div></div>
        <div class="stat"><div class="k">Período</div><div class="v">${periodLabel}</div><div class="s">${periodSub}</div></div>
        <div class="stat"><div class="k">Fundo comum</div><div class="v">${usd(s.fundBalance)}</div><div class="s">reserva ${usd(s.reserveBalance)}</div></div>
        <div class="stat"><div class="k">Contemplados</div><div class="v">${contemplated}/${n}</div>
          <div class="progress"><span style="width:${(contemplated / n) * 100}%"></span></div></div>
      </div>
    </div>

    <div class="grid2">
      <div>
        <div class="card">
          <h3>Participantes</h3>
          <table>
            <tr><th>Cota</th><th>Quem</th><th>Situação</th><th>Contemplação</th><th>Restam</th><th>Lance</th></tr>
            ${s.members.map((m, i) => `
              <tr class="${m.address.toLowerCase() === me.toLowerCase() ? 'me' : ''}">
                <td>${String(i + 1).padStart(3, '0')}</td>
                <td>${who(m.address)} <span class="addr note">${short(m.address)}</span></td>
                <td>${memberStatus(m, s.cp, status)}</td>
                <td>${contemplationLabel(m)}</td>
                <td>${m.remaining}</td>
                <td>${m.bid ? `${m.bid}×` : '—'}</td>
              </tr>`).join('')}
            ${Array.from({ length: n - s.members.length }, (_, i) => `
              <tr><td>${String(s.members.length + i + 1).padStart(3, '0')}</td><td colspan="5" class="note">Cota disponível</td></tr>`).join('')}
          </table>
        </div>
        ${adminPanel}
      </div>
      <div>
        <div class="card you"><h3>Sua cota</h3>${you}</div>
        <div class="card"><h3>Histórico onchain</h3>
          <ul class="feed">${feed.map((f) => `<li class="${f.win ? 'win' : ''}">${f.text}</li>`).join('') || '<li>Sem eventos.</li>'}</ul>
        </div>
        ${dep.mode === 'local' ? `<div class="card dev"><h3>Demo (rede local)</h3>
          <div class="actions">
            <button class="btn ghost small" id="advance">Avançar 1 período</button>
            <button class="btn ghost small" id="payall">Todos os membros pagam</button>
          </div>
          <p class="note">Atalhos só existem na rede local, para mostrar meses inteiros em minutos.</p></div>` : ''}
      </div>
    </div>`;

  // Only touch the DOM when something actually changed (keeps clicks and focus stable).
  const key = html.replace(/<span data-end="(\d+)">[^<]*<\/span>/g, '$1') + me;  if (key === lastKey) return;
  lastKey = key;
  $('detail').innerHTML = html;
  tickCountdown();

  // Wire actions
  const g = selected;
  const on = (id: string, fn: () => unknown) => { const el = document.getElementById(id); if (el) el.onclick = fn as any; };
  on('join', async () => { await ensureAllowance(g, totalInst); await send(g, ABI.group, 'join', [], 'Cota comprada!'); });
  on('pay', async () => { await ensureAllowance(g, totalInst); await send(g, ABI.group, 'pay', [1], 'Parcela paga'); });
  on('prepay', async () => { await ensureAllowance(g, totalInst); await send(g, ABI.group, 'pay', [1], 'Parcela antecipada'); });
  on('arrears', async () => { await ensureAllowance(g, mine!.arrears); await send(g, ABI.group, 'payArrears', [], 'Atraso quitado'); });
  on('bid', async () => {
    const k = Number((document.getElementById('bidk') as HTMLInputElement).value);
    await ensureAllowance(g, totalInst * BigInt(k));
    await send(g, ABI.group, 'placeBid', [k], `Lance de ${k} parcela(s) registrado`);
  });
  on('withdraw', () => send(g, ABI.group, 'withdraw', [], 'Saque realizado'));
  on('self-release', () => send(g, ABI.group, 'releaseCredit', [me, me], 'Carta de crédito sacada'));
  on('assembly', () => send(g, ABI.group, 'holdAssembly', [], 'Assembleia realizada'));
  on('draw', async () => {
    const id = s.pendingRequestId as bigint;
    await send(dep.randomness, ABI.randomness, 'fulfill', [id], 'Sorteio realizado');
  });
  on('close', () => send(g, ABI.group, 'close', [], 'Grupo fechado'));
  on('retry', () => send(g, ABI.group, 'retryDraw', [], 'Novo pedido de sorteio enviado'));
  document.querySelectorAll<HTMLButtonElement>('[data-release]').forEach((b) => {
    b.onclick = () => {
      const payee = prompt('Endereço do vendedor (concessionária) que recebe a carta:', b.dataset.release);
      if (payee && /^0x[0-9a-fA-F]{40}$/.test(payee)) send(g, ABI.group, 'releaseCredit', [b.dataset.release, payee], 'Carta liberada');
    };
  });
  on('advance', async () => {
    await test!.increaseTime({ seconds: Number(s.periodDuration) });
    await test!.mine({ blocks: 1 });
    toast('Avançou 1 período');
    await render();
  });
  on('payall', async () => {
    for (let i = 1; i <= 7; i++) {
      const acct = privateKeyToAccount(ANVIL_KEYS[i] as Hex);
      const m = s.members.find((x) => x.address === acct.address);
      if (!m || m.paid || m.excluded || m.remaining === 0 || status !== 1) continue;
      const w = createWalletClient({ account: acct, chain, transport: http(dep.rpc) });
      const h = await w.writeContract({ address: g, abi: ABI.group, functionName: 'pay', args: [1] });
      await pub.waitForTransactionReceipt({ hash: h });
    }
    toast('Membros pagaram a parcela do mês');
    await render();
  });
}

async function render() {
  try {
    await Promise.all([renderAccount(), renderSidebar()]);
    await renderDetail();
  } catch (e: any) {
    console.error(e);
    toast(e?.shortMessage || e?.message || 'Erro ao carregar', true);
  }
}

await connect(0);
await render();
setInterval(
  () => { if (!busy && !document.querySelector('input:focus, select:focus')) renderDetail().catch(() => {}); },
  dep.mode === 'local' ? 4000 : 8000,
);
