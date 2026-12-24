// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.24;

import {Script, console} from "forge-std/Script.sol";

import {TokenMinter} from "../src/TownMinter.sol";
import {VotingEscrow} from "../src/VotingEscrow.sol";
import {Voter} from "../src/Voter.sol";
import {RewardsDistributor} from "../src/RewardsDistributor.sol";
import {EmissionsController} from "../src/EmissionsController.sol";
import {VeArtProxy} from "../src/VeArtProxy.sol";
import {ProductStackDeployer} from "./base/ProductStackDeployer.sol";

/// @notice Deploys the full TownSq vote-escrow protocol: token + initial
///         distribution, the product / gauge factory stack (lending, vault and RWA,
///         see ProductStackDeployer), ve, Voter, rewards distributor,
///         and epoch emissionsController — then wires them together.
///
/// Required env vars:
///   PRIVATE_KEY        deployer key (broadcaster)
///   CCIP_ADMIN         address granted DEFAULT_ADMIN_ROLE on TOWN
///   TEAM               team address for TokenMinter/EmissionsController (onlyTeam gate)
///   LOAN_CONTROLLER    pre-existing ILoanController used by LendingProductFactory
///
/// The initial distribution split (INVESTOR_BPS/TEAM_BPS/FOUNDATION_BPS/
/// COMMUNITY_BPS/ECOSYSTEM_BPS/LIQUIDITY_BPS below) is fixed in-contract
/// rather than configurable per deployment.
///
/// No ERC-2771 trusted forwarder is deployed/wired up yet — Voter and
/// VotingEscrow are both constructed with forwarder = address(0). Revisit
/// if/when meta-tx support is actually needed.
contract DeployProtocol is ProductStackDeployer {
    // ── Allocation (must sum to 10_000 bps = 100%) ──────────────────────────
    uint256 constant INVESTOR_BPS = 1800; // 18%
    uint256 constant TEAM_BPS = 1500; // 15%
    uint256 constant FOUNDATION_BPS = 2000; // 20%
    uint256 constant COMMUNITY_BPS = 3700; // 37%
    uint256 constant ECOSYSTEM_BPS = 900; //  9%
    uint256 constant LIQUIDITY_BPS = 100; //  1%
    uint256 constant INITIAL_SUPPLY = 10_000_000_000 ether;

    struct Config {
        address ccipAdmin;
        address team;
        address loanController;
    }

    struct Deployment {
        address tokenMinter;
        address town;
        ProductStack products;
        address ve;
        address voter;
        address rewardsDistributor;
        address emissionsController;
        address artProxy;
    }

    function run() public returns (Deployment memory d) {
        uint256 deployerKey = vm.envUint("PRIVATE_KEY_TWO");
        address deployer = vm.addr(deployerKey);

        Config memory cfg = Config({
            ccipAdmin: vm.envAddress("CCIP_ADMIN"),
            team: vm.envAddress("TEAM"),
            loanController: vm.envAddress("LOAN_CONTROLLER")
        });

        vm.startBroadcast(deployerKey);
        d = deploy(cfg, deployer);
        vm.stopBroadcast();

        _logDeployment(d, cfg.team, deployer);
    }

    /// @dev Pure deployment logic, kept free of vm.env*/broadcast calls so it
    ///      can be exercised directly (e.g. under vm.prank) in tests without
    ///      going through process-wide environment variables.
    function deploy(Config memory cfg, address deployer) public returns (Deployment memory d) {
        TokenMinter tokenMinter;
        address town;
        (tokenMinter, town) = _deployTokenMinter(cfg);

        // the deployer owns the VAULT / RWA allowlists, like it owns the FactoryRegistry
        ProductStack memory products = _deployProductStack(cfg.loanController, deployer);

        VotingEscrow ve;
        Voter voter;
        RewardsDistributor rewardsDistributor;
        EmissionsController emissionsController;
        VeArtProxy artProxy;
        (ve, voter, rewardsDistributor, emissionsController, artProxy) =
            _deployVeStack(town, products.factoryRegistry, cfg.team);

        _configureDeployment(
            ve, voter, rewardsDistributor, emissionsController, artProxy, town, 10000 ether, cfg.team, deployer
        );

        d = Deployment({
            tokenMinter: address(tokenMinter),
            town: town,
            products: products,
            ve: address(ve),
            voter: address(voter),
            rewardsDistributor: address(rewardsDistributor),
            emissionsController: address(emissionsController),
            artProxy: address(artProxy)
        });
    }

    function _deployTokenMinter(Config memory cfg) internal returns (TokenMinter tokenMinter, address town) {
        tokenMinter = new TokenMinter(
            INITIAL_SUPPLY,
            cfg.ccipAdmin,
            cfg.team,
            INVESTOR_BPS,
            TEAM_BPS,
            FOUNDATION_BPS,
            COMMUNITY_BPS,
            ECOSYSTEM_BPS,
            LIQUIDITY_BPS
        );
        town = address(tokenMinter.town());
    }

    function _deployVeStack(address town, address factoryRegistry, address team)
        internal
        returns (
            VotingEscrow ve,
            Voter voter,
            RewardsDistributor rewardsDistributor,
            EmissionsController emissionsController,
            VeArtProxy artProxy
        )
    {
        ve = new VotingEscrow(address(0), town, factoryRegistry);
        voter = new Voter(address(0), address(ve), factoryRegistry);
        rewardsDistributor = new RewardsDistributor(address(ve));
        emissionsController = new EmissionsController(town, team);
        artProxy = new VeArtProxy(address(ve));
    }

    function _configureDeployment(
        VotingEscrow ve,
        Voter voter,
        RewardsDistributor rewardsDistributor,
        EmissionsController emissionsController,
        VeArtProxy artProxy,
        address town,
        uint256 emissionAmount,
        address team,
        address deployer
    ) internal {
        ve.setVoterAndDistributor(address(voter), address(rewardsDistributor));
        ve.setArtProxy(address(artProxy));

        address[] memory initialWhitelist = new address[](1);
        initialWhitelist[0] = town;
        voter.initialize(initialWhitelist, address(emissionsController));

        rewardsDistributor.setEmissionsController(address(emissionsController));

        if (team == deployer) {
            emissionsController.setVoter(address(voter));
            emissionsController.setVe(address(ve));
            emissionsController.setRewardsDistributor(address(rewardsDistributor));
            emissionsController.setEmissionAmount(emissionAmount);
        }
    }

    function _logDeployment(Deployment memory d, address team, address deployer) internal view {
        console.log("TokenMinter          deployed at:", d.tokenMinter);
        console.log("TOWN                 deployed at:", d.town);
        console.log("FactoryRegistry      deployed at:", d.products.factoryRegistry);
        console.log("VotingRewardsFactory deployed at:", d.products.votingRewardsFactory);
        console.log("ManagedRewardsFactory deployed at:", d.products.managedRewardsFactory);
        console.log("LendingProductFactory deployed at:", d.products.lendingProductFactory);
        console.log("  MerkleGaugeFactory (lending) at:", d.products.lendingGaugeFactory);
        console.log("VaultProductFactory  deployed at:", d.products.vaultProductFactory);
        console.log("  StakingGaugeFactory (vault)  at:", d.products.stakingGaugeFactory);
        console.log("RwaProductFactory    deployed at:", d.products.rwaProductFactory);
        console.log("  MerkleGaugeFactory (RWA)     at:", d.products.rwaGaugeFactory);
        console.log("VotingEscrow         deployed at:", d.ve);
        console.log("Voter                deployed at:", d.voter);
        console.log("RewardsDistributor   deployed at:", d.rewardsDistributor);
        console.log("EmissionsController               deployed at:", d.emissionsController);
        console.log("VeArtProxy           deployed at:", d.artProxy);

        if (team != deployer) {
            console.log("\nTEAM (%s) != deployer -- run these from the team wallet:", team);
            console.log("  emissionsController.setVoter(%s)", d.voter);
            console.log("  emissionsController.setVe(%s)", d.ve);
            console.log("  emissionsController.setRewardsDistributor(%s)", d.rewardsDistributor);
            console.log("  emissionsController.setEmissionAmount(<amount>)");
        }

        console.log("\nRemember to fund the EmissionsController with TOWN before the first updatePeriod(), e.g.:");
        console.log("  tokenMinter.distribute(Distribution.ECOSYSTEM, <amount>, %s)", d.emissionsController);
    }
}

