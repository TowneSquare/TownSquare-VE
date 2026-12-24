// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IGaugeFactory {
    error NotAuthorized();
    error ZeroAddress();

    event SetNotifyAdmin(address indexed notifyAdmin);

    /// @notice Administrator that can call `notifyRewardWithoutClaim` on gauges
    function notifyAdmin() external view returns (address);

    /// @notice Set notifyAdmin value on gauge factory
    /// @param _admin New administrator that will be able to call `notifyRewardWithoutClaim` on gauges.
    function setNotifyAdmin(address _admin) external;

    /// @notice Creates a gauge for `target`. Called by Voter, which becomes the gauge's voter.
    /// @param target Address the gauge rewards (lending pool, vault, ...)
    /// @param rewardToken Token emitted to the gauge (TOWN)
    function createGauge(address target, address rewardToken) external returns (address gauge);
}
