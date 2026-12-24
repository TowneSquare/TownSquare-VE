// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IGauge} from "./IGauge.sol";

/// @notice Gauge where users stake a receipt token (vault shares, LP tokens, ...) and earn emissions onchain,
///         pro rata to their stake over time.
interface IStakingGauge is IGauge {
    error NotAlive();
    error StakingTokenIsRewardToken();
    error InsufficientBalance();

    event Deposit(address indexed from, address indexed to, uint256 amount);
    event Withdraw(address indexed from, uint256 amount);
    event ClaimRewards(address indexed account, uint256 amount);

    /// @notice Token staked in this gauge; equal to target()
    function stakingToken() external view returns (address);

    /// @notice Total stakingToken staked
    function totalSupply() external view returns (uint256);

    /// @notice stakingToken staked by `account`
    function balanceOf(address account) external view returns (uint256);

    /// @notice Reward per staked token accrued up to lastUpdateTime, scaled by 1e18
    function rewardPerTokenStored() external view returns (uint256);

    /// @notice rewardPerTokenStored when `account` was last checkpointed
    function userRewardPerTokenPaid(address account) external view returns (uint256);

    /// @notice Rewards checkpointed for `account` but not yet claimed
    function rewards(address account) external view returns (uint256);

    /// @notice Current reward per staked token, scaled by 1e18
    function rewardPerToken() external view returns (uint256);

    /// @notice Rewards claimable by `account` right now
    function earned(address account) external view returns (uint256);

    /// @notice Stakes `amount` of the caller's stakingToken for the caller
    function deposit(uint256 amount) external;

    /// @notice Stakes `amount` of the caller's stakingToken for `recipient`
    /// @dev Reverts while the gauge is killed in Voter
    function deposit(uint256 amount, address recipient) external;

    /// @notice Unstakes `amount` and returns it to the caller. Works even while the gauge is killed.
    function withdraw(uint256 amount) external;

    /// @notice Claims the caller's accrued rewards
    function getReward() external;
}
