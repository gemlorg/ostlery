import { type Address, type Hex, isAddress, isHex } from 'viem';

export interface KeeperConfig {
  rpcUrl: string;
  privateKey: Hex;
  contracts: {
    ledger: Address;
    auctionHouse: Address;
    buffer: Address;
    oracle: Address;
    ostd: Address;
    lens: Address;
  };
  pollIntervalMs: number;
  pageSize: bigint;
  minDiscountBps: bigint;
}

type Env = Record<string, string | undefined>;

function required(env: Env, name: string): string {
  const value = env[name];
  if (!value) throw new Error(`${name} is not set`);
  return value;
}

function address(env: Env, name: string): Address {
  const value = required(env, name);
  if (!isAddress(value)) throw new Error(`${name} is not an address: ${value}`);
  return value;
}

function integer(env: Env, name: string, fallback: number, max: number): number {
  const raw = env[name];
  if (!raw) return fallback;
  const value = Number(raw);
  if (!Number.isInteger(value) || value < 0 || value > max) {
    throw new Error(`${name} must be an integer from 0 to ${max}, got ${raw}`);
  }
  return value;
}

export function loadConfig(env: Env): KeeperConfig {
  const privateKey = required(env, 'KEEPER_PRIVATE_KEY');
  // the value itself must not end up in the logs
  if (!isHex(privateKey) || privateKey.length !== 66) {
    throw new Error('KEEPER_PRIVATE_KEY is not a 32 byte hex string');
  }
  return {
    rpcUrl: required(env, 'RPC_URL'),
    privateKey,
    contracts: {
      ledger: address(env, 'LEDGER'),
      auctionHouse: address(env, 'AUCTION_HOUSE'),
      buffer: address(env, 'SURPLUS_BUFFER'),
      oracle: address(env, 'ORACLE_HUB'),
      ostd: address(env, 'OSTD'),
      lens: address(env, 'POSITION_LENS'),
    },
    pollIntervalMs: integer(env, 'POLL_INTERVAL_MS', 12_000, 3_600_000),
    pageSize: BigInt(integer(env, 'PAGE_SIZE', 200, 5_000) || 200),
    minDiscountBps: BigInt(integer(env, 'MIN_DISCOUNT_BPS', 200, 10_000)),
  };
}
