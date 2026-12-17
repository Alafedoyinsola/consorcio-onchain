// Run after `forge script script/Sepolia.s.sol --broadcast`:
// exports ABIs and records the deployment's L2 block so the app reads events from there.
import { readFileSync, writeFileSync } from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { exportAbi } from './export-abi.mjs';

const web = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const run = path.resolve(web, '..', 'contracts', 'b', 'Sepolia.s.sol', '421614', 'run-latest.json');
const depFile = path.join(web, 'public', 'deployment.sepolia.json');

exportAbi();
const receipts = JSON.parse(readFileSync(run, 'utf8')).receipts;
const fromBlock = Math.min(...receipts.map((r) => Number(r.blockNumber)));
const dep = JSON.parse(readFileSync(depFile, 'utf8'));
dep.fromBlock = fromBlock;
writeFileSync(depFile, JSON.stringify(dep, null, 2));
console.log('deployment.sepolia.json:', dep);
