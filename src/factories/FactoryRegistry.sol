// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.24;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {IFactoryRegistry} from "../interfaces/factories/IFactoryRegistry.sol";
import {EnumerableSet} from "@openzeppelin/contracts/utils/structs/EnumerableSet.sol";

/// @title TownSquare Factory Registry
/// @author Carter Carlson (@pegahcarter)
/// @notice Registry of the product types Voter can create gauges for. See IFactoryRegistry.
contract FactoryRegistry is IFactoryRegistry, Ownable {
    using EnumerableSet for EnumerableSet.AddressSet;

    /// @dev factory to create free and locked rewards for a managed veNFT
    address private _managedRewardsFactory;

    /// @inheritdoc IFactoryRegistry
    /// @dev Guarantees at least one usable product type: its path can never be unapproved
    address public immutable fallbackProductFactory;

    /// @dev Currently approved product factories
    EnumerableSet.AddressSet private _productFactories;

    struct FactoriesToProductFactory {
        address votingRewardsFactory;
        address gaugeFactory;
    }

    /// @dev Factories permanently tied to each product factory, kept after unapproval
    mapping(address productFactory => FactoriesToProductFactory factories) private _factoriesToProductFactory;

    /// @param _fallbackProductFactory Product factory (IProductFactory) approved permanently: it can never be unapproved
    /// @param _fallbackVotingRewardsFactory VotingRewardsFactory used for the fallback product's gauges
    /// @param _fallbackGaugeFactory Gauge factory used for the fallback product's gauges
    /// @param _initialManagedRewardsFactory Factory VotingEscrow uses to create managed veNFT rewards
    constructor(
        address _fallbackProductFactory,
        address _fallbackVotingRewardsFactory,
        address _fallbackGaugeFactory,
        address _initialManagedRewardsFactory
    ) Ownable(msg.sender) {
        fallbackProductFactory = _fallbackProductFactory;

        approve(_fallbackProductFactory, _fallbackVotingRewardsFactory, _fallbackGaugeFactory);
        setManagedRewardsFactory(_initialManagedRewardsFactory);
    }

    /// @inheritdoc IFactoryRegistry
    function approve(address productFactory, address votingRewardsFactory, address gaugeFactory) public onlyOwner {
        if (productFactory == address(0) || votingRewardsFactory == address(0) || gaugeFactory == address(0)) {
            revert ZeroAddress();
        }
        if (_productFactories.contains(productFactory)) revert PathAlreadyApproved();

        FactoriesToProductFactory memory usedFactories = _factoriesToProductFactory[productFactory];

        // If the productFactory *has not* been approved before, can approve any gauge/votingRewards factory
        // Only one check is sufficient
        if (usedFactories.votingRewardsFactory == address(0)) {
            _factoriesToProductFactory[productFactory] =
                FactoriesToProductFactory({votingRewardsFactory: votingRewardsFactory, gaugeFactory: gaugeFactory});
        } else {
            // If the productFactory *has* been approved before, can only approve the same used gauge/votingRewards factory to
            //     to maintain state within Voter
            if (
                votingRewardsFactory != usedFactories.votingRewardsFactory || gaugeFactory != usedFactories.gaugeFactory
            ) revert InvalidFactoriesToProductFactory();
        }

        _productFactories.add(productFactory);
        emit Approve(productFactory, votingRewardsFactory, gaugeFactory);
    }

    /// @inheritdoc IFactoryRegistry
    function unapprove(address productFactory) external onlyOwner {
        if (productFactory == fallbackProductFactory) revert FallbackFactory();
        if (!_productFactories.contains(productFactory)) revert PathNotApproved();
        _productFactories.remove(productFactory);
        (address votingRewardsFactory, address gaugeFactory) = factoriesToProductFactory(productFactory);
        emit Unapprove(productFactory, votingRewardsFactory, gaugeFactory);
    }

    /// @inheritdoc IFactoryRegistry
    function setManagedRewardsFactory(address _newManagedRewardsFactory) public onlyOwner {
        if (_newManagedRewardsFactory == _managedRewardsFactory) revert SameAddress();
        if (_newManagedRewardsFactory == address(0)) revert ZeroAddress();
        _managedRewardsFactory = _newManagedRewardsFactory;
        emit SetManagedRewardsFactory(_newManagedRewardsFactory);
    }

    /// @inheritdoc IFactoryRegistry
    function managedRewardsFactory() external view returns (address) {
        return _managedRewardsFactory;
    }

    /// @inheritdoc IFactoryRegistry
    function factoriesToProductFactory(address productFactory)
        public
        view
        returns (address votingRewardsFactory, address gaugeFactory)
    {
        FactoriesToProductFactory memory f = _factoriesToProductFactory[productFactory];
        votingRewardsFactory = f.votingRewardsFactory;
        gaugeFactory = f.gaugeFactory;
    }

    /// @inheritdoc IFactoryRegistry
    function productFactories() external view returns (address[] memory) {
        return _productFactories.values();
    }

    /// @inheritdoc IFactoryRegistry
    function isProductFactoryApproved(address productFactory) external view returns (bool) {
        return _productFactories.contains(productFactory);
    }

    /// @inheritdoc IFactoryRegistry
    function productFactoriesLength() external view returns (uint256) {
        return _productFactories.length();
    }
}
