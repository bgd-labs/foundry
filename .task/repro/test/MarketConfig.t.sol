// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {MarketConfig} from "../src/MarketConfig.sol";

interface Vm {
    function assume(bool) external pure;
}

contract MarketConfigTest {
    Vm internal constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    MarketConfig internal config;

    function setUp() public {
        config = new MarketConfig();
    }

    /// Setting caps never touches account balances.
    function prove_setLimits_balancesUnchanged(uint256 marketId, uint256 supplyCap, uint256 borrowCap, address who)
        external
    {
        uint256 before = config.balanceOf(who);
        config.setLimits(marketId, supplyCap, borrowCap);
        assert(config.balanceOf(who) == before);
    }
}
