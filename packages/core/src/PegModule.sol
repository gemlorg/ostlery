// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {AccessManaged} from "@openzeppelin/contracts/access/manager/AccessManaged.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC20Metadata} from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";
import {IOracleHub} from "./interfaces/IOracleHub.sol";
import {IOstleryDollar} from "./interfaces/IOstleryDollar.sol";

/// @title Peg module
/// @notice swaps a reserve stablecoin for OSTD and back at 1:1, minus a fee
/// @dev one deployment per reserve asset
contract PegModule is AccessManaged, Pausable {
    using SafeERC20 for IERC20;

    uint256 public constant MAX_FEE_BPS = 100;
    uint256 internal constant BPS = 10_000;

    IOstleryDollar public immutable ostd;
    IERC20 public immutable asset;
    IOracleHub public immutable oracle;
    address public immutable surplusBuffer;
    uint256 public immutable scale; // asset units -> 1e18

    uint256 public feeInBps;
    uint256 public feeOutBps;
    uint256 public ceiling;
    uint256 public minAssetPrice; // swapIn closes below this, 1e18 = $1
    uint256 public outstanding; // OSTD issued here and not yet swapped back

    event SwapIn(address indexed from, address indexed to, uint256 assetIn, uint256 ostdOut);
    event SwapOut(address indexed from, address indexed to, uint256 assetOut, uint256 ostdIn);
    event ParamsSet(uint256 feeInBps, uint256 feeOutBps, uint256 ceiling, uint256 minAssetPrice);

    constructor(address authority_, address _ostd, address _asset, address _oracle, address _surplusBuffer)
        AccessManaged(authority_)
    {
        uint8 dec = IERC20Metadata(_asset).decimals();
        require(dec <= 18, "PegModule/decimals");
        ostd = IOstleryDollar(_ostd);
        asset = IERC20(_asset);
        oracle = IOracleHub(_oracle);
        surplusBuffer = _surplusBuffer;
        scale = 10 ** (18 - dec);
    }

    function setParams(uint256 _feeInBps, uint256 _feeOutBps, uint256 _ceiling, uint256 _minAssetPrice)
        external
        restricted
    {
        require(_feeInBps <= MAX_FEE_BPS && _feeOutBps <= MAX_FEE_BPS, "PegModule/fee-too-high");
        require(_minAssetPrice > 0 && _minAssetPrice <= 1e18, "PegModule/bad-min-price");
        feeInBps = _feeInBps;
        feeOutBps = _feeOutBps;
        ceiling = _ceiling;
        minAssetPrice = _minAssetPrice;
        emit ParamsSet(_feeInBps, _feeOutBps, _ceiling, _minAssetPrice);
    }

    function pause() external restricted {
        _pause();
    }

    function unpause() external restricted {
        _unpause();
    }

    /// @notice sell `assetIn` of the reserve asset for OSTD
    function swapIn(uint256 assetIn, address to) external whenNotPaused returns (uint256 ostdOut) {
        require(assetIn > 0, "PegModule/zero-amount");
        require(oracle.price(address(asset)) >= minAssetPrice, "PegModule/asset-depegged");
        uint256 gross = assetIn * scale;
        outstanding += gross;
        require(outstanding <= ceiling, "PegModule/ceiling");

        uint256 fee = gross * feeInBps / BPS;
        ostdOut = gross - fee;
        asset.safeTransferFrom(msg.sender, address(this), assetIn);
        ostd.mint(to, ostdOut);
        if (fee > 0) ostd.mint(surplusBuffer, fee);
        emit SwapIn(msg.sender, to, assetIn, ostdOut);
    }

    /// @notice buy exactly `assetOut` of the reserve asset. OSTD is burned from the caller, no approval needed
    function swapOut(uint256 assetOut, address to) external whenNotPaused returns (uint256 ostdIn) {
        require(assetOut > 0, "PegModule/zero-amount");
        uint256 gross = assetOut * scale;
        require(gross <= outstanding, "PegModule/insufficient-reserve");
        outstanding -= gross;

        uint256 fee = gross * feeOutBps / BPS;
        ostdIn = gross + fee;
        ostd.burn(msg.sender, ostdIn);
        if (fee > 0) ostd.mint(surplusBuffer, fee);
        asset.safeTransfer(to, assetOut);
        emit SwapOut(msg.sender, to, assetOut, ostdIn);
    }
}
