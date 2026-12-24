// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @notice Registry of the product types that can receive gauges. Each product type is a "path": a product factory
///         (IProductFactory: which targets exist) paired with the VotingRewardsFactory and gauge factory Voter uses
///         when it creates a gauge for one of its targets.
interface IFactoryRegistry {
    error FallbackFactory();
    error InvalidFactoriesToProductFactory();
    error PathAlreadyApproved();
    error PathNotApproved();
    error SameAddress();
    error ZeroAddress();

    event Approve(address indexed productFactory, address indexed votingRewardsFactory, address indexed gaugeFactory);
    event Unapprove(address indexed productFactory, address indexed votingRewardsFactory, address indexed gaugeFactory);
    event SetManagedRewardsFactory(address indexed _newRewardsFactory);

    /// @notice Approve a product type: Voter can then create gauges for the product factory's targets.
    ///         Cannot approve address(0) factories or a path that is already approved.
    ///         A product factory is tied to its votingRewardsFactory / gaugeFactory forever: if it is unapproved and
    ///         later re-approved, the same pair must be used, so existing gauges stay consistent with Voter state.
    ///         The same votingRewardsFactory / gaugeFactory may serve several product factories.
    /// @dev Callable by onlyOwner
    /// @param productFactory IProductFactory describing the product's targets
    /// @param votingRewardsFactory Factory for the voter incentive rewards of each new gauge
    /// @param gaugeFactory Factory deciding the gauge type (e.g. MerkleGaugeFactory, StakingGaugeFactory)
    function approve(address productFactory, address votingRewardsFactory, address gaugeFactory) external;

    /// @notice Unapprove a product type: no new gauges can be created for it. Existing gauges keep working.
    ///         Can only unapprove an approved path, and never the fallback path.
    /// @dev Callable by onlyOwner
    /// @param productFactory Product factory to unapprove
    function unapprove(address productFactory) external;

    /// @notice Product factory approved at deployment that can never be unapproved
    function fallbackProductFactory() external view returns (address);

    /// @notice Factory to create free and locked rewards for a managed veNFT
    function managedRewardsFactory() external view returns (address);

    /// @notice Set the managed rewards factory address
    /// @dev Callable by onlyOwner
    /// @param _newManagedRewardsFactory address of new managedRewardsFactory
    function setManagedRewardsFactory(address _newManagedRewardsFactory) external;

    /// @notice The votingRewardsFactory and gaugeFactory tied to `productFactory`.
    ///         Once set this never changes, and it is still returned after the product factory is unapproved.
    function factoriesToProductFactory(address productFactory)
        external
        view
        returns (address votingRewardsFactory, address gaugeFactory);

    /// @notice All currently approved product factories
    function productFactories() external view returns (address[] memory);

    /// @notice Whether `productFactory` is currently approved. Voter requires this to create a gauge.
    /// @param productFactory Product factory to check
    function isProductFactoryApproved(address productFactory) external view returns (bool);

    /// @notice Number of currently approved product factories
    function productFactoriesLength() external view returns (uint256);
}
