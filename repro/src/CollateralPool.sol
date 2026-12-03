// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Vault} from "./Vault.sol";

interface IPriceOracle {
    function price() external view returns (uint256);
}

/// Locks vault shares as collateral; a position may only be released while it stays above `minValue`.
contract CollateralPool {
    error BelowMinimum(uint256 minimum, uint256 value);

    Vault public immutable vault;
    IPriceOracle public immutable oracle;
    uint256 public minValue;
    mapping(address => uint256) public locked;

    constructor(Vault vault_, IPriceOracle oracle_) {
        vault = vault_;
        oracle = oracle_;
    }

    function valueOf(uint256 shares) public view returns (uint256) {
        return vault.convertToAssets(shares) * oracle.price() / 1e18;
    }

    function release(uint256 shares) external {
        uint256 remaining = locked[msg.sender] - shares;
        uint256 value = valueOf(remaining);
        if (remaining != 0 && value < minValue) revert BelowMinimum(minValue, value);
        locked[msg.sender] = remaining;
    }
}
