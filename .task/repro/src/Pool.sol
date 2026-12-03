// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Math} from "./Math.sol";

/// A pool that values positions at `balance * price / 10**decimals` and lets a claimant
/// take at least a small minimum value, so dust positions can still be cleared.
contract Pool {
    uint256 public constant MIN_CLAIM_VALUE = 2;

    uint256 public price;
    uint8 public decimals;

    mapping(address => uint256) public balanceOf;

    function positionValue(address owner) public view returns (uint256) {
        return balanceOf[owner] * price / 10 ** decimals;
    }

    function maxClaimable(address owner) external view returns (uint256) {
        return Math.max(positionValue(owner), MIN_CLAIM_VALUE);
    }
}
