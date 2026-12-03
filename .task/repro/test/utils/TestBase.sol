// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface Vm {
    function assume(bool condition) external pure;
    function expectRevert(bytes calldata revertData) external;
    function load(address target, bytes32 slot) external view returns (bytes32 data);
    function prank(address msgSender) external;
    function setArbitraryStorage(address target) external;
}

/// @notice A minimal stand-in for forge-std's `Test`.
abstract contract TestBase {
    Vm internal constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    /// Ghost bookkeeping kept in the test contract. Any two-level mapping in the test contract's
    /// storage layout has the same effect; forge-std's `Test` carries one in `StdStorage`.
    mapping(address owner => mapping(address spender => uint256)) internal ghostAllowance;
}
