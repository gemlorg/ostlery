// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";

/// @title Simple savings
/// @notice DEPRECATED: replaced by SavingsVault, do not deploy. first version of savings, fixed simple interest paid
///         out of a prefunded pot
/// @dev TODO: remove once nothing in the testnet scripts points at it
contract SimpleSavings is Ownable {
    using SafeERC20 for IERC20;

    struct Account {
        uint256 principal;
        uint256 interest;
        uint256 updatedAt;
    }

    uint256 public constant YEAR = 365 days;

    IERC20 public immutable ostd;
    uint256 public immutable rateBps; // per year, not compounding

    uint256 public totalPrincipal;
    mapping(address => Account) public accounts;

    event Deposit(address indexed user, uint256 amount);
    event Withdraw(address indexed user, uint256 principal, uint256 interest);

    constructor(IERC20 _ostd, uint256 _rateBps) Ownable(msg.sender) {
        require(_rateBps <= 2000, "SimpleSavings/rate-too-high");
        ostd = _ostd;
        rateBps = _rateBps;
    }

    function deposit(uint256 amount) external {
        _update(msg.sender);
        accounts[msg.sender].principal += amount;
        totalPrincipal += amount;
        ostd.safeTransferFrom(msg.sender, address(this), amount);
        emit Deposit(msg.sender, amount);
    }

    /// @notice withdraws everything. interest is paid only as far as the pot goes, the rest is forfeited
    function exit() external {
        _update(msg.sender);
        Account memory a = accounts[msg.sender];
        delete accounts[msg.sender];

        uint256 pot = ostd.balanceOf(address(this)) - totalPrincipal;
        uint256 paid = a.interest < pot ? a.interest : pot;
        totalPrincipal -= a.principal;
        ostd.safeTransfer(msg.sender, a.principal + paid);
        emit Withdraw(msg.sender, a.principal, paid);
    }

    /// @notice takes back what is left of the pot, never the deposits
    function sweep(address to) external onlyOwner {
        ostd.safeTransfer(to, ostd.balanceOf(address(this)) - totalPrincipal);
    }

    function _update(address user) internal {
        Account storage a = accounts[user];
        a.interest += a.principal * rateBps * (block.timestamp - a.updatedAt) / (10_000 * YEAR);
        a.updatedAt = block.timestamp;
    }
}
