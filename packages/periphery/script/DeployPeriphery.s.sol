// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Script} from "forge-std/Script.sol";
import {stdJson} from "forge-std/StdJson.sol";
import {AuctionHouse} from "@ostlery/core/AuctionHouse.sol";
import {PegModule} from "@ostlery/core/PegModule.sol";
import {PositionLedger} from "@ostlery/core/PositionLedger.sol";
import {ISavingsVault} from "@ostlery/core/interfaces/ISavingsVault.sol";
import {OstleryRouter} from "../src/OstleryRouter.sol";
import {PositionLens} from "../src/PositionLens.sol";
import {IWETH9} from "../src/interfaces/IWETH9.sol";

/// Reads the core addresses written by packages/core/script/Deploy.s.sol for the same chain.
/// WETH=0x... forge script script/DeployPeriphery.s.sol --rpc-url <url> --account <name> --broadcast
contract DeployPeriphery is Script {
    using stdJson for string;

    function run() external {
        string memory file = string.concat("deployments/", vm.toString(block.chainid), ".json");
        string memory core = vm.readFile(string.concat("../core/", file));
        PositionLedger ledger = PositionLedger(core.readAddress(".ledger"));

        vm.startBroadcast();
        PositionLens lens = new PositionLens(ledger, AuctionHouse(core.readAddress(".auctionHouse")));
        OstleryRouter router = new OstleryRouter(
            ledger,
            PegModule(core.readAddress(".peg")),
            ISavingsVault(core.readAddress(".savings")),
            IWETH9(vm.envAddress("WETH"))
        );
        vm.stopBroadcast();

        vm.serializeAddress("periphery", "lens", address(lens));
        vm.writeJson(vm.serializeAddress("periphery", "router", address(router)), file);
    }
}
