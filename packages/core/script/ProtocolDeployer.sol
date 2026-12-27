// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {AccessManager} from "@openzeppelin/contracts/access/manager/AccessManager.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {AuctionHouse} from "../src/AuctionHouse.sol";
import {MarketRegistry} from "../src/MarketRegistry.sol";
import {OracleHub} from "../src/OracleHub.sol";
import {OstleryDollar} from "../src/OstleryDollar.sol";
import {PegModule} from "../src/PegModule.sol";
import {PositionLedger} from "../src/PositionLedger.sol";
import {SavingsVault} from "../src/SavingsVault.sol";
import {SurplusBuffer} from "../src/SurplusBuffer.sol";
import {IOracleHub} from "../src/interfaces/IOracleHub.sol";
import {IOstleryDollar} from "../src/interfaces/IOstleryDollar.sol";
import {IPositionLedger} from "../src/interfaces/IPositionLedger.sol";
import {ISavingsVault} from "../src/interfaces/ISavingsVault.sol";
import {ISurplusBuffer} from "../src/interfaces/ISurplusBuffer.sol";

library Roles {
    uint64 internal constant ADMIN = 0;
    uint64 internal constant GOVERNOR = 1;
    uint64 internal constant GUARDIAN = 2;
    // held by contracts, never by people
    uint64 internal constant LEDGER = 10;
    uint64 internal constant AUCTION_HOUSE = 11;
    uint64 internal constant SURPLUS_BUFFER = 12;
}

