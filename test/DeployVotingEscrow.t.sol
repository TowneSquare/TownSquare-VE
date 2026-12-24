// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {DeployProtocol} from "../script/DeployProtocol.s.sol";
import {DeployVotingEscrow} from "../script/DeployVotingEscrow.s.sol";
import {VotingEscrow} from "../src/VotingEscrow.sol";
import {VeArtProxy} from "../src/VeArtProxy.sol";
import {FactoryRegistry} from "../src/factories/FactoryRegistry.sol";
import {LendingProductFactory} from "../src/factories/LendingProductFactory.sol";
import {MockLoanController} from "./mocks/MockLoanController.sol";

/// @dev Broadcast must start in the frame that performs the nested creates; see DeployProtocolHarness.
contract DeployProtocolHarnessForVe is DeployProtocol {
    function deployWithBroadcast(Config memory cfg, address deployer) external returns (Deployment memory d) {
        vm.startBroadcast(deployer);
        d = deploy(cfg, deployer);
        vm.stopBroadcast();
    }
}

contract DeployVotingEscrowHarness is DeployVotingEscrow {
    function deployWithBroadcast(Config memory cfg, address deployer) external returns (Deployment memory d) {
        _preflight(cfg, deployer);
        vm.startBroadcast(deployer);
        d = deploy(cfg, deployer);
        vm.stopBroadcast();
        _verify(cfg, d, deployer);
    }

    function preflight(Config memory cfg, address deployer) external view {
        _preflight(cfg, deployer);
    }
}

