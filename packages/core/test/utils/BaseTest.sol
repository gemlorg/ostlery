// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Test} from "forge-std/Test.sol";
import {LocalConfig} from "../../script/LocalConfig.sol";
import {ProtocolDeployer} from "../../script/ProtocolDeployer.sol";
import {AuctionHouse} from "../../src/AuctionHouse.sol";
import {OracleHub} from "../../src/OracleHub.sol";
import {OstleryDollar} from "../../src/OstleryDollar.sol";
import {PegModule} from "../../src/PegModule.sol";
import {PositionLedger} from "../../src/PositionLedger.sol";
import {SavingsVault} from "../../src/SavingsVault.sol";
import {SurplusBuffer} from "../../src/SurplusBuffer.sol";
import {MockERC20} from "../mocks/MockERC20.sol";
import {MockFeed} from "../mocks/MockFeed.sol";

abstract contract BaseTest is Test, ProtocolDeployer {
    address internal admin = makeAddr("admin");
    address internal governor = makeAddr("governor");
    address internal guardian = makeAddr("guardian");
    address internal treasury = makeAddr("treasury");
    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");
    address internal keeper = makeAddr("keeper");

    MockERC20 internal weth;
    MockERC20 internal wbtc;
    MockERC20 internal usdc;
    MockFeed internal wethFeed;
    MockFeed internal wethFallback;
    MockFeed internal wbtcFeed;
    MockFeed internal usdcFeed;

    Protocol internal p;
    OstleryDollar internal ostd;
    OracleHub internal oracle;
    PositionLedger internal ledger;
    AuctionHouse internal auctionHouse;
    SurplusBuffer internal buffer;
    SavingsVault internal savings;
    PegModule internal peg;

    function setUp() public virtual {
        vm.warp(1_750_000_000);
        weth = new MockERC20("Wrapped Ether", "WETH", 18);
        wbtc = new MockERC20("Wrapped BTC", "WBTC", 8);
        usdc = new MockERC20("USD Coin", "USDC", 6);
        wethFeed = new MockFeed(8, 2000e8);
        wethFallback = new MockFeed(18, 2000e18);
        wbtcFeed = new MockFeed(8, 60_000e8);
        usdcFeed = new MockFeed(8, 1e8);

        LocalConfig.Tokens memory tokens = LocalConfig.Tokens({
            weth: address(weth),
            wbtc: address(wbtc),
            usdc: address(usdc),
            wethFeed: address(wethFeed),
            wbtcFeed: address(wbtcFeed),
            usdcFeed: address(usdcFeed),
            wethFallback: address(wethFallback)
        });
        p = _deployProtocol(LocalConfig.params(tokens, admin, governor, guardian, treasury), address(this));
        (ostd, oracle, ledger, auctionHouse) = (p.ostd, p.oracle, p.ledger, p.auctionHouse);
        (buffer, savings, peg) = (p.buffer, p.savings, p.peg);
        vm.label(address(ledger), "ledger");
        vm.label(address(auctionHouse), "auctionHouse");
        vm.label(address(buffer), "buffer");
        vm.label(address(savings), "savings");
        vm.label(address(peg), "peg");
    }

    // -- helpers -------------------------------------------------------------------------------------

    /// @dev Opens a position with `collateralAmount` and, when non-zero, borrows `debt`.
    function _open(address user, MockERC20 token, uint256 collateralAmount, uint256 debt)
        internal
        returns (uint256 id)
    {
        token.mint(user, collateralAmount);
        vm.startPrank(user);
        token.approve(address(ledger), collateralAmount);
        id = ledger.open(address(token), user);
        ledger.deposit(id, collateralAmount);
        if (debt != 0) ledger.borrow(id, debt, user);
        vm.stopPrank();
    }

    /// @dev Moves time and republishes all prices, so that no feed goes stale.
    function _skip(uint256 secs) internal {
        skip(secs);
        _refreshFeeds();
    }

    function _refreshFeeds() internal {
        wethFeed.set(wethFeed.answer());
        wethFallback.set(wethFallback.answer());
        wbtcFeed.set(wbtcFeed.answer());
        usdcFeed.set(usdcFeed.answer());
    }

    /// @dev Gives `user` OSTD through the peg module, the only way to get it without a position.
    function _fund(address user, uint256 amount) internal {
        uint256 assetIn = amount / 1e12 * 10_000 / 9990 + 1;
        usdc.mint(address(this), assetIn);
        usdc.approve(address(peg), assetIn);
        peg.swapIn(assetIn, user);
    }

    /// @dev Schedules a governor call and runs it after the delay.
    function _governorCall(address target, bytes memory data) internal {
        vm.prank(governor);
        p.manager.schedule(target, data, 0);
        _skip(2 days);
        vm.prank(governor);
        (bool ok, bytes memory ret) = target.call(data);
        if (!ok) {
            assembly {
                revert(add(ret, 32), mload(ret))
            }
        }
    }

    /// @dev Every OSTD in circulation is owed by someone or recorded as a loss.
    function _assertSupplyBacked() internal view {
        assertEq(
            ostd.totalSupply(),
            ledger.globalDebt() + auctionHouse.totalPrincipalInAuction() + buffer.badDebt()
                + peg.outstanding(),
            "supply != backing"
        );
    }
}
