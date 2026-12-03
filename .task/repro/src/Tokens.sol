// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

/// @notice Minimal ERC20 in the style of OpenZeppelin's: `_update` moves, mints and burns balances.
contract ERC20 {
    mapping(address account => uint256) public balanceOf;
    mapping(address owner => mapping(address spender => uint256)) public allowance;
    uint256 public totalSupply;

    error InsufficientBalance(address sender, uint256 balance, uint256 needed);
    error InsufficientAllowance(address spender, uint256 allowance, uint256 needed);
    error InvalidReceiver(address receiver);
    error InvalidSender(address sender);

    event Transfer(address indexed from, address indexed to, uint256 value);
    event Approval(address indexed owner, address indexed spender, uint256 value);

    function transfer(address to, uint256 value) public returns (bool) {
        _transfer(msg.sender, to, value);
        return true;
    }

    function transferFrom(address from, address to, uint256 value) public returns (bool) {
        _spendAllowance(from, msg.sender, value);
        _transfer(from, to, value);
        return true;
    }

    function approve(address spender, uint256 value) public returns (bool) {
        allowance[msg.sender][spender] = value;
        emit Approval(msg.sender, spender, value);
        return true;
    }

    function _transfer(address from, address to, uint256 value) internal {
        if (from == address(0)) revert InvalidSender(address(0));
        if (to == address(0)) revert InvalidReceiver(address(0));
        _update(from, to, value);
    }

    function _mint(address to, uint256 value) internal {
        if (to == address(0)) revert InvalidReceiver(address(0));
        _update(address(0), to, value);
    }

    function _burn(address from, uint256 value) internal {
        if (from == address(0)) revert InvalidSender(address(0));
        _update(from, address(0), value);
    }

    function _update(address from, address to, uint256 value) internal {
        if (from == address(0)) {
            totalSupply += value;
        } else {
            uint256 fromBalance = balanceOf[from];
            if (fromBalance < value) revert InsufficientBalance(from, fromBalance, value);
            unchecked {
                balanceOf[from] = fromBalance - value;
            }
        }
        if (to == address(0)) {
            unchecked {
                totalSupply -= value;
            }
        } else {
            unchecked {
                balanceOf[to] += value;
            }
        }
        emit Transfer(from, to, value);
    }

    function _spendAllowance(address owner, address spender, uint256 value) internal {
        uint256 current = allowance[owner][spender];
        if (current != type(uint256).max) {
            if (current < value) revert InsufficientAllowance(spender, current, value);
            unchecked {
                allowance[owner][spender] = current - value;
            }
        }
    }
}

/// @notice An interest-bearing token, e.g. a lending-pool deposit receipt. Balances are plain ERC20 here.
contract InterestToken is ERC20 {}

/// @notice A wrapper over an interest-bearing token. Shares redeem one-for-one here; a real static wrapper would
///         apply an exchange rate, which is not needed to reproduce the issue.
contract StaticWrapper is ERC20 {
    ERC20 public immutable interestToken;

    constructor(ERC20 interestToken_) {
        interestToken = interestToken_;
    }

    function previewRedeem(uint256 shares) public pure returns (uint256) {
        return shares;
    }

    /// Burns `shares` of `owner` and sends the interest tokens they are worth to `receiver`.
    function redeemInterest(uint256 shares, address receiver, address owner) external returns (uint256 assets) {
        assets = previewRedeem(shares);
        if (msg.sender != owner) _spendAllowance(owner, msg.sender, shares);
        _burn(owner, shares);
        interestToken.transfer(receiver, assets);
    }
}

/// @notice A pre-launch deposit vault: users deposit into the static wrapper through it and receive vault shares
///         one-for-one with the wrapper shares it holds. Once withdrawals open, shares redeem for the underlying
///         interest tokens.
contract Vault is ERC20 {
    StaticWrapper public immutable wrapper;
    uint48 public unlockTime;

    error RedeemExceedsMax(address owner, uint256 shares, uint256 max);

    event Withdraw(address indexed sender, address indexed receiver, address indexed owner, uint256 assets, uint256 shares);

    constructor(StaticWrapper wrapper_) {
        wrapper = wrapper_;
    }

    function withdrawalsEnabled() public view returns (bool) {
        return block.timestamp >= unlockTime;
    }

    function redeemInterest(uint256 shares, address receiver, address owner) external returns (uint256 assets) {
        uint256 maxShares = withdrawalsEnabled() ? balanceOf[owner] : 0;
        if (shares > maxShares) revert RedeemExceedsMax(owner, shares, maxShares);

        if (msg.sender != owner) _spendAllowance(owner, msg.sender, shares);
        _burn(owner, shares);

        assets = wrapper.redeemInterest(shares, receiver, address(this));

        emit Withdraw(msg.sender, receiver, owner, assets, shares);
    }
}
