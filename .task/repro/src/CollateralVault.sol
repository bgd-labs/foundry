// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

/// Minimal price feed: the price of one whole collateral token, in value units.
contract PriceFeed {
    uint256 public price;
}

/// Values collateral positions at an oracle price and scales them by a collateral factor,
/// the usual lending-market valuation (`amount * price / 10**decimals * collateralFactorBps / BPS`).
contract CollateralVault {
    uint256 public constant BPS = 10_000;
    uint256 public constant UNIT = 1e18;

    PriceFeed public feed;
    uint16 public collateralFactorBps;

    mapping(address => uint256) public balanceOf;

    function positionValue(address owner) public view returns (uint256) {
        return balanceOf[owner] * feed.price() / UNIT;
    }

    function riskAdjustedValue(address owner) external view returns (uint256) {
        return positionValue(owner) * collateralFactorBps / BPS;
    }
}