/// @notice Deploys and wires the whole protocol. Shared by the deploy scripts and the tests, so the tests run
///         against the same wiring that gets deployed.
abstract contract ProtocolDeployer {
    struct MarketParams {
        address collateral;
        OracleHub.FeedConfig feed;
        IPositionLedger.MarketConfig market;
        AuctionHouse.AuctionConfig auction;
    }

    struct PegParams {
        address asset;
        OracleHub.FeedConfig feed;
        uint256 feeInBps;
        uint256 feeOutBps;
        uint256 ceiling;
        uint256 minAssetPrice;
    }

    struct Params {
        address admin;
        address governor;
        address guardian;
        uint32 adminDelay;
        uint32 governorDelay;
        uint256 globalDebtCeiling;
        SurplusBuffer.DistributionConfig distribution;
        PegParams peg;
        MarketParams[] markets;
    }

    struct Protocol {
        AccessManager manager;
        OstleryDollar ostd;
        OracleHub oracle;
        SavingsVault savings;
        SurplusBuffer buffer;
        PositionLedger ledger;
        AuctionHouse auctionHouse;
        PegModule peg;
    }

    /// @param deployer Account that sends the calls. It ends up without any role.
    function _deployProtocol(Params memory params, address deployer) internal returns (Protocol memory p) {
        p.manager = new AccessManager(deployer);
        address authority = address(p.manager);

        // The token uses plain AccessControl. Making the manager its admin puts it behind the same delays.
        p.ostd = new OstleryDollar(authority);
        IOstleryDollar ostd = IOstleryDollar(address(p.ostd));
        p.oracle = new OracleHub(authority);
        p.savings = new SavingsVault(authority, IERC20(address(p.ostd)));
        p.buffer = new SurplusBuffer(authority, ostd, ISavingsVault(address(p.savings)));
        p.ledger = new PositionLedger(authority, ostd, IOracleHub(address(p.oracle)), address(p.buffer));
        p.auctionHouse = new AuctionHouse(
            authority,
            ostd,
            IOracleHub(address(p.oracle)),
            IPositionLedger(address(p.ledger)),
            ISurplusBuffer(address(p.buffer))
        );
        p.peg =
            new PegModule(authority, address(p.ostd), params.peg.asset, address(p.oracle), address(p.buffer));

        _wire(p);
        p.manager.grantRole(Roles.GOVERNOR, deployer, 0);
        _configure(p, params);
        _handOver(p.manager, params, deployer);
    }

    function _wire(Protocol memory p) private {
        AccessManager manager = p.manager;

        _grantTokenRole(p, p.ostd.MINTER_ROLE(), address(p.ledger));
        _grantTokenRole(p, p.ostd.BURNER_ROLE(), address(p.ledger));
        _grantTokenRole(p, p.ostd.MINTER_ROLE(), address(p.auctionHouse));
        _grantTokenRole(p, p.ostd.BURNER_ROLE(), address(p.auctionHouse));
        _grantTokenRole(p, p.ostd.MINTER_ROLE(), address(p.peg));
        _grantTokenRole(p, p.ostd.BURNER_ROLE(), address(p.peg));
        _grantTokenRole(p, p.ostd.BURNER_ROLE(), address(p.buffer));

        manager.grantRole(Roles.LEDGER, address(p.ledger), 0);
        manager.grantRole(Roles.AUCTION_HOUSE, address(p.auctionHouse), 0);
        manager.grantRole(Roles.SURPLUS_BUFFER, address(p.buffer), 0);
        _allow(manager, address(p.auctionHouse), AuctionHouse.start.selector, Roles.LEDGER);
        _allow(manager, address(p.ledger), PositionLedger.returnCollateral.selector, Roles.AUCTION_HOUSE);
        _allow(manager, address(p.buffer), SurplusBuffer.recordBadDebt.selector, Roles.AUCTION_HOUSE);
        _allow(manager, address(p.savings), SavingsVault.notifyReward.selector, Roles.SURPLUS_BUFFER);

        _allow(manager, address(p.ledger), MarketRegistry.listMarket.selector, Roles.GOVERNOR);
        _allow(manager, address(p.ledger), MarketRegistry.setMarketConfig.selector, Roles.GOVERNOR);
        _allow(manager, address(p.ledger), MarketRegistry.setGlobalDebtCeiling.selector, Roles.GOVERNOR);
        _allow(manager, address(p.oracle), OracleHub.setFeed.selector, Roles.GOVERNOR);
        _allow(manager, address(p.auctionHouse), AuctionHouse.setAuctionConfig.selector, Roles.GOVERNOR);
        _allow(manager, address(p.auctionHouse), AuctionHouse.unpause.selector, Roles.GOVERNOR);
        _allow(manager, address(p.buffer), SurplusBuffer.setDistributionConfig.selector, Roles.GOVERNOR);
        _allow(manager, address(p.peg), PegModule.setParams.selector, Roles.GOVERNOR);
        _allow(manager, address(p.peg), PegModule.unpause.selector, Roles.GOVERNOR);

        // the guardian can also cancel what the governor has scheduled
        manager.setRoleGuardian(Roles.GOVERNOR, Roles.GUARDIAN);
        _allow(manager, address(p.ledger), MarketRegistry.setBorrowPaused.selector, Roles.GUARDIAN);
        _allow(manager, address(p.auctionHouse), AuctionHouse.pause.selector, Roles.GUARDIAN);
        _allow(manager, address(p.peg), PegModule.pause.selector, Roles.GUARDIAN);

        // everything else, setAuctionHouse included, stays with ADMIN
        p.ledger.setAuctionHouse(p.auctionHouse);
    }

    function _configure(Protocol memory p, Params memory params) private {
        p.ledger.setGlobalDebtCeiling(params.globalDebtCeiling);
        p.buffer.setDistributionConfig(params.distribution);
        for (uint256 i; i < params.markets.length; ++i) {
            MarketParams memory m = params.markets[i];
            p.oracle.setFeed(m.collateral, m.feed);
            p.auctionHouse.setAuctionConfig(m.collateral, m.auction);
            p.ledger.listMarket(m.collateral, m.market);
        }
        PegParams memory peg = params.peg;
        p.oracle.setFeed(peg.asset, peg.feed);
        p.peg.setParams(peg.feeInBps, peg.feeOutBps, peg.ceiling, peg.minAssetPrice);
    }

    function _handOver(AccessManager manager, Params memory params, address deployer) private {
        manager.grantRole(Roles.GOVERNOR, params.governor, params.governorDelay);
        manager.grantRole(Roles.GUARDIAN, params.guardian, 0);
        manager.grantRole(Roles.ADMIN, params.admin, params.adminDelay);
        manager.renounceRole(Roles.GOVERNOR, deployer);
        manager.renounceRole(Roles.ADMIN, deployer);
    }

    function _grantTokenRole(Protocol memory p, bytes32 role, address module) private {
        p.manager.execute(address(p.ostd), abi.encodeCall(p.ostd.grantRole, (role, module)));
    }

    function _allow(AccessManager manager, address target, bytes4 selector, uint64 role) private {
        bytes4[] memory selectors = new bytes4[](1);
        selectors[0] = selector;
        manager.setTargetFunctionRole(target, selectors, role);
    }
}