// forge script script/DeployProtocol.s.sol \
//   --rpc-url $MONAD_RPC_URL \
//   --broadcast \
//   --verify \
//   --verifier sourcify \
//    --verifier-url 'https://sourcify-api-monad.blockvision.org/'
//   --slow

// == Logs ==
//   TokenMinter          deployed at: 0xea48ec0FE0ff5e33E16316cAF66f9c47F65C3E6E
//   TOWN                 deployed at: 0xb01B596934A3346Df9701B74352c5B0Bac36Cc5E
//   PoolFactory          deployed at: 0x782a757E6Cc63A61bFba3f78f5Fb6907Fd094192
//   GaugeFactory         deployed at: 0x97bd55c2254084820A410A0DDFd4494C9b8c80Be
//   VotingRewardsFactory deployed at: 0x599c3D8CAdbaadF54DAA4eac120FE0Be3B011a80
//   ManagedRewardsFactory deployed at: 0xDf47d568438Caaa06FBA40C84edB05Ff15619a76
//   FactoryRegistry      deployed at: 0xBA52e910Fd189Ffb59A2EBb5A88C430326C5bba3
//   VotingEscrow         deployed at: 0x0ecFFa9E0Fe0FBFA70FBA70384569538c6EFD6c1
//   Voter                deployed at: 0x4Ee4E5652D8AB507d525809461A7F9209e5B6335
//   RewardsDistributor   deployed at: 0xCE78483bb5eafd98Db39880ECae1d6e43bdD177b
//   EmissionsController               deployed at: 0x91a8b706f05E340A763fd1420B785a9C2FA72bA4
//   VeArtProxy           deployed at: 0xB9e70C23b60C18609f9e02eFAb08360995cAB784
