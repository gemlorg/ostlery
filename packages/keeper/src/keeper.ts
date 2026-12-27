import {
  type Abi,
  type Account,
  type Address,
  BaseError,
  type Chain,
  ContractFunctionRevertedError,
  type PublicClient,
  type Transport,
  type WalletClient,
} from 'viem';
import { auctionHouseAbi, bufferAbi, erc20Abi, ledgerAbi, lensAbi, oracleAbi } from './abi.ts';
import type { KeeperConfig } from './config.ts';
import { type AuctionView, type PositionView, pickLiquidations, planTake } from './strategy.ts';

type Settings = Pick<KeeperConfig, 'contracts' | 'pageSize' | 'minDiscountBps'>;

interface Call {
  address: Address;
  abi: Abi;
  functionName: string;
  args?: readonly unknown[];
}

export class Keeper {
  constructor(
    private readonly client: PublicClient,
    private readonly wallet: WalletClient<Transport, Chain | undefined, Account>,
    private readonly settings: Settings,
    private readonly log: (message: string) => void = console.log,
  ) {}

  /** One pass over everything there is to do. */
  async tick(): Promise<void> {
    await this.liquidate();
    await this.workAuctions();
    await this.tidyBuffer();
  }

  private async liquidate(): Promise<void> {
    const { ledger, lens } = this.settings.contracts;
    const count = await this.client.readContract({
      address: ledger,
      abi: ledgerAbi,
      functionName: 'positionCount',
    });
    const positions = await this.readPages<PositionView>(count, (from, to) =>
      this.client.readContract({
        address: lens,
        abi: lensAbi,
        functionName: 'positions',
        args: [from, to],
      }),
    );
    for (const position of pickLiquidations(positions)) {
      await this.send(`liquidate position ${position.id} (ltv ${position.ltvBps} bps)`, {
        address: ledger,
        abi: ledgerAbi,
        functionName: 'liquidate',
        args: [position.id],
      });
    }
  }

  private async workAuctions(): Promise<void> {
    const { auctionHouse, lens } = this.settings.contracts;
    const count = await this.client.readContract({
      address: auctionHouse,
      abi: auctionHouseAbi,
      functionName: 'auctionCount',
    });
    // TODO: remember the oldest open auction instead of scanning from 1 every time
    const auctions = await this.readPages<AuctionView>(count, (from, to) =>
      this.client.readContract({
        address: lens,
        abi: lensAbi,
        functionName: 'openAuctions',
        args: [from, to],
      }),
    );
    for (const auction of auctions) {
      if (auction.stale) {
        await this.send(`restart auction ${auction.id}`, {
          address: auctionHouse,
          abi: auctionHouseAbi,
          functionName: 'restart',
          args: [auction.id],
        });
      } else {
        await this.take(auction);
      }
    }
  }

  private async take(auction: AuctionView): Promise<void> {
    const { auctionHouse, ledger, oracle, ostd } = this.settings.contracts;
    const taker = this.wallet.account.address;
    let marketPrice: bigint;
    try {
      marketPrice = await this.client.readContract({
        address: oracle,
        abi: oracleAbi,
        functionName: 'price',
        args: [auction.collateral],
      });
    } catch (error) {
      this.log(`skip auction ${auction.id}: ${reason(error)}`);
      return;
    }
    const [balance, minDebt] = await Promise.all([
      this.client.readContract({
        address: ostd,
        abi: erc20Abi,
        functionName: 'balanceOf',
        args: [taker],
      }),
      this.client.readContract({
        address: ledger,
        abi: ledgerAbi,
        functionName: 'minDebtOf',
        args: [auction.collateral],
      }),
    ]);
    const { minDiscountBps } = this.settings;
    const maxLot = planTake({ auction, marketPrice, balance, minDebt, minDiscountBps });
    if (maxLot === null) return;
    await this.send(`take ${maxLot} from auction ${auction.id}`, {
      address: auctionHouse,
      abi: auctionHouseAbi,
      functionName: 'take',
      args: [auction.id, maxLot, auction.price, taker, '0x'],
    });
  }

  private async tidyBuffer(): Promise<void> {
    const { buffer } = this.settings.contracts;
    const badDebt = await this.client.readContract({
      address: buffer,
      abi: bufferAbi,
      functionName: 'badDebt',
    });
    const functionName = badDebt > 0n ? 'settle' : 'distribute';
    await this.send(functionName, { address: buffer, abi: bufferAbi, functionName }, true);
  }

  private async readPages<T>(
    last: bigint,
    read: (from: bigint, to: bigint) => Promise<readonly T[]>,
  ): Promise<T[]> {
    const items: T[] = [];
    for (let from = 1n; from <= last; from += this.settings.pageSize) {
      items.push(...(await read(from, from + this.settings.pageSize - 1n)));
    }
    return items;
  }

  /** Simulates, then sends and waits. A call the contracts refuse is skipped; other errors go up. */
  private async send(what: string, call: Call, quiet = false): Promise<void> {
    try {
      const { request, result } = await this.client.simulateContract({
        ...call,
        account: this.wallet.account,
      });
      if (call.functionName === 'settle' && result === 0n) return;
      const hash = await this.wallet.writeContract(request);
      const receipt = await this.client.waitForTransactionReceipt({ hash });
      this.log(`${what}: ${receipt.status} ${hash}`);
    } catch (error) {
      if (!isRevert(error)) throw error;
      if (!quiet) this.log(`${what}: skipped, ${reason(error)}`);
    }
  }
}

function isRevert(error: unknown): error is BaseError {
  return (
    error instanceof BaseError &&
    error.walk((e) => e instanceof ContractFunctionRevertedError) !== null
  );
}

function reason(error: unknown): string {
  if (isRevert(error)) {
    const revert = error.walk((e) => e instanceof ContractFunctionRevertedError);
    const { data, signature } = revert as ContractFunctionRevertedError;
    return data?.errorName ?? signature ?? error.shortMessage;
  }
  return error instanceof Error ? error.message : String(error);
}
