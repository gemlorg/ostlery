// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Script, console2} from "forge-std/Script.sol";
import {stdJson} from "forge-std/StdJson.sol";
import {AuctionHouse} from "../src/AuctionHouse.sol";
import {OracleHub} from "../src/OracleHub.sol";
import {SurplusBuffer} from "../src/SurplusBuffer.sol";
import {IPositionLedger} from "../src/interfaces/IPositionLedger.sol";
import {ProtocolDeployer} from "./ProtocolDeployer.sol";

/// CONFIG=script/config/<network>.json forge script script/Deploy.s.sol --rpc-url <url> --account <name> --broadcast
contract Deploy is Script, ProtocolDeployer {
    using stdJson for string;

    function run() external {
        Params memory params = _readParams(vm.readFile(vm.envString("CONFIG")));
        vm.startBroadcast();
        (, address deployer,) = vm.readCallers();
        Protocol memory p = _deployProtocol(params, deployer);
        vm.stopBroadcast();
        _writeDeployment(p);
    }

    function _readParams(string memory json) internal view returns (Params memory params) {
        params.admin = json.readAddress(".admin");
        params.governor = json.readAddress(".governor");
        params.guardian = json.readAddress(".guardian");
        require(
            params.admin != address(0) && params.governor != address(0) && params.guardian != address(0),
            "Deploy: fill in the config first"
        );
        params.adminDelay = uint32(json.readUint(".adminDelay"));
        params.governorDelay = uint32(json.readUint(".governorDelay"));
        params.globalDebtCeiling = json.readUint(".globalDebtCeiling");
        params.distribution = SurplusBuffer.DistributionConfig({
            treasury: json.readAddress(".distribution.treasury"),
            savingsShareBps: uint16(json.readUint(".distribution.savingsShareBps")),
            target: uint128(json.readUint(".distribution.target")),
            minDistribution: uint128(json.readUint(".distribution.minDistribution"))
        });
        params.peg = PegParams({
            asset: json.readAddress(".peg.asset"),
            feed: _readFeed(json, ".peg"),
            feeInBps: json.readUint(".peg.feeInBps"),
            feeOutBps: json.readUint(".peg.feeOutBps"),
            ceiling: json.readUint(".peg.ceiling"),
            minAssetPrice: json.readUint(".peg.minAssetPrice")
        });

        uint256 count;
        while (vm.keyExistsJson(json, _marketKey(count))) ++count;
        params.markets = new MarketParams[](count);
        for (uint256 i; i < count; ++i) {
            params.markets[i] = _readMarket(json, _marketKey(i));
        }
    }

    function _readMarket(string memory json, string memory key) private pure returns (MarketParams memory m) {
        m.collateral = json.readAddress(string.concat(key, ".collateral"));
        m.feed = _readFeed(json, key);
        m.market = IPositionLedger.MarketConfig({
            borrowLtvBps: uint16(json.readUint(string.concat(key, ".borrowLtvBps"))),
            liquidationLtvBps: uint16(json.readUint(string.concat(key, ".liquidationLtvBps"))),
            penaltyBps: uint16(json.readUint(string.concat(key, ".penaltyBps"))),
            feePerSecond: uint80(json.readUint(string.concat(key, ".feePerSecond"))),
            debtCeiling: uint128(json.readUint(string.concat(key, ".debtCeiling"))),
            minDebt: uint128(json.readUint(string.concat(key, ".minDebt"))),
            maxAuctionDebt: uint128(json.readUint(string.concat(key, ".maxAuctionDebt")))
        });
        m.auction = AuctionHouse.AuctionConfig({
            startBps: uint16(json.readUint(string.concat(key, ".auction.startBps"))),
            endBps: uint16(json.readUint(string.concat(key, ".auction.endBps"))),
            keeperShareBps: uint16(json.readUint(string.concat(key, ".auction.keeperShareBps"))),
            duration: uint32(json.readUint(string.concat(key, ".auction.duration")))
        });
    }

    function _readFeed(string memory json, string memory key)
        private
        pure
        returns (OracleHub.FeedConfig memory)
    {
        return OracleHub.FeedConfig({
            primary: json.readAddress(string.concat(key, ".feed.primary")),
            primaryHeartbeat: uint32(json.readUint(string.concat(key, ".feed.primaryHeartbeat"))),
            fallbackFeed: json.readAddress(string.concat(key, ".feed.fallback")),
            fallbackHeartbeat: uint32(json.readUint(string.concat(key, ".feed.fallbackHeartbeat"))),
            minPrice: uint128(json.readUint(string.concat(key, ".feed.minPrice"))),
            maxPrice: uint128(json.readUint(string.concat(key, ".feed.maxPrice")))
        });
    }

    function _marketKey(uint256 i) private pure returns (string memory) {
        return string.concat(".markets[", vm.toString(i), "]");
    }

    function _writeDeployment(Protocol memory p) internal {
        string memory o = "deployment";
        vm.serializeAddress(o, "manager", address(p.manager));
        vm.serializeAddress(o, "ostd", address(p.ostd));
        vm.serializeAddress(o, "oracle", address(p.oracle));
        vm.serializeAddress(o, "savings", address(p.savings));
        vm.serializeAddress(o, "buffer", address(p.buffer));
        vm.serializeAddress(o, "ledger", address(p.ledger));
        vm.serializeAddress(o, "auctionHouse", address(p.auctionHouse));
        string memory json = vm.serializeAddress(o, "peg", address(p.peg));
        string memory path = string.concat("deployments/", vm.toString(block.chainid), ".json");
        vm.writeJson(json, path);
        console2.log("addresses written to", path);
    }
}
