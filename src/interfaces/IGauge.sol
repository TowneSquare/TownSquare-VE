// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @notice The product-neutral surface Voter uses on every gauge type.
interface IGauge {
    /// @notice Token emitted to the gauge by Voter (TOWN)
    function rewardToken() external view returns (address);

    /// @notice Voter that funds this gauge
    function voter() external view returns (address);

    /// @notice Factory that created this gauge
    function gaugeFactory() external view returns (address);

    /// @notice What this gauge rewards (lending pool, vault, ...)
    function target() external view returns (address);

    /// @notice Timestamp at which the current reward period ends
    function periodFinish() external view returns (uint256);

    /// @notice rewardToken still to be streamed in the current period
    function left() external view returns (uint256);

    /// @notice Pulls `amount` rewardToken from Voter and streams it until the end of the epoch
    /// @dev Only callable by Voter
    function notifyRewardAmount(uint256 amount) external;

    /// @notice Pulls `amount` rewardToken from the caller and streams it until the end of the epoch
    /// @dev Only callable by the gauge factory's notifyAdmin
    function notifyRewardWithoutClaim(uint256 amount) external;
}
