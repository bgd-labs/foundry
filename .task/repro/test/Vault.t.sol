// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {InterestToken, StaticWrapper, Vault} from "../src/Tokens.sol";

interface Vm {
    function assume(bool) external pure;
    function prank(address) external;
    function warp(uint256) external;
    function setArbitraryStorage(address) external;
}

contract VaultTest {
    Vm internal constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    struct Snapshot {
        uint256 holder;
        uint256 supply;
        uint256 backing;
        uint256 receiver;
        uint256 allowance;
        bool open;
    }

    InterestToken internal interestToken;
    StaticWrapper internal wrapper;
    Vault internal vault;

    function setUp() public {
        interestToken = new InterestToken();
        wrapper = new StaticWrapper(interestToken);
        vault = new Vault(wrapper);
        // Any balances, allowances, supplies and opening time.
        vm.setArbitraryStorage(address(interestToken));
        vm.setArbitraryStorage(address(wrapper));
        vm.setArbitraryStorage(address(vault));
    }

    /// A successful redeem burns exactly `shares` of the owner against as many wrapper shares, pays the receiver the
    /// interest tokens they are worth, leaves every other holder alone, only happens once withdrawals are open, and
    /// spends the caller's allowance.
    function prove_redeemInterest(
        address caller,
        uint256 shares,
        address receiver,
        address owner,
        address holder,
        uint32 timestamp
    ) external {
        vm.warp(timestamp);
        vm.assume(caller != address(vault));
        Snapshot memory before = _snapshot(holder, receiver, owner, caller);

        vm.prank(caller);
        (bool ok, bytes memory result) =
            address(vault).call(abi.encodeCall(vault.redeemInterest, (shares, receiver, owner)));
        vm.assume(ok);
        uint256 assets = abi.decode(result, (uint256));

        Snapshot memory actual = _snapshot(holder, receiver, owner, caller);
        assert(actual.holder == (holder == owner ? before.holder - shares : before.holder));
        assert(actual.supply == before.supply - shares);
        assert(actual.backing == before.backing - shares);
        // The token credits receivers unchecked, so the expected balance wraps the same way.
        unchecked {
            assert(actual.receiver == (receiver == address(wrapper) ? before.receiver : before.receiver + assets));
        }
        if (shares != 0) assert(before.open);
        if (caller != owner && before.allowance != type(uint256).max) {
            assert(actual.allowance == before.allowance - shares);
        }
    }

    function _snapshot(address holder, address receiver, address owner, address caller)
        internal
        view
        returns (Snapshot memory)
    {
        return Snapshot({
            holder: vault.balanceOf(holder),
            supply: vault.totalSupply(),
            backing: wrapper.balanceOf(address(vault)),
            receiver: interestToken.balanceOf(receiver),
            allowance: vault.allowance(owner, caller),
            open: vault.withdrawalsEnabled()
        });
    }
}
