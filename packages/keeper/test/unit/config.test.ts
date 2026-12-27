import { describe, expect, it } from 'vitest';
import { loadConfig } from '../../src/config.ts';

const address = '0x5FbDB2315678afecb367f032d93F642f64180aa3';
const env = {
  RPC_URL: 'http://localhost:8545',
  KEEPER_PRIVATE_KEY: `0x${'11'.repeat(32)}`,
  LEDGER: address,
  AUCTION_HOUSE: address,
  SURPLUS_BUFFER: address,
  ORACLE_HUB: address,
  OSTD: address,
  POSITION_LENS: address,
};

describe('loadConfig', () => {
  it('fills in defaults', () => {
    const config = loadConfig(env);
    expect(config.pollIntervalMs).toBe(12_000);
    expect(config.minDiscountBps).toBe(200n);
  });

  it('names what is missing', () => {
    expect(() => loadConfig({ ...env, LEDGER: '' })).toThrow('LEDGER is not set');
    expect(() => loadConfig({ ...env, OSTD: '0x12' })).toThrow('OSTD is not an address');
    expect(() => loadConfig({ ...env, MIN_DISCOUNT_BPS: '2%' })).toThrow('MIN_DISCOUNT_BPS');
  });

  it('does not print a malformed key', () => {
    expect(() => loadConfig({ ...env, KEEPER_PRIVATE_KEY: 'secret' })).toThrow(/^(?!.*secret).*$/);
  });
});
