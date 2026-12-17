// Copies contract ABIs from the Foundry build into the web app.
import { readFileSync, writeFileSync } from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const web = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const contracts = path.resolve(web, '..', 'contracts');

export function exportAbi() {
  const abiOf = (file, name) => JSON.parse(readFileSync(path.join(contracts, 'out', file, `${name}.json`), 'utf8')).abi;
  writeFileSync(
    path.join(web, 'src', 'abi.json'),
    JSON.stringify(
      {
        group: abiOf('ConsorcioGroup.sol', 'ConsorcioGroup'),
        factory: abiOf('ConsorcioFactory.sol', 'ConsorcioFactory'),
        usdg: abiOf('MockUSDG.sol', 'MockUSDG'),
        randomness: abiOf('DemoRandomness.sol', 'DemoRandomness'),
      },
      null,
      2,
    ),
  );
}

if (process.argv[1] === fileURLToPath(import.meta.url)) exportAbi();
