// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

/// @notice Stores a token amount in 32 bits as `coefficient * 10^scale`: a 24-bit coefficient above an 8-bit
///         decimal scale. Amounts that cannot be stored exactly are rejected, so a stored cap always reads back as
///         the value the owner set.
library CompactAmount {
    error InexactAmount(uint256 amount);

    function toCompact(uint256 amount) internal pure returns (uint32) {
        uint256 coefficient = amount;
        uint256 scale;
        // Strip trailing decimal zeros until the coefficient fits in 24 bits (at most 71 iterations).
        while (coefficient >= 1 << 24) {
            if (coefficient % 10 != 0) revert InexactAmount(amount);
            coefficient /= 10;
            ++scale;
        }
        return uint32(coefficient << 8 | scale);
    }

    function fromCompact(uint32 compact) internal pure returns (uint256) {
        return uint256(compact >> 8) * 10 ** uint256(compact & 0xff);
    }
}

/// @notice Lending-market style risk configuration: the owner sets a supply cap and a borrow cap per market,
///         stored compactly side by side in one slot.
contract MarketConfig {
    struct Caps {
        uint32 supplyCap;
        uint32 borrowCap;
    }

    address public owner;
    mapping(uint256 marketId => Caps) internal _caps;
    mapping(address account => uint256) public balanceOf;

    event LimitsUpdated(uint256 indexed marketId, uint256 supplyCap, uint256 borrowCap);

    constructor() {
        owner = msg.sender;
    }

    function setLimits(uint256 marketId, uint256 supplyCap, uint256 borrowCap) external {
        require(msg.sender == owner, "unauthorized");
        _caps[marketId] = Caps(CompactAmount.toCompact(supplyCap), CompactAmount.toCompact(borrowCap));
        emit LimitsUpdated(marketId, supplyCap, borrowCap);
    }

    function caps(uint256 marketId) external view returns (uint256 supplyCap, uint256 borrowCap) {
        Caps memory c = _caps[marketId];
        return (CompactAmount.fromCompact(c.supplyCap), CompactAmount.fromCompact(c.borrowCap));
    }
}
