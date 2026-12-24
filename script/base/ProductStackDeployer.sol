// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.24;

import {Script} from "forge-std/Script.sol";

import {FactoryRegistry} from "../../src/factories/FactoryRegistry.sol";
import {VotingRewardsFactory} from "../../src/factories/VotingRewardsFactory.sol";
import {ManagedRewardsFactory} from "../../src/factories/ManagedRewardsFactory.sol";
import {LendingProductFactory} from "../../src/factories/LendingProductFactory.sol";
import {AllowlistProductFactory} from "../../src/factories/AllowlistProductFactory.sol";
import {MerkleGaugeFactory} from "../../src/factories/MerkleGaugeFactory.sol";
import {StakingGaugeFactory} from "../../src/factories/StakingGaugeFactory.sol";
import {GaugeIds} from "../../src/libraries/GaugeIds.sol";

/// @notice Deploys the product / gauge factories and registers them in a FactoryRegistry:
///           LENDING -> LendingProductFactory + MerkleGaugeFactory (COLLATERAL 40% / BORROW 60%)
///           VAULT   -> AllowlistProductFactory + StakingGaugeFactory (stake vault shares)
///           RWA     -> AllowlistProductFactory + MerkleGaugeFactory (HOLDERS 100%)
///         Adding another product later = deploy its product factory (or another AllowlistProductFactory) and call
///         registry.approve(productFactory, votingRewardsFactory, gaugeFactory). No Voter / VotingEscrow redeploy.
/// @dev Must be called while broadcasting as the deployer: FactoryRegistry's owner is its constructor's caller.
abstract contract ProductStackDeployer is Script {
    uint256 internal constant LENDING_COLLATERAL_BPS = 4_000;
    uint256 internal constant LENDING_BORROW_BPS = 6_000;
    uint256 internal constant RWA_HOLDERS_BPS = 10_000;

    struct ProductStack {
        address factoryRegistry;
        address votingRewardsFactory;
        address managedRewardsFactory;
        address lendingProductFactory;
        address lendingGaugeFactory;
        address vaultProductFactory;
        address stakingGaugeFactory;
        address rwaProductFactory;
        address rwaGaugeFactory;
    }

    /// @notice Deploys a new FactoryRegistry with LENDING as its fallback path, plus VAULT and RWA
    /// @param loanController LoanController behind the lending pools (address(0) disables lending targets)
    /// @param productOwner Owner of the VAULT and RWA allowlists
    function _deployProductStack(address loanController, address productOwner)
        internal
        returns (ProductStack memory s)
    {
        s.votingRewardsFactory = address(new VotingRewardsFactory());
        s.managedRewardsFactory = address(new ManagedRewardsFactory());
        _deployProducts(s, loanController, productOwner);

        FactoryRegistry registry = new FactoryRegistry(
            s.lendingProductFactory, s.votingRewardsFactory, s.lendingGaugeFactory, s.managedRewardsFactory
        );
        registry.approve(s.vaultProductFactory, s.votingRewardsFactory, s.stakingGaugeFactory);
        registry.approve(s.rwaProductFactory, s.votingRewardsFactory, s.rwaGaugeFactory);
        s.factoryRegistry = address(registry);
    }

    function _deployProducts(ProductStack memory s, address loanController, address productOwner) private {
        bytes32[] memory lendingIds = new bytes32[](2);
        uint256[] memory lendingBps = new uint256[](2);
        (lendingIds[0], lendingBps[0]) = (GaugeIds.COLLATERAL, LENDING_COLLATERAL_BPS);
        (lendingIds[1], lendingBps[1]) = (GaugeIds.BORROW, LENDING_BORROW_BPS);

        bytes32[] memory rwaIds = new bytes32[](1);
        uint256[] memory rwaBps = new uint256[](1);
        (rwaIds[0], rwaBps[0]) = (GaugeIds.HOLDERS, RWA_HOLDERS_BPS);

        s.lendingProductFactory = address(new LendingProductFactory(loanController));
        s.lendingGaugeFactory = address(new MerkleGaugeFactory(lendingIds, lendingBps));
        s.vaultProductFactory = address(new AllowlistProductFactory(GaugeIds.VAULT, productOwner));
        s.stakingGaugeFactory = address(new StakingGaugeFactory());
        s.rwaProductFactory = address(new AllowlistProductFactory(GaugeIds.RWA, productOwner));
        s.rwaGaugeFactory = address(new MerkleGaugeFactory(rwaIds, rwaBps));
    }
}
