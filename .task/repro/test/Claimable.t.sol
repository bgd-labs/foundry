// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Math} from "../src/Math.sol";
import {Pool} from "../src/Pool.sol";

interface Vm {
    function assume(bool condition) external pure;
    function setArbitraryStorage(address target) external;
}

contract ClaimableTest {
    Vm constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    Pool pool;

    function setUp() public {
        pool = new Pool();
        vm.setArbitraryStorage(address(pool));
    }

    /// Smallest form: `max(v, 2) >= v` where `v` is scaled by a symbolic power of ten.
    function prove_maxOfScaledValue(uint256 amount, uint256 price, uint8 decimals) external pure {
        uint256 v = amount * price / 10 ** decimals;
        assert(Math.max(v, 2) >= v);
    }

    /// A claim always covers at least the position's value.
    function prove_claimable_coversValue(address owner) external view {
        uint256 claimable = pool.maxClaimable(owner);
        assert(claimable >= pool.positionValue(owner));
    }
}
