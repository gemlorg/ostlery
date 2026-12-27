// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Test} from "forge-std/Test.sol";
import {SimpleSavings} from "../../src/deprecated/SimpleSavings.sol";
import {MockERC20} from "../mocks/MockERC20.sol";

contract SimpleSavingsTest is Test {
    function testInterest() public {
        MockERC20 token = new MockERC20("x", "x", 18);
        SimpleSavings s = new SimpleSavings(token, 500);
        token.mint(address(this), 1000e18);
        token.mint(address(s), 100e18);
        token.approve(address(s), 1000e18);
        s.deposit(1000e18);
        skip(365 days);
        s.exit();
        assertEq(token.balanceOf(address(this)), 1050e18);
    }
}
