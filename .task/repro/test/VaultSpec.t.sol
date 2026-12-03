// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Vault} from "../src/Vault.sol";
import {TestBase} from "./utils/TestBase.sol";

contract VaultSpecTest is TestBase {
    // The ERC-7201 namespace of the vault: slot 0 is the owner.
    bytes32 internal constant VAULT_STORAGE_LOCATION = 0x63a53815bfe44493ce6b602e02e6290b640027f8562f45263d0368a4174da300;

    Vault internal vault;

    function setUp() public {
        vault = new Vault(address(this));
        vm.setArbitraryStorage(address(vault));
    }

    /// Only the owner can set the cap.
    function prove_setCap_revertUnauthorized(address caller, uint256 newCap) external {
        address owner = address(uint160(uint256(vm.load(address(vault), VAULT_STORAGE_LOCATION))));
        vm.assume(caller != owner);

        vm.prank(caller);
        vm.expectRevert(abi.encodeWithSelector(Vault.Unauthorized.selector, caller));
        vault.setCap(newCap);
    }
}
