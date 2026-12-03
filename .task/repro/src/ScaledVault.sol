// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

/// Interest-bearing deposit token that stores balances scaled down by a growing liquidity index.
contract ScaledVault {
    error InsufficientBalance(uint256 balance, uint256 needed);

    uint256 internal constant RAY = 1e27;

    uint256 public liquidityIndex;
    mapping(address => uint256) public scaledBalanceOf;

    function ceilDiv(uint256 a, uint256 b) internal pure returns (uint256) {
        return a == 0 ? 0 : (a - 1) / b + 1;
    }

    /// Burns enough scaled balance, rounded up, to release `assets`.
    function withdraw(uint256 assets) external returns (uint256 scaled) {
        scaled = ceilDiv(assets * RAY, liquidityIndex);
        uint256 balance = scaledBalanceOf[msg.sender];
        if (scaled > balance) revert InsufficientBalance(balance, scaled);
        scaledBalanceOf[msg.sender] = balance - scaled;
    }
}
