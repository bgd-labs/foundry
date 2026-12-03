// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {FullMath} from "./FullMath.sol";

/// Minimal ERC4626-style share accounting: full-precision conversion with a virtual offset.
contract Vault {
    uint256 public totalAssets;
    uint256 public totalSupply;
    mapping(address => uint256) public balanceOf;

    function convertToAssets(uint256 shares) public view returns (uint256) {
        return FullMath.mulDiv(shares, totalAssets + 1, totalSupply + 1);
    }
}
