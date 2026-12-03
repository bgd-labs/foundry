// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {FeeSplit} from "../src/FeeSplit.sol";

/// Overflow panics count as reverts, not failures, in `forge test --symbolic`, so these tests
/// have no failing path at all. They must still decide whether the `repay * feeBps`
/// overflow branch is reachable, and it is not: once `grossAmount * BPS` fits,
/// `repay <= grossAmount * BPS / (BPS + fee)`, so
/// `repay * fee <= repay * (BPS + fee) <= grossAmount * BPS < 2**256`.
/// Expected result: PASS for both.
contract FeeSplitTest {
    /// Shape found in the wild: the fee is charged on `repayCap` when the cap applies.
    function check_split(uint256 grossAmount, uint256 repayCap, uint16 feeBps)
        external
        pure
        returns (uint256 repay, uint256 fee)
    {
        return FeeSplit.split(grossAmount, repayCap, feeBps);
    }

    /// Simpler variant without the cap: the fee is charged on the quotient itself.
    function check_splitUncapped(uint256 grossAmount, uint16 feeBps)
        external
        pure
        returns (uint256 repay, uint256 fee)
    {
        return FeeSplit.splitUncapped(grossAmount, feeBps);
    }
}
