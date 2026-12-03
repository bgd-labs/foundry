// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {CollateralVault, PriceFeed} from "../src/CollateralVault.sol";

interface Vm {
    function assume(bool condition) external pure;
    function setArbitraryStorage(address target) external;
}

contract MonotoneTest {
    Vm constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    CollateralVault vault;
    PriceFeed feed;

    function setUp() public {
        vault = new CollateralVault();
        feed = new PriceFeed();
        vm.setArbitraryStorage(address(vault));
        vm.setArbitraryStorage(address(feed));
    }

    /// Smallest form: a checked product is monotone in one factor. Both products are checked
    /// (Solidity 0.8), so a path that reaches the assertion has `x * p` and `y * p` in range.
    function prove_checkedProduct_monotone(uint256 x, uint256 y, uint256 p) external pure {
        vm.assume(x <= y);
        uint256 a = x * p;
        uint256 b = y * p;
        assert(a <= b);
    }

    /// A smaller balance is never worth more than a larger one (non-reverting calls only).
    function prove_positionValue_monotone(address less, address more) external view {
        vm.assume(address(vault.feed()) == address(feed));
        vm.assume(vault.balanceOf(less) <= vault.balanceOf(more));
        _assertOrdered(abi.encodeCall(vault.positionValue, (less)), abi.encodeCall(vault.positionValue, (more)));
    }

    /// Same, after the collateral-factor haircut.
    function prove_riskAdjustedValue_monotone(address less, address more) external view {
        vm.assume(address(vault.feed()) == address(feed));
        vm.assume(vault.balanceOf(less) <= vault.balanceOf(more));
        _assertOrdered(
            abi.encodeCall(vault.riskAdjustedValue, (less)),
            abi.encodeCall(vault.riskAdjustedValue, (more))
        );
    }

    function _assertOrdered(bytes memory callLess, bytes memory callMore) internal view {
        (bool okLess, bytes memory rLess) = address(vault).staticcall(callLess);
        (bool okMore, bytes memory rMore) = address(vault).staticcall(callMore);
        vm.assume(okLess && okMore);
        assert(abi.decode(rLess, (uint256)) <= abi.decode(rMore, (uint256)));
    }
}
