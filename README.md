# Ostlery

Ostlery is a dollar stablecoin (OSTD) backed by several kinds of collateral. You lock collateral in a position, mint
OSTD against it and pay a stability fee on the debt. Positions that get too close to their collateral value are sold in
descending price auctions. Fees and penalties build up a reserve, and what the reserve does not need goes to people who
save OSTD.

> **Unaudited. Not deployed anywhere. Do not use it with real money.** The parameters in this repository are for tests,
> not recommendations.

## Layout

| Path                 | What                                                                              |
| -------------------- | --------------------------------------------------------------------------------- |
| `packages/core`      | The protocol: token, position ledger, auctions, surplus buffer, savings, peg module |
| `packages/periphery` | Router for multi-step actions, a lens for batched reads, a feed for vault shares  |
| `packages/keeper`    | TypeScript bot that liquidates, buys from auctions and looks after the buffer     |
| `tools`              | Small scripts, currently the fee converter                                        |
| `docs`               | How it fits together, and what the parameters mean                                |
| `lib`                | Solidity dependencies, as git submodules                                          |

`packages/core/src/deprecated` is kept for reference only.

## Setup

You need [Foundry](https://book.getfoundry.sh/getting-started/installation) 1.5.1 and Node 22 or newer.

```sh
git clone --recurse-submodules <repository url> ostlery
cd ostlery
npm ci
npm run build
npm test
```

If you cloned without `--recurse-submodules`, run `git submodule update --init` first.

`npm test` runs the Solidity tests of both packages and the keeper's unit tests. The others are separate:

```sh
npm run test:e2e     # deploys to a local anvil and runs the keeper against it
npm run lint         # solhint, forge fmt, prettier, tsc
npm run coverage     # packages/core
FOUNDRY_PROFILE=ci npm run test:core   # more fuzzing, what CI runs
```

To work on one Solidity package, use `forge` from its folder. The `foundry.toml` in the root is only there for coverage
and editors.

## Running it locally

```sh
anvil

# in another terminal; this is the first of anvil's well-known keys
export RPC_URL=http://127.0.0.1:8545
export KEY=0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80

cd packages/core
forge script script/DeployLocal.s.sol --sig 'deployLocal()' --rpc-url $RPC_URL --broadcast --slow --private-key $KEY

cd ../periphery
export WETH=$(node -p "require('../core/deployments/31337.json').weth")
forge script script/DeployPeriphery.s.sol --rpc-url $RPC_URL --broadcast --slow --private-key $KEY
```

Keep `--slow`. Without it, forge sends everything at once and sometimes hangs waiting for a transaction that anvil never
mined. The addresses end up in `deployments/31337.json` of each package.

## Deploying

Copy `packages/core/script/config/example.json`, fill in the addresses and parameters, and run from `packages/core`:

```sh
CONFIG=script/config/<network>.json forge script script/Deploy.s.sol --rpc-url <url> --account <name> --broadcast
```

The script wires all roles, hands them to the admin, governor and guardian from the config, and drops the deployer's own.
`docs/parameters.md` explains the values. `tools/fee_per_second.py` converts a yearly fee.

## Keeper

```sh
cd packages/keeper
cp .env.example .env    # fill it in
set -a; . ./.env; set +a
npm start               # add `-- --once` for a single pass
```

It buys collateral with the OSTD its own account holds, and only below the oracle price by at least `MIN_DISCOUNT_BPS`.
It does not sell what it buys.

## License

MIT
