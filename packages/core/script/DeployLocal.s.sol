// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {MockERC20} from "../test/mocks/MockERC20.sol";
import {MockFeed} from "../test/mocks/MockFeed.sol";
import {Deploy} from "./Deploy.s.sol";
import {LocalConfig} from "./LocalConfig.sol";

/// Deploys everything with mock tokens and feeds to a local anvil, and mints the sender some tokens to play with.
contract DeployLocal is Deploy {
    function deployLocal() external {
        require(block.chainid == 31_337, "DeployLocal: local chains only");
        vm.startBroadcast();
        (, address sender,) = vm.readCallers();

        LocalConfig.Tokens memory t;
        t.weth = address(new MockERC20("Wrapped Ether", "WETH", 18));
        t.wbtc = address(new MockERC20("Wrapped BTC", "WBTC", 8));
        t.usdc = address(new MockERC20("USD Coin", "USDC", 6));
        t.wethFeed = address(new MockFeed(8, 2000e8));
        t.wbtcFeed = address(new MockFeed(8, 60_000e8));
        t.usdcFeed = address(new MockFeed(8, 1e8));
        t.wethFallback = address(new MockFeed(18, 2000e18));
        MockERC20(t.weth).mint(sender, 1000e18);
        MockERC20(t.wbtc).mint(sender, 100e8);
        MockERC20(t.usdc).mint(sender, 10_000_000e6);

        // roles have to belong to someone else, the deployer renounces its own at the end
        Protocol memory p = _deployProtocol(
            LocalConfig.params(t, address(0xA11CE), address(0xA11CE), address(0xA11CE), address(0xBEEF)),
            sender
        );
        vm.stopBroadcast();

        _writeDeployment(p);
        string memory path = "deployments/31337.json";
        vm.writeJson(vm.toString(t.weth), path, ".weth");
        vm.writeJson(vm.toString(t.wethFeed), path, ".wethFeed");
        vm.writeJson(vm.toString(t.wethFallback), path, ".wethFallback");
        vm.writeJson(vm.toString(t.usdc), path, ".usdc");
    }
}