contract DeployVotingEscrowTest is Test {
    uint256 private constant BASE_SEPOLIA = 84_532;
    uint256 private constant BSC_TESTNET = 97;
    uint256 private constant EMISSIONS = 5_000 ether;
    uint256 private constant LOCK_AMOUNT = 1_000 ether;
    // Default geth RPCGasCap, which Base and BSC public RPCs typically keep for eth_call
    uint256 private constant ETH_CALL_GAS_CAP = 50_000_000;

    address private deployer = makeAddr("deployer");
    address private alice = makeAddr("alice");
    address private loanController;

    /// @dev Only `town` (and, for the reuse tests, `factoryRegistry` / `emissionsController`) are used:
    ///      this stands in for what already exists on the target chain
    DeployProtocol.Deployment private existing;
    DeployVotingEscrowHarness private script_;

    function setUp() public {
        vm.chainId(BASE_SEPOLIA);
        loanController = address(new MockLoanController());
        DeployProtocol.Config memory cfg =
            DeployProtocol.Config({ccipAdmin: makeAddr("ccipAdmin"), team: deployer, loanController: loanController});
        existing = new DeployProtocolHarnessForVe().deployWithBroadcast(cfg, deployer);
        script_ = new DeployVotingEscrowHarness();
    }

    /// @dev Only TOWN exists on the chain: the script deploys the whole factory stack
    function _townOnlyCfg() private view returns (DeployVotingEscrow.Config memory) {
        return DeployVotingEscrow.Config({
            town: existing.town,
            factoryRegistry: address(0),
            loanController: loanController,
            emissionsController: address(0),
            emissions: EMISSIONS,
            forwarder: address(0)
        });
    }

    function test_deploy_townOnly_deploysAndWiresFactoryStack() public {
        DeployVotingEscrow.Deployment memory d = script_.deployWithBroadcast(_townOnlyCfg(), deployer);

        FactoryRegistry registry = FactoryRegistry(d.factoryRegistry);
        assertTrue(d.factoryRegistry != existing.products.factoryRegistry);
        assertEq(registry.owner(), deployer);
        assertEq(registry.fallbackProductFactory(), d.products.lendingProductFactory);
        (address vrf, address gf) = registry.factoriesToProductFactory(d.products.lendingProductFactory);
        assertEq(vrf, d.products.votingRewardsFactory);
        assertEq(gf, d.products.lendingGaugeFactory);
        assertTrue(registry.isProductFactoryApproved(d.products.vaultProductFactory));
        assertTrue(registry.isProductFactoryApproved(d.products.rwaProductFactory));
        assertEq(registry.managedRewardsFactory(), d.products.managedRewardsFactory);
        assertEq(LendingProductFactory(d.products.lendingProductFactory).loanController(), loanController);

        VotingEscrow ve = VotingEscrow(d.ve);
        assertEq(ve.token(), existing.town);
        assertEq(ve.factoryRegistry(), d.factoryRegistry);
        assertEq(ve.artProxy(), d.artProxy);
        assertEq(ve.team(), deployer);
    }

    function test_deploy_townOnly_withoutLoanController_succeeds() public {
        DeployVotingEscrow.Config memory cfg = _townOnlyCfg();
        cfg.loanController = address(0);
        DeployVotingEscrow.Deployment memory d = script_.deployWithBroadcast(cfg, deployer);
        assertEq(LendingProductFactory(d.products.lendingProductFactory).loanController(), address(0));
    }

    function test_deploy_reusingFactoryRegistry_deploysNoFactories() public {
        DeployVotingEscrow.Config memory cfg = _townOnlyCfg();
        cfg.factoryRegistry = existing.products.factoryRegistry;
        DeployVotingEscrow.Deployment memory d = script_.deployWithBroadcast(cfg, deployer);

        assertEq(d.factoryRegistry, existing.products.factoryRegistry);
        assertEq(d.products.lendingProductFactory, address(0));
        assertEq(d.products.managedRewardsFactory, address(0));
        assertEq(VotingEscrow(d.ve).factoryRegistry(), existing.products.factoryRegistry);
    }

    function test_deploy_onBscTestnet_succeeds() public {
        vm.chainId(BSC_TESTNET);
        DeployVotingEscrow.Deployment memory d = script_.deployWithBroadcast(_townOnlyCfg(), deployer);
        assertGt(d.ve.code.length, 0);
    }

    /// @dev End to end: a permanent lock on the new VE renders a tokenURI under the eth_call gas cap
    function test_newVe_createLockPermanent_tokenUriRenders() public {
        DeployVotingEscrow.Deployment memory d = script_.deployWithBroadcast(_townOnlyCfg(), deployer);
        VotingEscrow ve = VotingEscrow(d.ve);

        deal(existing.town, alice, LOCK_AMOUNT);
        vm.startPrank(alice);
        (bool ok,) = existing.town.call(abi.encodeWithSignature("approve(address,uint256)", d.ve, LOCK_AMOUNT));
        assertTrue(ok);
        uint256 tokenId = ve.createLockPermanent(LOCK_AMOUNT);
        vm.stopPrank();

        assertEq(ve.ownerOf(tokenId), alice);
        uint256 g = gasleft();
        string memory uri = ve.tokenURI(tokenId);
        assertLt(g - gasleft(), ETH_CALL_GAS_CAP, "over default geth eth_call cap");
        assertGt(bytes(uri).length, 0);
        assertGt(VeArtProxy(d.artProxy).lineArtPathsOnly(tokenId).length, 0);
    }

    function test_RevertWhen_unsupportedChain() public {
        vm.chainId(1);
        vm.expectRevert(abi.encodeWithSelector(DeployVotingEscrow.UnsupportedChain.selector, 1));
        script_.preflight(_townOnlyCfg(), deployer);
    }

    function test_RevertWhen_townHasNoCode() public {
        DeployVotingEscrow.Config memory cfg = _townOnlyCfg();
        cfg.town = makeAddr("notAToken");
        vm.expectRevert(abi.encodeWithSelector(DeployVotingEscrow.NoCode.selector, "TOWN", cfg.town));
        script_.preflight(cfg, deployer);
    }

    function test_RevertWhen_factoryRegistryHasNoCode() public {
        DeployVotingEscrow.Config memory cfg = _townOnlyCfg();
        cfg.factoryRegistry = makeAddr("notARegistry");
        vm.expectRevert(
            abi.encodeWithSelector(DeployVotingEscrow.NoCode.selector, "FACTORY_REGISTRY", cfg.factoryRegistry)
        );
        script_.preflight(cfg, deployer);
    }

    function test_RevertWhen_deployerIsNotEmissionsControllerTeam() public {
        DeployVotingEscrow.Config memory cfg = _townOnlyCfg();
        cfg.emissionsController = existing.emissionsController;
        address stranger = makeAddr("stranger");
        vm.expectRevert(
            abi.encodeWithSelector(DeployVotingEscrow.NotEmissionsControllerTeam.selector, deployer, stranger)
        );
        script_.preflight(cfg, stranger);
    }
}
