// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Manager} from "../src/Manager.sol";

interface Vm {
    function assume(bool) external pure;
    function prank(address) external;
    function setArbitraryStorage(address) external;
}

contract ManagerTest {
    Vm internal constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    Manager internal manager;

    function setUp() public {
        manager = new Manager();
        // Start from an arbitrary state of the manager: any roles, wiring, parents and schedules.
        vm.setArbitraryStorage(address(manager));
    }

    /// The guardian of the role wired for the selector on the target's open parent can cancel a scheduled call.
    function prove_cancel_byParentGuardian(address sender, address caller, address target, bytes4 selector, uint256 arg)
        external
    {
        bytes memory data = abi.encodeWithSelector(selector, arg);
        bytes32 operationId = manager.hashOperation(caller, target, data);
        vm.assume(manager.getSchedule(operationId) != 0);
        _assumeDecodable(target, selector, arg);

        uint64 parentRole = _parentRole(target, selector);
        vm.assume(parentRole != manager.ADMIN_ROLE());
        (bool isGuardian,) = manager.hasRole(manager.getRoleGuardian(parentRole), sender);
        vm.assume(isGuardian);

        vm.prank(sender);
        manager.cancel(caller, target, data);

        assert(manager.getSchedule(operationId) == 0);
    }

    /// The whole cancel rule in one property: a scheduled call is cancelled exactly when the sender is its
    /// scheduler, an admin, the guardian of the role wired on the target or on its open parent or, for a grant or
    /// revoke scheduled on the manager, a member of that role's admin.
    function prove_cancel_iffAuthorized(address sender, address caller, address target, bytes4 selector, uint256 arg)
        external
    {
        bytes memory data = abi.encodeWithSelector(selector, arg);
        bytes32 operationId = manager.hashOperation(caller, target, data);
        vm.assume(manager.getSchedule(operationId) != 0);
        _assumeDecodable(target, selector, arg);

        (bool isAdmin,) = manager.hasRole(manager.ADMIN_ROLE(), sender);
        (bool isGuardian,) =
            manager.hasRole(manager.getRoleGuardian(manager.getTargetFunctionRole(target, selector)), sender);
        bool allowed = sender == caller || isAdmin || isGuardian;
        uint64 parentRole = _parentRole(target, selector);
        if (parentRole != manager.ADMIN_ROLE()) {
            (bool isParentGuardian,) = manager.hasRole(manager.getRoleGuardian(parentRole), sender);
            allowed = allowed || isParentGuardian;
        }
        if (
            target == address(manager)
                && (selector == manager.grantRole.selector || selector == manager.revokeRole.selector)
        ) {
            uint64 roleAdmin = manager.getRoleAdmin(uint64(arg));
            if (roleAdmin != manager.ADMIN_ROLE()) {
                (bool isRoleAdmin,) = manager.hasRole(roleAdmin, sender);
                allowed = allowed || isRoleAdmin;
            }
        }

        vm.prank(sender);
        (bool ok,) = address(manager).call(abi.encodeCall(manager.cancel, (caller, target, data)));
        assert(ok == allowed);
        if (ok) assert(manager.getSchedule(operationId) == 0);
    }

    /// Nobody else can cancel: a sender that is not the scheduler, not an admin, not the guardian of the role wired
    /// on the target or on its open parent and, for a grant or revoke scheduled on the manager, not a member of that
    /// role's admin, reverts with `UnauthorizedCancel`.
    function prove_cancel_revertUnauthorized(
        address sender,
        address caller,
        address target,
        bytes4 selector,
        uint256 arg
    ) external {
        bytes memory data = abi.encodeWithSelector(selector, arg);
        vm.assume(manager.getSchedule(manager.hashOperation(caller, target, data)) != 0);
        _assumeDecodable(target, selector, arg);
        vm.assume(sender != caller);

        (bool isAdmin,) = manager.hasRole(manager.ADMIN_ROLE(), sender);
        (bool isGuardian,) =
            manager.hasRole(manager.getRoleGuardian(manager.getTargetFunctionRole(target, selector)), sender);
        vm.assume(!isAdmin && !isGuardian);
        uint64 parentRole = _parentRole(target, selector);
        if (parentRole != manager.ADMIN_ROLE()) {
            (bool isParentGuardian,) = manager.hasRole(manager.getRoleGuardian(parentRole), sender);
            vm.assume(!isParentGuardian);
        }
        if (
            target == address(manager)
                && (selector == manager.grantRole.selector || selector == manager.revokeRole.selector)
        ) {
            (bool isRoleAdmin,) = manager.hasRole(manager.getRoleAdmin(uint64(arg)), sender);
            vm.assume(!isRoleAdmin);
        }

        vm.prank(sender);
        (bool ok, bytes memory result) = address(manager).call(abi.encodeCall(manager.cancel, (caller, target, data)));
        assert(!ok);
        assert(
            keccak256(result)
                == keccak256(abi.encodeWithSelector(Manager.UnauthorizedCancel.selector, sender, caller, target, selector))
        );
    }

    /// The manager decodes the first argument of its own restricted functions; keep it decodable.
    function _assumeDecodable(address target, bytes4 selector, uint256 arg) internal view {
        if (target != address(manager)) return;
        if (
            selector == manager.updateAuthority.selector || selector == manager.setTargetClosed.selector
                || selector == manager.setTargetFunctionRole.selector || selector == manager.setTargetParent.selector
        ) vm.assume(arg <= type(uint160).max);
        if (selector == manager.grantRole.selector || selector == manager.revokeRole.selector) {
            vm.assume(arg <= type(uint64).max);
        }
    }

    function _parentRole(address target, bytes4 selector) internal view returns (uint64) {
        address parent = manager.getTargetParent(target);
        if (parent == address(0) || manager.isTargetClosed(parent)) return manager.ADMIN_ROLE();
        return manager.getTargetFunctionRole(parent, selector);
    }
}
