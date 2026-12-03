// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Token} from "../src/Token.sol";
import {TestBase} from "./utils/TestBase.sol";

contract TokenSpecTest is TestBase {
    Token internal token;

    function setUp() public {
        token = new Token();
        vm.setArbitraryStorage(address(token));
    }

    /// A transfer of a paused token reverts.
    function prove_transfer_revertPaused(address from, address to, uint256 amount) external {
        vm.assume(token.paused());
        vm.prank(from);
        vm.expectRevert(abi.encodeWithSelector(Token.Paused.selector));
        token.transfer(to, amount);
    }
}
