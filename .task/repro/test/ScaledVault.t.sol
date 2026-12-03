// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {ScaledVault} from "../src/ScaledVault.sol";

interface Vm {
    function assume(bool condition) external pure;
    function prank(address sender) external;
    function setArbitraryStorage(address target) external;
}

contract ScaledVaultTest {
    Vm constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    ScaledVault vault;

    function setUp() public {
        vault = new ScaledVault();
        vm.setArbitraryStorage(address(vault));
    }

    /// Withdrawing no more than the balance is worth never reverts with InsufficientBalance.
    function prove_withdraw_affordable(address owner, uint256 assets) external {
        uint256 index = vault.liquidityIndex();
        vm.assume(index != 0);
        vm.assume(assets <= type(uint256).max / 1e27);
        uint256 balance = vault.scaledBalanceOf(owner);
        (bool fits, uint256 worth) = tryMul(balance, index);
        vm.assume(fits && worth >= assets * 1e27);

        vm.prank(owner);
        uint256 scaled = vault.withdraw(assets);
        assert(scaled <= balance);
    }

    /// Mirrors OpenZeppelin `Math.tryMul`.
    function tryMul(uint256 a, uint256 b) internal pure returns (bool, uint256) {
        unchecked {
            if (a == 0) return (true, 0);
            uint256 c = a * b;
            if (c / a != b) return (false, 0);
            return (true, c);
        }
    }
}
