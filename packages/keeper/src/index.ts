import { setTimeout as sleep } from 'node:timers/promises';
import { createPublicClient, createWalletClient, defineChain, http } from 'viem';
import { privateKeyToAccount } from 'viem/accounts';
import { loadConfig } from './config.ts';
import { Keeper } from './keeper.ts';

const config = loadConfig(process.env);
const transport = http(config.rpcUrl);
const chain = defineChain({
  id: await createPublicClient({ transport }).getChainId(),
  name: 'configured by RPC_URL',
  nativeCurrency: { name: 'Ether', symbol: 'ETH', decimals: 18 },
  rpcUrls: { default: { http: [config.rpcUrl] } },
});
const client = createPublicClient({ chain, transport });
const wallet = createWalletClient({
  account: privateKeyToAccount(config.privateKey),
  chain,
  transport,
});
const keeper = new Keeper(client, wallet, config);

const once = process.argv.includes('--once');
do {
  try {
    await keeper.tick();
  } catch (error) {
    // One bad pass (an RPC hiccup, a lost nonce race) must not stop the loop.
    console.error(error);
    if (once) process.exitCode = 1;
  }
  if (!once) await sleep(config.pollIntervalMs);
} while (!once);
