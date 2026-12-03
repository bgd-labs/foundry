// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

/// @notice Current block timestamp as a uint48, reverting if it does not fit (like OpenZeppelin's `Time`).
library Clock {
    error TimestampOverflow();

    function now48() internal view returns (uint48) {
        if (block.timestamp > type(uint48).max) revert TimestampOverflow();
        return uint48(block.timestamp);
    }
}

/// @notice A delay that can change at a future timepoint: `effect | before | after` packed in 112 bits.
library DelayLib {
    type Delay is uint112;

    function unpack(Delay self) internal pure returns (uint32 before, uint32 after_, uint48 effect) {
        uint112 raw = Delay.unwrap(self);
        after_ = uint32(raw);
        before = uint32(raw >> 32);
        effect = uint48(raw >> 64);
    }

    function getFull(Delay self) internal view returns (uint32 current, uint32 pending, uint48 effect) {
        (uint32 before, uint32 after_, uint48 eff) = unpack(self);
        return eff <= Clock.now48() ? (after_, 0, 0) : (before, after_, eff);
    }

    function get(Delay self) internal view returns (uint32 current) {
        (current,,) = getFull(self);
    }
}

/// @notice A role-based access manager with delayed operations, modelled on the public OpenZeppelin
///         AccessManager: roles have an admin and a guardian, target functions are wired to roles, and scheduled
///         operations can be cancelled by their scheduler, an admin, or the guardian of the role they need.
///         Extension: a target may inherit from a parent target; the guardian of the role wired for the same
///         selector on an open parent may cancel too.
contract Manager {
    using DelayLib for DelayLib.Delay;

    uint64 public constant ADMIN_ROLE = type(uint64).min;
    uint64 public constant PUBLIC_ROLE = type(uint64).max;

    struct Access {
        uint48 since;
        DelayLib.Delay delay;
    }

    struct Role {
        mapping(address account => Access) members;
        uint64 admin;
        uint64 guardian;
        DelayLib.Delay grantDelay;
    }

    struct Target {
        mapping(bytes4 selector => uint64 roleId) allowedRoles;
        DelayLib.Delay adminDelay;
        bool closed;
    }

    struct Schedule {
        uint48 timepoint;
        uint32 nonce;
    }

    mapping(address target => Target) internal _targets;
    mapping(uint64 roleId => Role) internal _roles;
    mapping(bytes32 operationId => Schedule) internal _schedules;
    mapping(address target => address parent) internal _parents;

    error NotScheduled(bytes32 operationId);
    error UnauthorizedCancel(address sender, address caller, address target, bytes4 selector);

    event OperationCanceled(bytes32 indexed operationId, uint32 indexed nonce);

    // Views

    function getTargetFunctionRole(address target, bytes4 selector) public view returns (uint64) {
        return _targets[target].allowedRoles[selector];
    }

    function getTargetAdminDelay(address target) public view returns (uint32) {
        return _targets[target].adminDelay.get();
    }

    function isTargetClosed(address target) public view returns (bool) {
        return _targets[target].closed;
    }

    function getTargetParent(address target) public view returns (address) {
        return _parents[target];
    }

    function getRoleAdmin(uint64 roleId) public view returns (uint64) {
        return _roles[roleId].admin;
    }

    function getRoleGuardian(uint64 roleId) public view returns (uint64) {
        return _roles[roleId].guardian;
    }

    function getAccess(uint64 roleId, address account)
        public
        view
        returns (uint48 since, uint32 currentDelay, uint32 pendingDelay, uint48 effect)
    {
        Access storage access = _roles[roleId].members[account];
        since = access.since;
        (currentDelay, pendingDelay, effect) = access.delay.getFull();
    }

    function hasRole(uint64 roleId, address account) public view returns (bool isMember, uint32 executionDelay) {
        if (roleId == PUBLIC_ROLE) return (true, 0);
        (uint48 since, uint32 currentDelay,,) = getAccess(roleId, account);
        return (since != 0 && since <= Clock.now48(), currentDelay);
    }

    function getSchedule(bytes32 id) public view returns (uint48) {
        return _schedules[id].timepoint;
    }

    function hashOperation(address caller, address target, bytes calldata data) public pure returns (bytes32) {
        return keccak256(abi.encode(caller, target, data));
    }

    // Delayed operations

    function cancel(address caller, address target, bytes calldata data) external returns (uint32 nonce) {
        bytes4 selector = bytes4(data[0:4]);
        bytes32 operationId = hashOperation(caller, target, data);
        if (_schedules[operationId].timepoint == 0) {
            revert NotScheduled(operationId);
        } else if (!_canCancel(caller, target, data)) {
            revert UnauthorizedCancel(msg.sender, caller, target, selector);
        }
        delete _schedules[operationId].timepoint;
        nonce = _schedules[operationId].nonce;
        emit OperationCanceled(operationId, nonce);
    }

    // Placeholders for the manager's own restricted functions, so that their selectors exist.
    function labelRole(uint64, string calldata) external {}
    function setRoleAdmin(uint64, uint64) external {}
    function setRoleGuardian(uint64, uint64) external {}
    function setGrantDelay(uint64, uint32) external {}
    function setTargetAdminDelay(address, uint32) external {}
    function updateAuthority(address, address) external {}
    function setTargetClosed(address, bool) external {}
    function setTargetFunctionRole(address, bytes4[] calldata, uint64) external {}
    function setTargetParent(address, address) external {}
    function grantRole(uint64, address, uint32) external {}
    function revokeRole(uint64, address) external {}

    // Internals

    function _canCancel(address caller, address target, bytes calldata data) internal view returns (bool) {
        if (_baseCanCancel(caller, target, data)) return true;

        uint64 roleId = _parentFunctionRole(target, bytes4(data[0:4]));
        if (roleId == ADMIN_ROLE) return false;
        (bool isGuardian,) = hasRole(getRoleGuardian(roleId), msg.sender);
        return isGuardian;
    }

    function _baseCanCancel(address caller, address target, bytes calldata data) internal view returns (bool) {
        if (caller == msg.sender) return true;

        (bool isAdmin,) = hasRole(ADMIN_ROLE, msg.sender);
        (bool isGuardian,) = hasRole(getRoleGuardian(getTargetFunctionRole(target, bytes4(data[0:4]))), msg.sender);
        if (isAdmin || isGuardian) return true;

        if (target == address(this)) {
            (bool adminRestricted, uint64 roleId,) = _getAdminRestrictions(data);
            if (adminRestricted && roleId != ADMIN_ROLE) {
                (bool inRole,) = hasRole(roleId, msg.sender);
                return inRole;
            }
        }
        return false;
    }

    /// @dev The role wired for `selector` on the target's open parent, or `ADMIN_ROLE` without one.
    function _parentFunctionRole(address target, bytes4 selector) internal view returns (uint64) {
        address parent = getTargetParent(target);
        if (parent == address(0) || isTargetClosed(parent)) return ADMIN_ROLE;
        return getTargetFunctionRole(parent, selector);
    }

    function _getAdminRestrictions(bytes calldata data)
        internal
        view
        returns (bool adminRestricted, uint64 roleAdminId, uint32 executionDelay)
    {
        if (data.length < 4) return (false, 0, 0);
        bytes4 selector = bytes4(data[0:4]);

        if (
            selector == this.labelRole.selector || selector == this.setRoleAdmin.selector
                || selector == this.setRoleGuardian.selector || selector == this.setGrantDelay.selector
                || selector == this.setTargetAdminDelay.selector
        ) return (true, ADMIN_ROLE, 0);

        if (
            selector == this.updateAuthority.selector || selector == this.setTargetClosed.selector
                || selector == this.setTargetFunctionRole.selector || selector == this.setTargetParent.selector
        ) {
            address target = abi.decode(data[0x04:0x24], (address));
            return (true, ADMIN_ROLE, getTargetAdminDelay(target));
        }

        if (selector == this.grantRole.selector || selector == this.revokeRole.selector) {
            uint64 roleId = abi.decode(data[0x04:0x24], (uint64));
            return (true, getRoleAdmin(roleId), 0);
        }

        return (false, getTargetFunctionRole(address(this), selector), 0);
    }
}
