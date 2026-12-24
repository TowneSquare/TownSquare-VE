// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.24;

import {Script, console} from "forge-std/Script.sol";

import {VotingEscrow} from "../src/VotingEscrow.sol";
import {Voter} from "../src/Voter.sol";
import {VeArtProxy} from "../src/VeArtProxy.sol";
import {RewardsDistributor} from "../src/RewardsDistributor.sol";
import {EmissionsController} from "../src/EmissionsController.sol";
import {FactoryRegistry} from "../src/factories/FactoryRegistry.sol";
import {LendingProductFactory} from "../src/factories/LendingProductFactory.sol";
import {ProductStackDeployer} from "./base/ProductStackDeployer.sol";

/// @notice Deploys a brand-new VotingEscrow and VeArtProxy (+ its Trig / PerlinNoise libraries, auto-linked by
///         forge) against an existing TOWN token. Unless FACTORY_REGISTRY is given, also deploys the product / gauge
///         factory stack (lending, vault and RWA; see ProductStackDeployer) and its FactoryRegistry.
///
///         Voter and RewardsDistributor hold `ve` as an immutable, so they are always redeployed with the VE.
///         A new VotingEscrow starts empty: locks, votes and gauges on any previous VE are not carried over,
///         and gauges must be recreated on the new Voter (voter.createGauge).
///
/// Supported chains: BNB Smart Chain testnet (97), Base Sepolia (84532), local anvil (31337).
///
/// Required env vars:
///   PRIVATE_KEY_TWO   deployer key. Becomes team on VotingEscrow and governor / epochGovernor /
///                     emergencyCouncil on Voter. Must be EmissionsController.team when EMISSIONS_CONTROLLER is set.
///   TOWN              TOWN token on the target chain
///
/// Optional env vars:
///   FACTORY_REGISTRY  existing FactoryRegistry to reuse (default: deploy the factory stack, owner = deployer)
///   LOAN_CONTROLLER   LoanController behind lending pools (default: address(0)). The lending product factory
///                     is the registry's immutable fallback path, so without it lending gauges need a new
///                     LendingProductFactory approved on the registry later.
///   EMISSIONS_CONTROLLER            existing EmissionsController to rewire (default: deploy a new EmissionsController with team = deployer)
///   EMISSIONS         epoch emission for a newly deployed EmissionsController, in wei (default: 10_000 ether)
///   FORWARDER         ERC-2771 trusted forwarder (default: address(0))
contract DeployVotingEscrow is ProductStackDeployer {
    uint256 private constant BSC_TESTNET = 97;
    uint256 private constant BASE_SEPOLIA = 84_532;
    uint256 private constant ANVIL = 31_337;
    uint256 private constant DEFAULT_EMISSIONS = 10_000 ether;

    error UnsupportedChain(uint256 chainId);
    error NoCode(string name, address account);
    error EmissionsControllerTokenMismatch(address emissionsControllerTown, address town);
    error NotEmissionsControllerTeam(address team, address deployer);
    error WiringMismatch(string what);

    struct Config {
        address town;
        address factoryRegistry; // address(0) => deploy the factory stack
        address loanController; // only used when deploying the factory stack
        address emissionsController; // address(0) => deploy a new EmissionsController
        uint256 emissions;
        address forwarder;
    }

    struct Deployment {
        address ve;
        address artProxy;
        address factoryRegistry;
        ProductStack products; // all zero when FACTORY_REGISTRY was reused
        // address voter;
        // address rewardsDistributor;
        // address emissionsController;
        // bool newEmissionsController;
    }

    function run() public returns (Deployment memory d) {
        uint256 deployerKey = vm.envUint("PRIVATE_KEY_TWO");
        address deployer = vm.addr(deployerKey);

        Config memory cfg = Config({
            town: vm.envAddress("TOWN"),
            factoryRegistry: vm.envOr("FACTORY_REGISTRY", address(0)),
            loanController: vm.envOr("LOAN_CONTROLLER", address(0)),
            emissionsController: vm.envOr("EMISSIONS_CONTROLLER", address(0)),
            emissions: vm.envOr("EMISSIONS", DEFAULT_EMISSIONS),
            forwarder: vm.envOr("FORWARDER", address(0))
        });

        _preflight(cfg, deployer);

        vm.startBroadcast(deployerKey);
        d = deploy(cfg, deployer);
        vm.stopBroadcast();

        _verify(cfg, d, deployer);
        _log(cfg, d, deployer);
    }

    /// @notice Deployment logic without env reads or broadcast, so tests can drive it directly.
    /// @dev Must run with `deployer` as the sender of every call: VotingEscrow and Voter grant their
    ///      bootstrap roles to the deployer in their constructors, and EmissionsController setters are onlyTeam.
    function deploy(Config memory cfg, address deployer) public returns (Deployment memory d) {
        if (cfg.factoryRegistry == address(0)) {
            d.products = _deployProductStack(cfg.loanController, deployer);
            d.factoryRegistry = d.products.factoryRegistry;
        } else {
            d.factoryRegistry = cfg.factoryRegistry;
        }

        VotingEscrow ve = new VotingEscrow(cfg.forwarder, cfg.town, d.factoryRegistry);
        //Voter voter = new Voter(cfg.forwarder, address(ve), cfg.factoryRegistry);
        //RewardsDistributor rewardsDistributor = new RewardsDistributor(address(ve));
        VeArtProxy artProxy = new VeArtProxy(address(ve));

        //bool newEmissionsController = cfg.emissionsController == address(0);
        // EmissionsController emissionsController = newEmissionsController ? new EmissionsController(cfg.town, deployer) : EmissionsController(cfg.emissionsController);

        // deployer is ve.voter and ve.team at construction
        // ve.setVoterAndDistributor(address(voter), address(rewardsDistributor));
        ve.setArtProxy(address(artProxy));

        // deployer is voter.emissionsController at construction; initialize hands it to the real EmissionsController
        address[] memory whitelist = new address[](1);
        whitelist[0] = cfg.town;
        //voter.initialize(whitelist, address(emissionsController));

        // deployer is rewardsDistributor.emissionsController at construction
        //rewardsDistributor.setEmissionsController(address(emissionsController));

        // deployer is emissionsController.team (new EmissionsController) or was checked to be team in _preflight (existing EmissionsController)
        //emissionsController.setVe(address(ve));
        // emissionsController.setVoter(address(voter));
        // emissionsController.setRewardsDistributor(address(rewardsDistributor));
        //if (newEmissionsController) emissionsController.setEmissionAmount(cfg.emissions);

        d.ve = address(ve);
        d.artProxy = address(artProxy);
        //d.voter = address(voter);
        //d.rewardsDistributor = address(rewardsDistributor);
        //d.emissionsController = address(emissionsController);
        //d.newEmissionsController = newEmissionsController;
    }

    function _preflight(Config memory cfg, address deployer) internal view {
        uint256 id = block.chainid;
        if (id != BSC_TESTNET && id != BASE_SEPOLIA && id != ANVIL) revert UnsupportedChain(id);

        if (cfg.town.code.length == 0) revert NoCode("TOWN", cfg.town);
        if (cfg.factoryRegistry != address(0) && cfg.factoryRegistry.code.length == 0) {
            revert NoCode("FACTORY_REGISTRY", cfg.factoryRegistry);
        }

        if (cfg.emissionsController != address(0)) {
            if (cfg.emissionsController.code.length == 0) {
                revert NoCode("EMISSIONS_CONTROLLER", cfg.emissionsController);
            }
            EmissionsController emissionsController = EmissionsController(cfg.emissionsController);
            if (address(emissionsController.town()) != cfg.town) {
                revert EmissionsControllerTokenMismatch(address(emissionsController.town()), cfg.town);
            }
            if (emissionsController.team() != deployer) {
                revert NotEmissionsControllerTeam(emissionsController.team(), deployer);
            }
        }
    }

    /// @dev Reads every link back from chain state so a bad wiring fails the script (and the dry run).
    function _verify(Config memory cfg, Deployment memory d, address deployer) internal view {
        VotingEscrow ve = VotingEscrow(d.ve);
        // Voter voter = Voter(d.voter);
        //EmissionsController emissionsController = EmissionsController(d.emissionsController);

        if (ve.token() != cfg.town) revert WiringMismatch("ve.token");
        if (ve.factoryRegistry() != d.factoryRegistry) revert WiringMismatch("ve.factoryRegistry");
        if (cfg.factoryRegistry == address(0)) {
            FactoryRegistry registry = FactoryRegistry(d.factoryRegistry);
            if (registry.owner() != deployer) revert WiringMismatch("registry.owner");
            ProductStack memory p = d.products;
            if (registry.fallbackProductFactory() != p.lendingProductFactory) {
                revert WiringMismatch("registry.fallback");
            }
            _checkPath(registry, p.lendingProductFactory, p.votingRewardsFactory, p.lendingGaugeFactory, "lending");
            _checkPath(registry, p.vaultProductFactory, p.votingRewardsFactory, p.stakingGaugeFactory, "vault");
            _checkPath(registry, p.rwaProductFactory, p.votingRewardsFactory, p.rwaGaugeFactory, "rwa");
            if (registry.managedRewardsFactory() != p.managedRewardsFactory) {
                revert WiringMismatch("registry.managedRewardsFactory");
            }
            if (LendingProductFactory(p.lendingProductFactory).loanController() != cfg.loanController) {
                revert WiringMismatch("lending.loanController");
            }
        }
        // if (ve.voter() != d.voter) revert WiringMismatch("ve.voter");
        // if (ve.distributor() != d.rewardsDistributor) revert WiringMismatch("ve.distributor");
        if (ve.artProxy() != d.artProxy) revert WiringMismatch("ve.artProxy");
        if (ve.team() != deployer) revert WiringMismatch("ve.team");

        // if (voter.ve() != d.ve) revert WiringMismatch("voter.ve");
        // if (voter.emissionsController() != d.emissionsController) revert WiringMismatch("voter.emissionsController");
        // if (!voter.isWhitelistedToken(cfg.town)) revert WiringMismatch("voter.whitelist(TOWN)");

        // if (address(RewardsDistributor(d.rewardsDistributor).ve()) != d.ve) revert WiringMismatch("rd.ve");
        // if (RewardsDistributor(d.rewardsDistributor).emissionsController() != d.emissionsController) revert WiringMismatch("rd.emissionsController");

        // if (address(emissionsController.ve()) != d.ve) revert WiringMismatch("emissionsController.ve");
        // if (address(emissionsController.voter()) != d.voter) revert WiringMismatch("emissionsController.voter");
        // if (address(emissionsController.rewardsDistributor()) != d.rewardsDistributor) {
        //     revert WiringMismatch("emissionsController.rewardsDistributor");
        // }
        if (address(VeArtProxy(d.artProxy).ve()) != d.ve) revert WiringMismatch("artProxy.ve");
    }

    function _checkPath(FactoryRegistry registry, address product, address vrf, address gf, string memory name)
        internal
        view
    {
        if (!registry.isProductFactoryApproved(product)) revert WiringMismatch(name);
        (address actualVrf, address actualGf) = registry.factoriesToProductFactory(product);
        if (actualVrf != vrf || actualGf != gf) revert WiringMismatch(name);
    }

    function _log(Config memory cfg, Deployment memory d, address deployer) internal view {
        console.log("=== DeployVotingEscrow on chain", block.chainid, "===");
        if (cfg.factoryRegistry == address(0)) {
            ProductStack memory p = d.products;
            console.log("FactoryRegistry (new) :", d.factoryRegistry);
            console.log(
                "LendingProductFactory :", p.lendingProductFactory, "-> MerkleGaugeFactory", p.lendingGaugeFactory
            );
            console.log(
                "VaultProductFactory   :", p.vaultProductFactory, "-> StakingGaugeFactory", p.stakingGaugeFactory
            );
            console.log("RwaProductFactory     :", p.rwaProductFactory, "-> MerkleGaugeFactory", p.rwaGaugeFactory);
            if (cfg.loanController == address(0)) {
                console.log("WARNING: LendingProductFactory.loanController is address(0); lending targets are disabled");
            }
        } else {
            console.log("FactoryRegistry (reused):", d.factoryRegistry);
        }
        console.log("VotingEscrow       :", d.ve);
        console.log("VeArtProxy         :", d.artProxy);
        //console.log("Voter              :", d.voter);
        //console.log("RewardsDistributor :", d.rewardsDistributor);
        //console.log(d.newEmissionsController ? "EmissionsController (new)       :" : "EmissionsController (rewired)   :", d.emissionsController);
        console.log("Team / governor    :", deployer);
        console.log("");
        // console.log("Next steps:");
        // console.log("  1. Create gauges on the new Voter: voter.createGauge(productFactory, id)");
        //if (d.newEmissionsController) console.log("  2. Fund the EmissionsController with TOWN before the first updatePeriod()");
    }
}

// Dry run (simulates every tx and the wiring checks, broadcasts nothing):
//   TOWN=0x... [LOAN_CONTROLLER=0x...] [FACTORY_REGISTRY=0x...] \
//   forge script script/DeployVotingEscrow.s.sol --rpc-url <rpc>
//
// Broadcast + verify, BNB Smart Chain testnet (chain 97):
//   forge script script/DeployVotingEscrow.s.sol \
//     --rpc-url https://data-seed-prebsc-1-s1.bnbchain.org:8545 \
//     --broadcast --verify --verifier etherscan --etherscan-api-key $ETHERSCAN_API_KEY --chain 97
//
// Broadcast + verify, Base Sepolia (chain 84532):
//   forge script script/DeployVotingEscrow.s.sol \
//     --rpc-url https://sepolia.base.org \
//     --broadcast --verify --verifier etherscan --etherscan-api-key $ETHERSCAN_API_KEY --chain 84532
//
// --verify uses the Etherscan V2 multichain API, so one Etherscan key covers both chains.
