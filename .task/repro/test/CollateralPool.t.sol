// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Vault} from "../src/Vault.sol";
import {CollateralPool, IPriceOracle} from "../src/CollateralPool.sol";

interface Vm {
    function assume(bool condition) external pure;
    function prank(address sender) external;
    function setArbitraryStorage(address target) external;
}

contract PriceOracle is IPriceOracle {
    uint256 public price;
}

contract CollateralPoolTest {
    Vm constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    Vault vault;
    PriceOracle oracle;
    CollateralPool pool;

    function setUp() public {
        vault = new Vault();
        oracle = new PriceOracle();
        pool = new CollateralPool(vault, oracle);
        vm.setArbitraryStorage(address(vault));
        vm.setArbitraryStorage(address(oracle));
        vm.setArbitraryStorage(address(pool));
    }

    /// Releasing part of a position that stays worth at least the minimum succeeds.
    function prove_release_aboveMinimum(address owner, uint256 shares) external {
        uint256 lockedShares = pool.locked(owner);
        vm.assume(shares < lockedShares);
        uint256 assets = vault.convertToAssets(lockedShares - shares);
        uint256 price = oracle.price();
        vm.assume(price != 0);
        (bool fits, uint256 product) = tryMul(assets, price);
        vm.assume(fits && product / 1e18 >= pool.minValue());

        vm.prank(owner);
        pool.release(shares);
        assert(pool.locked(owner) == lockedShares - shares);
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
