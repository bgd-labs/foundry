// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @notice A Solmate-style ERC20 whose pause flag lives at a fixed namespaced slot.
contract Token {
    // keccak256(abi.encode(uint256(keccak256("example.storage.Pausable")) - 1)) & ~bytes32(uint256(0xff))
    bytes32 private constant PAUSABLE_SLOT = 0xa3e3b4ec4185921ab97fb0b63fa723611427d58b84e74934d38363487f2cd600;

    uint256 public totalSupply;
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    error Paused();

    function paused() public view returns (bool p) {
        assembly {
            p := sload(PAUSABLE_SLOT)
        }
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        if (paused()) revert Paused();
        balanceOf[msg.sender] -= amount;
        unchecked {
            balanceOf[to] += amount;
        }
        return true;
    }
}
