// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {WETH} from "solady/tokens/WETH.sol";
import {BaseTest} from "@ostlery/core-test/utils/BaseTest.sol";
import {MockERC20} from "@ostlery/core-test/mocks/MockERC20.sol";
import {ISavingsVault} from "@ostlery/core/interfaces/ISavingsVault.sol";
import {OstleryRouter} from "../src/OstleryRouter.sol";
import {IWETH9} from "../src/interfaces/IWETH9.sol";

contract OstleryRouterTest is BaseTest {
    OstleryRouter internal router;

    function setUp() public override {
        super.setUp();
        // the mock keeps its address, only the code becomes a real WETH
        vm.etch(address(weth), address(new WETH()).code);
        router = new OstleryRouter(ledger, peg, ISavingsVault(address(savings)), IWETH9(address(weth)));
        vm.deal(alice, 100 ether);
    }

    function _assertRouterEmpty() internal view {
        assertEq(address(router).balance, 0);
        assertEq(weth.balanceOf(address(router)), 0);
        assertEq(wbtc.balanceOf(address(router)), 0);
        assertEq(usdc.balanceOf(address(router)), 0);
        assertEq(ostd.balanceOf(address(router)), 0);
    }

    function test_EtherRoundTrip() public {
        vm.prank(alice);
        uint256 id = router.openAndBorrowWithEther{value: 10 ether}(5000e18);
        assertEq(ledger.ownerOf(id), alice);
        assertEq(ostd.balanceOf(alice), 5000e18);

        _skip(100 days);
        _fund(alice, 1000e18);
        vm.startPrank(alice);
        ledger.approve(address(router), id);
        ostd.approve(address(router), type(uint256).max);
        router.repayAndWithdrawEther(id, type(uint256).max, 10 ether);
        vm.stopPrank();
        assertEq(alice.balance, 100 ether);
        assertEq(ledger.debtOf(id), 0);
        _assertRouterEmpty();
    }

    function test_OpenAndBorrowToken() public {
        wbtc.mint(alice, 1e8);
        vm.startPrank(alice);
        wbtc.approve(address(router), 1e8);
        uint256 id = router.openAndBorrow(address(wbtc), 1e8, 20_000e18);
        vm.stopPrank();
        assertEq(ledger.getPosition(id).collateralAmount, 1e8);
        assertEq(ostd.balanceOf(alice), 20_000e18);
        _assertRouterEmpty();
    }

    function test_StrangerCannotUseTheRoutersApproval() public {
        vm.startPrank(alice);
        uint256 id = router.openAndBorrowWithEther{value: 10 ether}(5000e18);
        ledger.setApprovalForAll(address(router), true);
        vm.stopPrank();

        vm.startPrank(bob);
        vm.expectRevert(abi.encodeWithSelector(OstleryRouter.NotAuthorized.selector, id));
        router.repayAndWithdraw(id, 0, 1 ether);
        vm.expectRevert(abi.encodeWithSelector(OstleryRouter.NotAuthorized.selector, id));
        router.repayAndWithdrawEther(id, 0, 1 ether);
        vm.stopPrank();
    }

    function test_RepayWithPermitSurvivesFrontrunning() public {
        (address carol, uint256 key) = makeAddrAndKey("carol");
        vm.deal(carol, 10 ether);
        vm.startPrank(carol);
        uint256 id = router.openAndBorrowWithEther{value: 10 ether}(5000e18);
        ledger.approve(address(router), id);
        vm.stopPrank();

        bytes32 structHash = keccak256(
            abi.encode(
                keccak256(
                    "Permit(address owner,address spender,uint256 value,uint256 nonce,uint256 deadline)"
                ),
                carol,
                address(router),
                2000e18,
                0,
                block.timestamp
            )
        );
        (uint8 v, bytes32 r, bytes32 s) =
            vm.sign(key, keccak256(abi.encodePacked("\x19\x01", ostd.DOMAIN_SEPARATOR(), structHash)));
        ostd.permit(carol, address(router), 2000e18, block.timestamp, v, r, s);

        vm.prank(carol);
        router.repayAndWithdrawWithPermit(
            id, 2000e18, 1 ether, OstleryRouter.Permit(2000e18, block.timestamp, v, r, s)
        );
        assertEq(ledger.debtOf(id), 3000e18);
        assertEq(MockERC20(address(weth)).balanceOf(carol), 1 ether);
    }

    function test_SwapAndSave() public {
        usdc.mint(alice, 1000e6);
        vm.startPrank(alice);
        usdc.approve(address(router), 1000e6);
        vm.expectRevert(abi.encodeWithSelector(OstleryRouter.InsufficientShares.selector, 999e24, 1000e24));
        router.swapAndSave(1000e6, 1000e24);
        router.swapAndSave(1000e6, 999e24);
        vm.stopPrank();
        assertEq(savings.maxWithdraw(alice), 999e18);
        _assertRouterEmpty();
    }

    function test_PlainEtherIsRejected() public {
        vm.prank(alice);
        (bool ok,) = address(router).call{value: 1}("");
        assertFalse(ok);
    }
}
