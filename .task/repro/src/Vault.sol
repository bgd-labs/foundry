// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @notice An owned vault whose state lives in an ERC-7201 namespace, as in OpenZeppelin's
///         upgradeable contracts.
contract Vault {
    /// @custom:storage-location erc7201:example.storage.Vault
    struct VaultStorage {
        address owner;
        uint256 cap;
    }

    // keccak256(abi.encode(uint256(keccak256("example.storage.Vault")) - 1)) & ~bytes32(uint256(0xff))
    bytes32 private constant VAULT_STORAGE_LOCATION =
        0x63a53815bfe44493ce6b602e02e6290b640027f8562f45263d0368a4174da300;

    error Unauthorized(address caller);

    event CapSet(uint256 cap);

    constructor(address owner_) {
        _getVaultStorage().owner = owner_;
    }

    function owner() external view returns (address) {
        return _getVaultStorage().owner;
    }

    function setCap(uint256 newCap) external {
        VaultStorage storage $ = _getVaultStorage();
        if (msg.sender != $.owner) revert Unauthorized(msg.sender);
        $.cap = newCap;
        emit CapSet(newCap);
    }

    function _getVaultStorage() private pure returns (VaultStorage storage $) {
        assembly {
            $.slot := VAULT_STORAGE_LOCATION
        }
    }
}
