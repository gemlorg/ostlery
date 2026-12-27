import { type ChildProcess, execFileSync, spawn } from 'node:child_process';
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import {
  type Address,
  createPublicClient,
  createTestClient,
  createWalletClient,
  http,
  maxUint256,
  parseAbi,
  parseEther,
} from 'viem';
import { mnemonicToAccount } from 'viem/accounts';
import { foundry } from 'viem/chains';
import { afterAll, beforeAll, expect, it } from 'vitest';
import { Keeper } from '../../src/keeper.ts';

// Runs against a throwaway anvil. Needs anvil and forge on the PATH.

const PORT = 8646;
const rpcUrl = `http://127.0.0.1:${PORT}`;
const packages = fileURLToPath(new URL('../../../', import.meta.url));
// anvil's default account
const account = mnemonicToAccount('test test test test test test test test test test test junk');
const privateKey = `0x${Buffer.from(account.getHdKey().privateKey!).toString('hex')}`;

const transport = http(rpcUrl);
const client = createPublicClient({ chain: foundry, transport, pollingInterval: 50 });
const wallet = createWalletClient({ chain: foundry, transport, account });
const test = createTestClient({ chain: foundry, transport, mode: 'anvil' });

const abi = parseAbi([
  'function approve(address, uint256) returns (bool)',
  'function balanceOf(address) view returns (uint256)',
  'function open(address, address) returns (uint256)',
  'function deposit(uint256, uint256)',
  'function borrow(uint256, uint256, address)',
  'function swapIn(uint256, address) returns (uint256)',
  'function set(int256)',
  'function debtOf(uint256) view returns (uint256)',
  'function totalPrincipalInAuction() view returns (uint256)',
  'function badDebt() view returns (uint256)',
]);

let anvil: ChildProcess;

function forgeScript(pkg: string, args: string[], env: Record<string, string> = {}) {
  // --slow: sent as one batch, anvil sometimes leaves a transaction in the pool and forge waits forever
  const common = ['--rpc-url', rpcUrl, '--broadcast', '--slow', '--private-key', privateKey];
  execFileSync('forge', ['script', ...args, ...common], {
    cwd: `${packages}${pkg}`,
    env: { ...process.env, ...env },
    stdio: 'pipe',
  });
}

function addresses(pkg: string): Record<string, Address> {
  return JSON.parse(readFileSync(`${packages}${pkg}/deployments/31337.json`, 'utf8'));
}

async function send(address: Address, functionName: string, args: unknown[]) {
  const { request } = await client.simulateContract({
    address,
    abi,
    functionName: functionName as never,
    args: args as never,
    account,
  });
  await client.waitForTransactionReceipt({ hash: await wallet.writeContract(request) });
}

beforeAll(async () => {
  anvil = spawn('anvil', ['--port', String(PORT), '--silent'], { stdio: 'ignore' });
  for (let i = 0; i < 100; i++) {
    if (await client.getChainId().catch(() => null)) break;
    await new Promise((resolve) => setTimeout(resolve, 100));
  }
  forgeScript('core', ['script/DeployLocal.s.sol', '--sig', 'deployLocal()']);
  forgeScript('periphery', ['script/DeployPeriphery.s.sol'], { WETH: addresses('core').weth! });
}, 240_000);

afterAll(() => {
  anvil.kill();
});

it('liquidates an unhealthy position and buys the collateral', async () => {
  const core = addresses('core') as Record<
    'ledger' | 'auctionHouse' | 'buffer' | 'oracle' | 'ostd' | 'peg' | 'usdc' | 'weth' | 'wethFeed',
    Address
  >;
  const { lens } = addresses('periphery') as { lens: Address };
  const read = (address: Address, functionName: 'totalPrincipalInAuction' | 'badDebt') =>
    client.readContract({ address, abi, functionName });

  await send(core.weth, 'approve', [core.ledger, maxUint256]);
  await send(core.ledger, 'open', [core.weth, account.address]);
  await send(core.ledger, 'deposit', [1n, parseEther('10')]);
  await send(core.ledger, 'borrow', [1n, parseEther('14000'), account.address]);
  await send(core.usdc, 'approve', [core.peg, maxUint256]);
  await send(core.peg, 'swapIn', [50_000n * 10n ** 6n, account.address]);

  const logs: string[] = [];
  const contracts = { ...core, lens };
  const keeper = new Keeper(
    client as never,
    wallet,
    { contracts, pageSize: 100n, minDiscountBps: 200n },
    (message) => logs.push(message),
  );

  await keeper.tick();
  expect(logs).toEqual([]);

  // The price drops: the first pass liquidates, but the asking price is still above the market.
  await send(core.wethFeed, 'set', [1700n * 10n ** 8n]);
  await keeper.tick();
  expect(await read(core.auctionHouse, 'totalPrincipalInAuction')).toBeGreaterThan(
    parseEther('14000') - 1n,
  );

  await test.increaseTime({ seconds: 40 * 60 });
  await test.mine({ blocks: 1 });
  await keeper.tick();
  expect(await read(core.auctionHouse, 'totalPrincipalInAuction')).toBe(0n);
  expect(await read(core.buffer, 'badDebt')).toBe(0n);
  expect(logs.map((l) => l.replace(/ \(.*|:.*/, ''))).toEqual([
    'liquidate position 1',
    'take 10000000000000000000 from auction 1',
  ]);
}, 120_000);
