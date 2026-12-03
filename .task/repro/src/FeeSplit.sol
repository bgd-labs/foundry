// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

/// Fee split for a payment router: a caller pays `grossAmount`, part of which is a
/// fee in basis points. The net repay is capped at `repayCap`; on a capped payment
/// the fee is charged on the capped amount.
library FeeSplit {
    uint256 internal constant BPS = 10_000;

    function split(uint256 grossAmount, uint256 repayCap, uint16 feeBps)
        internal
        pure
        returns (uint256 repay, uint256 fee)
    {
        repay = grossAmount * BPS / (BPS + feeBps);
        if (repay >= repayCap) {
            repay = repayCap;
        }
        fee = repay * feeBps / BPS;
    }

    /// The same split without the cap.
    function splitUncapped(uint256 grossAmount, uint16 feeBps)
        internal
        pure
        returns (uint256 repay, uint256 fee)
    {
        repay = grossAmount * BPS / (BPS + feeBps);
        fee = repay * feeBps / BPS;
    }
}
