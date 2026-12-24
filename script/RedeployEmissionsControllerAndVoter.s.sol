// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.24;

import {Script, console} from "forge-std/Script.sol";

import {VotingEscrow} from "../src/VotingEscrow.sol";
import {Voter} from "../src/Voter.sol";
import {VeArtProxy} from "../src/VeArtProxy.sol";
import {RewardsDistributor} from "../src/RewardsDistributor.sol";
import {EmissionsController} from "../src/EmissionsController.sol";

/// @notice Full protocol redeploy: VotingEscrow, Voter, VeArtProxy,
///         RewardsDistributor, and EmissionsController. Only TOWN token and FactoryRegistry
///         are reused from the existing deployment.
///
/// NOTE: All existing veNFT positions, votes, and gauge state are lost.
///       Fund the new EmissionsController with TOWN after deployment before calling distribute().
///
/// Required env vars:
///   PRIVATE_KEY_TWO   deployer key — becomes team on EmissionsController and initial admin
///
/// Optional env vars:
///   EMISSIONS         epoch emission amount in wei (default: 10_000 ether)
///   FORWARDER         ERC-2771 trusted forwarder (default: address(0))
contract RedeployEmissionsControllerAndVoter is Script {
    // ── Reused addresses ─────────────────────────────────────────────────────
    address constant TOWN = 0xcDa6e58165a3b4596004ED05366E6e2B8dC82b5C;
    address constant FACTORY_REGISTRY = 0x5FfD14714715B9C444217b5b2B1C94fDf12d1502;

    struct Deployment {
        address ve;
        address voter;
        address artProxy;
        address rewardsDistributor;
        address emissionsController;
    }

    function run() public returns (Deployment memory d) {
        uint256 deployerKey = vm.envUint("PRIVATE_KEY_TWO");
        address deployer = vm.addr(deployerKey);
        uint256 emissions = vm.envOr("EMISSIONS", uint256(10_000 ether));
        address forwarder = vm.envOr("FORWARDER", address(0));

        vm.startBroadcast(deployerKey);
        d = _deploy(deployer, emissions, forwarder);
        vm.stopBroadcast();

        _log(d);
    }

    function _deploy(address deployer, uint256 emissions, address forwarder) internal returns (Deployment memory d) {
        // 1. Core contracts
        VotingEscrow ve = new VotingEscrow(forwarder, TOWN, FACTORY_REGISTRY);
        Voter voter = new Voter(forwarder, address(ve), FACTORY_REGISTRY);
        VeArtProxy artProxy = new VeArtProxy(address(ve));
        RewardsDistributor rdist = new RewardsDistributor(address(ve));
        EmissionsController emissionsController = new EmissionsController(TOWN, deployer);

        // 2. Wire VotingEscrow — deployer is ve.voter at construction so this succeeds
        ve.setVoterAndDistributor(address(voter), address(rdist));
        ve.setArtProxy(address(artProxy));

        // 3. Wire Voter — deployer is voter.emissionsController at construction
        address[] memory whitelist = new address[](1);
        whitelist[0] = TOWN;
        voter.initialize(whitelist, address(emissionsController));

        // 4. Wire RewardsDistributor — deployer is rdist.emissionsController at construction
        rdist.setEmissionsController(address(emissionsController));

        // 5. Configure EmissionsController
        emissionsController.setVe(address(ve));
        emissionsController.setVoter(address(voter));
        emissionsController.setRewardsDistributor(address(rdist));
        emissionsController.setEmissionAmount(emissions);

        d = Deployment({
            ve: address(ve),
            voter: address(voter),
            artProxy: address(artProxy),
            rewardsDistributor: address(rdist),
            emissionsController: address(emissionsController)
        });
    }

    function _log(Deployment memory d) internal view {
        console.log("=== Deployments ===");
        console.log("VotingEscrow       :", d.ve);
        console.log("Voter              :", d.voter);
        console.log("VeArtProxy         :", d.artProxy);
        console.log("RewardsDistributor :", d.rewardsDistributor);
        console.log("EmissionsController             :", d.emissionsController);
        console.log("");
        console.log("=== Wiring ===");
        console.log("ve.voter                     ->", d.voter);
        console.log("ve.distributor               ->", d.rewardsDistributor);
        console.log("voter.emissionsController                 ->", d.emissionsController);
        console.log("emissionsController.ve                    ->", d.ve);
        console.log("emissionsController.voter                 ->", d.voter);
        console.log("emissionsController.rewardsDistributor    ->", d.rewardsDistributor);
        console.log("rewardsDistributor.emissionsController    ->", d.emissionsController);
        console.log("");
        console.log("=== Next step ===");
        console.log("Fund EmissionsController with TOWN before calling distribute():", d.emissionsController);
    }
}

// forge script script/RedeployEmissionsControllerAndVoter.s.sol \
//   --rpc-url https://monad-testnet.g.alchemy.com/v2/MXFViRBG5gYeZUI8VB8KpnmkZVLjgm1w \
//   --broadcast
