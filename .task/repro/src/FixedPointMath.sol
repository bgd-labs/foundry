// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @notice Fixed-point helpers in the style of Solmate's `FixedPointMathLib`.
library FixedPointMath {
    error MulDivFailed();

    /// @dev Returns `x * y / denominator` rounded down, reverting on overflow or a zero denominator.
    function mulDivDown(uint256 x, uint256 y, uint256 denominator) internal pure returns (uint256 z) {
        if (denominator == 0 || (y != 0 && x > type(uint256).max / y)) revert MulDivFailed();
        z = x * y / denominator;
    }
}
