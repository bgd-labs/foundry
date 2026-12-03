// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {FullMath} from "../src/FullMath.sol";

/// The smallest form of the problem: no storage, no calls, one branch on a full-precision quotient.
contract MulDivZeroBranchTest {
    /// ERC4626-style conversion followed by an OpenZeppelin `tryMul`-style `a == 0` check.
    function prove_convertToAssets_zeroBranch(uint256 shares, uint256 totalAssets, uint256 totalSupply)
        external
        pure
    {
        uint256 assets = FullMath.mulDiv(shares, totalAssets + 1, totalSupply + 1);
        uint256 marker;
        if (assets == 0) marker = 1;
        assert(marker <= 1);
    }
}
