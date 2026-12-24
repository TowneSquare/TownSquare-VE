// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @notice A product type that can receive gauge emissions (lending pools, vaults, ...).
/// @dev Each product type is one IProductFactory approved in the FactoryRegistry together with the
///      VotingRewardsFactory and GaugeFactory used for its gauges. New products are added by approving a new
///      (productFactory, votingRewardsFactory, gaugeFactory) set; Voter and VotingEscrow are unchanged.
///      FactoryRegistry calls these "product factories" for historical reasons.
interface IProductFactory {
    /// @notice Identifier of the product type, e.g. keccak256("LENDING") or keccak256("VAULT")
    function productType() external view returns (bytes32);

    /// @notice True if `id` names a target that may get a gauge created by anyone (the governor may bypass this)
    function isTarget(uint256 id) external view returns (bool);

    /// @notice The address a gauge for `id` is attached to (voted on in Voter); address(0) if unknown
    function getTarget(uint256 id) external view returns (address);
}
