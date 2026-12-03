// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

/// Branchless helpers in the style of OpenZeppelin Contracts 5.x `Math`.
library Math {
    /// Returns `condition ? a : b` without a jump.
    function ternary(bool condition, uint256 a, uint256 b) internal pure returns (uint256) {
        unchecked {
            return b ^ ((a ^ b) * toUint(condition));
        }
    }

    function max(uint256 a, uint256 b) internal pure returns (uint256) {
        return ternary(a > b, a, b);
    }

    function toUint(bool b) internal pure returns (uint256 u) {
        assembly ("memory-safe") {
            u := iszero(iszero(b))
        }
    }
}
