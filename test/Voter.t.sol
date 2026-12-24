// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.24;

import {Test, console} from "forge-std/Test.sol";
import {Town} from "../src/Town.sol";
import {LendingProductFactory} from "../src/factories/LendingProductFactory.sol";
import {AllowlistProductFactory} from "../src/factories/AllowlistProductFactory.sol";
import {MerkleGaugeFactory} from "../src/factories/MerkleGaugeFactory.sol";
import {StakingGaugeFactory} from "../src/factories/StakingGaugeFactory.sol";
import {VotingRewardsFactory} from "../src/factories/VotingRewardsFactory.sol";
import {ManagedRewardsFactory} from "../src/factories/ManagedRewardsFactory.sol";
import {FactoryRegistry} from "../src/factories/FactoryRegistry.sol";
import {VotingEscrow} from "../src/VotingEscrow.sol";
import {Voter} from "../src/Voter.sol";
import {IVoter} from "../src/interfaces/IVoter.sol";
import {MerkleGauge} from "../src/gauges/MerkleGauge.sol";
import {StakingGauge} from "../src/gauges/StakingGauge.sol";
import {BaseGauge} from "../src/gauges/BaseGauge.sol";
import {GaugeIds} from "../src/libraries/GaugeIds.sol";
import {MockERC20} from "./mocks/MockERC20.sol";
import {Constants} from "../src/libraries/Constants.sol";
import {MockLoanController} from "./mocks/MockLoanController.sol";
import {MockEmissionsController} from "./mocks/MockEmissionsController.sol";

/// @notice Exercises Voter.sol's own behavior (voting, gauge lifecycle,
///         emissions distribution, governance/whitelist access control)
///         against real VotingEscrow/Gauge/IncentiveVotingReward contracts.
///         Deployment wiring itself is covered separately in
///         test/DeployProtocol.t.sol.
contract VoterTest is Test {
    uint256 constant MAXTIME = 4 * 365 days;
    uint256 constant INITIAL_SUPPLY = 1_000_000_000 ether;

    Town town;
    MockLoanController loanController;
    LendingProductFactory lendingFactory;
    MerkleGaugeFactory lendingGaugeFactory;
    AllowlistProductFactory vaultFactory;
    StakingGaugeFactory stakingGaugeFactory;
    AllowlistProductFactory rwaFactory;
    MerkleGaugeFactory rwaGaugeFactory;
    MockERC20 vault;
    MockERC20 rwaToken;
    VotingRewardsFactory votingRewardsFactory;
    ManagedRewardsFactory managedRewardsFactory;
    FactoryRegistry factoryRegistry;
    VotingEscrow ve;
    Voter voter;
    MockEmissionsController emissionsController;

    address distributor = makeAddr("distributor");
    address pool1 = makeAddr("pool1");
    address alice = makeAddr("alice");
    address bob = makeAddr("bob");

    uint256 t0;

    function setUp() public {
        town = new Town(INITIAL_SUPPLY, address(this));

        loanController = new MockLoanController();
        lendingFactory = new LendingProductFactory(address(loanController));
        bytes32[] memory lendingIds = new bytes32[](2);
        uint256[] memory lendingBps = new uint256[](2);
        (lendingIds[0], lendingBps[0]) = (GaugeIds.COLLATERAL, 4_000);
        (lendingIds[1], lendingBps[1]) = (GaugeIds.BORROW, 6_000);
        lendingGaugeFactory = new MerkleGaugeFactory(lendingIds, lendingBps);
        vaultFactory = new AllowlistProductFactory(GaugeIds.VAULT, address(this));
        stakingGaugeFactory = new StakingGaugeFactory();
        rwaFactory = new AllowlistProductFactory(GaugeIds.RWA, address(this));
        bytes32[] memory rwaIds = new bytes32[](1);
        uint256[] memory rwaBps = new uint256[](1);
        (rwaIds[0], rwaBps[0]) = (GaugeIds.HOLDERS, 10_000);
        rwaGaugeFactory = new MerkleGaugeFactory(rwaIds, rwaBps);
        votingRewardsFactory = new VotingRewardsFactory();
        managedRewardsFactory = new ManagedRewardsFactory();
        factoryRegistry = new FactoryRegistry(
            address(lendingFactory),
            address(votingRewardsFactory),
            address(lendingGaugeFactory),
            address(managedRewardsFactory)
        );
        factoryRegistry.approve(address(vaultFactory), address(votingRewardsFactory), address(stakingGaugeFactory));
        factoryRegistry.approve(address(rwaFactory), address(votingRewardsFactory), address(rwaGaugeFactory));
        vault = new MockERC20("Vault Share", "vUSDC", 6);
        rwaToken = new MockERC20("RWA", "RWA", 18);
        vaultFactory.listTarget(address(vault));
        rwaFactory.listTarget(address(rwaToken));

        ve = new VotingEscrow(address(0), address(town), address(factoryRegistry));
        voter = new Voter(address(0), address(ve), address(factoryRegistry));
        ve.setVoterAndDistributor(address(voter), distributor);

        emissionsController = new MockEmissionsController();
        address[] memory whitelist = new address[](1);
        whitelist[0] = address(town);
        voter.initialize(whitelist, address(emissionsController));

        // Land solidly inside a voting window (epochVoteStart is 1h into the
        // epoch) so vote()/poke() work from the very first test action.
        t0 = 10 * Constants.EPOCH + 2 hours;
        vm.warp(t0);

        loanController.addPool(1, pool1);
    }

    function _nextEpoch() internal {
        vm.warp(block.timestamp + Constants.EPOCH);
    }

    function _createLockFor(address to, uint256 amount) internal returns (uint256 tokenId) {
        town.transfer(to, amount);
        vm.startPrank(to);
        town.approve(address(ve), amount);
        tokenId = ve.createLock(amount, MAXTIME);
        vm.stopPrank();
    }

    function _createGaugeForPool1() internal returns (address gauge) {
        gauge = voter.createGauge(address(lendingFactory), 1);
    }

    /// @dev notifyRewardAmount pulls `amount` from msg.sender via
    ///      safeTransferFrom, and only `emissionsController` is authorized to call it.
    function _notifyReward(uint256 amount) internal {
        town.transfer(address(emissionsController), amount);
        vm.startPrank(address(emissionsController));
        town.approve(address(voter), amount);
        voter.notifyRewardAmount(amount);
        vm.stopPrank();
    }

    // ─── constructor / initialize ───────────────────────────────────────────

    function test_ConstructorSetsInitialState() public view {
        assertEq(voter.forwarder(), address(0));
        assertEq(voter.ve(), address(ve));
        assertEq(voter.factoryRegistry(), address(factoryRegistry));
        assertEq(voter.governor(), address(this));
        assertEq(voter.epochGovernor(), address(this));
        assertEq(voter.emergencyCouncil(), address(this));
        assertEq(voter.maxVotingNum(), 30);
    }

    function test_InitializeWhitelistsTokensAndSetsEmissionsController() public view {
        assertTrue(voter.isWhitelistedToken(address(town)));
        assertEq(voter.emissionsController(), address(emissionsController));
    }

    function test_RevertWhen_InitializeCalledByNonEmissionsController() public {
        // emissionsController was already swapped to `emissionsController` in setUp, so `address(this)`
        // (the original deployer) is no longer authorized.
        address[] memory tokens = new address[](0);
        vm.expectRevert(IVoter.NotEmissionsController.selector);
        voter.initialize(tokens, address(this));
    }

    // ─── governance setters ─────────────────────────────────────────────────

    function test_SetGovernor() public {
        voter.setGovernor(alice);
        assertEq(voter.governor(), alice);
    }

    function test_RevertWhen_SetGovernorByNonGovernor() public {
        vm.prank(alice);
        vm.expectRevert(IVoter.NotGovernor.selector);
        voter.setGovernor(alice);
    }

    function test_RevertWhen_SetGovernorToZeroAddress() public {
        vm.expectRevert(IVoter.ZeroAddress.selector);
        voter.setGovernor(address(0));
    }

    function test_RevertWhen_SetEmergencyCouncilByNonCouncil() public {
        vm.prank(alice);
        vm.expectRevert(IVoter.NotEmergencyCouncil.selector);
        voter.setEmergencyCouncil(alice);
    }

    function test_SetMaxVotingNum() public {
        voter.setMaxVotingNum(50);
        assertEq(voter.maxVotingNum(), 50);
    }

    function test_RevertWhen_SetMaxVotingNumTooLow() public {
        vm.expectRevert(IVoter.MaximumVotingNumberTooLow.selector);
        voter.setMaxVotingNum(1);
    }

    function test_RevertWhen_SetMaxVotingNumSameValue() public {
        vm.expectRevert(IVoter.SameValue.selector);
        voter.setMaxVotingNum(30);
    }

    // ─── whitelist ───────────────────────────────────────────────────────────

    function test_WhitelistToken() public {
        address token = makeAddr("token");
        voter.whitelistToken(token, true);
        assertTrue(voter.isWhitelistedToken(token));
    }

    function test_RevertWhen_WhitelistTokenByNonGovernor() public {
        vm.prank(alice);
        vm.expectRevert(IVoter.NotGovernor.selector);
        voter.whitelistToken(address(town), false);
    }

    function test_WhitelistNFT() public {
        voter.whitelistNFT(1, true);
        assertTrue(voter.isWhitelistedNFT(1));
    }

    function test_RevertWhen_WhitelistNFTByNonGovernor() public {
        vm.prank(alice);
        vm.expectRevert(IVoter.NotGovernor.selector);
        voter.whitelistNFT(1, true);
    }

    // ─── createGauge ─────────────────────────────────────────────────────────

    function test_CreateGaugeByGovernorBypassesUnlistedTargetCheck() public {
        MockERC20 unlistedVault = new MockERC20("Unlisted", "UNL", 18);
        uint256 id = vaultFactory.idOf(address(unlistedVault));
        assertFalse(vaultFactory.isTarget(id));

        address gauge = voter.createGauge(address(vaultFactory), id);
        assertTrue(voter.isGauge(gauge));
        assertEq(voter.gauges(address(unlistedVault)), gauge);

        uint256 otherId = vaultFactory.idOf(makeAddr("otherUnlisted"));
        vm.prank(alice);
        vm.expectRevert(IVoter.NotATarget.selector);
        voter.createGauge(address(vaultFactory), otherId);
    }

    /// @dev Previously the governor could register a gauge on address(0) for an unregistered lending pool
    function test_RevertWhen_CreateGaugeForZeroTargetEvenByGovernor() public {
        assertEq(loanController.getPool(2), address(0));
        vm.expectRevert(IVoter.NotATarget.selector);
        voter.createGauge(address(lendingFactory), 2);
    }

    function test_CreateGaugeByNonGovernorForRegisteredPool() public {
        vm.prank(alice);
        address gauge = voter.createGauge(address(lendingFactory), 1);
        assertEq(voter.gauges(pool1), gauge);
    }

    function test_RevertWhen_CreateGaugeByNonGovernorForUnregisteredPool() public {
        vm.prank(alice);
        vm.expectRevert(IVoter.NotATarget.selector);
        voter.createGauge(address(lendingFactory), 99);
    }

    function test_RevertWhen_CreateGaugeTwiceForSamePool() public {
        _createGaugeForPool1();
        vm.expectRevert(IVoter.GaugeExists.selector);
        voter.createGauge(address(lendingFactory), 1);
    }

    function test_RevertWhen_CreateGaugeWithUnapprovedFactory() public {
        LendingProductFactory rogueFactory = new LendingProductFactory(address(loanController));
        vm.expectRevert(IVoter.FactoryPathNotApproved.selector);
        voter.createGauge(address(rogueFactory), 1);
    }

    function test_CreateGauge_eachProductGetsItsGaugeType() public {
        MerkleGauge lendingGauge = MerkleGauge(_createGaugeForPool1());
        assertEq(lendingGauge.target(), pool1);
        assertEq(lendingGauge.gaugeFactory(), address(lendingGaugeFactory));
        assertEq(lendingGauge.trackBps(GaugeIds.COLLATERAL), 4_000);
        assertEq(lendingGauge.trackBps(GaugeIds.BORROW), 6_000);

        StakingGauge vaultGauge =
            StakingGauge(voter.createGauge(address(vaultFactory), vaultFactory.idOf(address(vault))));
        assertEq(vaultGauge.stakingToken(), address(vault));
        assertEq(vaultGauge.voter(), address(voter));

        MerkleGauge rwaGauge = MerkleGauge(voter.createGauge(address(rwaFactory), rwaFactory.idOf(address(rwaToken))));
        assertEq(rwaGauge.target(), address(rwaToken));
        assertEq(rwaGauge.trackBps(GaugeIds.HOLDERS), 10_000);
        assertEq(voter.length(), 3);
    }

    // ─── gauge governance goes through Voter.governor() ───────────────────────

    function test_GaugeSettingsFollowVoterGovernor() public {
        MerkleGauge gauge = MerkleGauge(_createGaugeForPool1());
        bytes32[] memory ids = new bytes32[](2);
        uint256[] memory bps = new uint256[](2);
        (ids[0], bps[0]) = (GaugeIds.COLLATERAL, 5_000);
        (ids[1], bps[1]) = (GaugeIds.BORROW, 5_000);

        vm.prank(alice);
        vm.expectRevert(BaseGauge.NotGovernor.selector);
        gauge.setTracks(ids, bps);

        gauge.setTracks(ids, bps); // this test contract is the governor
        assertEq(gauge.trackBps(GaugeIds.BORROW), 5_000);

        voter.setGovernor(alice);
        vm.expectRevert(BaseGauge.NotGovernor.selector);
        gauge.setTracks(ids, bps);
        vm.prank(alice);
        gauge.setTracks(ids, bps);
    }

    // ─── killGauge / reviveGauge ─────────────────────────────────────────────

    function test_KillGaugeReturnsClaimableToEmissionsController() public {
        address gauge = _createGaugeForPool1();
        uint256 tokenId = _createLockFor(alice, 1_000 ether);
        address[] memory targetVote = new address[](1);
        uint256[] memory weights = new uint256[](1);
        targetVote[0] = pool1;
        weights[0] = 1;
        vm.prank(alice);
        voter.vote(tokenId, targetVote, weights);

        _notifyReward(1_000 ether);
        voter.updateFor(gauge); // claimable[] only refreshes when _updateFor runs

        uint256 emissionsControllerBalanceBefore = town.balanceOf(address(emissionsController));
        uint256 claimableBefore = voter.claimable(gauge);
        assertGt(claimableBefore, 0);

        voter.killGauge(gauge);

        assertFalse(voter.isAlive(gauge));
        assertEq(voter.claimable(gauge), 0);
        assertEq(town.balanceOf(address(emissionsController)), emissionsControllerBalanceBefore + claimableBefore);
    }

    function test_RevertWhen_KillGaugeByNonCouncil() public {
        address gauge = _createGaugeForPool1();
        vm.prank(alice);
        vm.expectRevert(IVoter.NotEmergencyCouncil.selector);
        voter.killGauge(gauge);
    }

    function test_RevertWhen_KillGaugeAlreadyKilled() public {
        address gauge = _createGaugeForPool1();
        voter.killGauge(gauge);
        vm.expectRevert(IVoter.GaugeAlreadyKilled.selector);
        voter.killGauge(gauge);
    }

    function test_ReviveGauge() public {
        address gauge = _createGaugeForPool1();
        voter.killGauge(gauge);
        voter.reviveGauge(gauge);
        assertTrue(voter.isAlive(gauge));
    }

    function test_RevertWhen_ReviveGaugeNotKilled() public {
        address gauge = _createGaugeForPool1();
        vm.expectRevert(IVoter.GaugeAlreadyRevived.selector);
        voter.reviveGauge(gauge);
    }

    // ─── vote / reset / poke ─────────────────────────────────────────────────

    function test_VoteRecordsWeightsAndDeposits() public {
        address gauge = _createGaugeForPool1();
        uint256 tokenId = _createLockFor(alice, 1_000 ether);
        uint256 veWeight = ve.balanceOfNFT(tokenId);

        address[] memory targetVote = new address[](1);
        uint256[] memory weights = new uint256[](1);
        targetVote[0] = pool1;
        weights[0] = 1;

        vm.prank(alice);
        voter.vote(tokenId, targetVote, weights);

        assertEq(voter.usedWeights(tokenId), veWeight);
        assertEq(voter.weights(pool1), veWeight);
        assertEq(voter.votes(tokenId, pool1), veWeight);
        assertEq(voter.totalWeight(), veWeight);
        assertEq(voter.lastVoted(tokenId), block.timestamp);
        assertTrue(gauge != address(0));
    }

    function test_RevertWhen_VoteByNonOwner() public {
        _createGaugeForPool1();
        uint256 tokenId = _createLockFor(alice, 1_000 ether);
        address[] memory targetVote = new address[](1);
        uint256[] memory weights = new uint256[](1);
        targetVote[0] = pool1;
        weights[0] = 1;

        vm.prank(bob);
        vm.expectRevert(IVoter.NotApprovedOrOwner.selector);
        voter.vote(tokenId, targetVote, weights);
    }

    function test_RevertWhen_VoteWithUnequalLengths() public {
        _createGaugeForPool1();
        uint256 tokenId = _createLockFor(alice, 1_000 ether);
        address[] memory targetVote = new address[](1);
        uint256[] memory weights = new uint256[](2);
        targetVote[0] = pool1;

        vm.prank(alice);
        vm.expectRevert(IVoter.UnequalLengths.selector);
        voter.vote(tokenId, targetVote, weights);
    }

    function test_RevertWhen_VoteExceedsMaxVotingNum() public {
        uint256 tokenId = _createLockFor(alice, 1_000 ether);
        address[] memory targetVote = new address[](31);
        uint256[] memory weights = new uint256[](31);
        for (uint256 i = 0; i < 31; i++) {
            targetVote[i] = address(uint160(i + 1));
            weights[i] = 1;
        }

        vm.prank(alice);
        vm.expectRevert(IVoter.TooManyTargets.selector);
        voter.vote(tokenId, targetVote, weights);
    }

    function test_RevertWhen_VoteForNonexistentGauge() public {
        uint256 tokenId = _createLockFor(alice, 1_000 ether);
        address[] memory targetVote = new address[](1);
        uint256[] memory weights = new uint256[](1);
        targetVote[0] = pool1; // no gauge created for pool1 in this test

        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(IVoter.GaugeDoesNotExist.selector, pool1));
        voter.vote(tokenId, targetVote, weights);
    }

    function test_RevertWhen_VoteTwiceInSameEpoch() public {
        _createGaugeForPool1();
        uint256 tokenId = _createLockFor(alice, 1_000 ether);
        address[] memory targetVote = new address[](1);
        uint256[] memory weights = new uint256[](1);
        targetVote[0] = pool1;
        weights[0] = 1;

        vm.startPrank(alice);
        voter.vote(tokenId, targetVote, weights);
        vm.expectRevert(IVoter.AlreadyVotedOrDeposited.selector);
        voter.vote(tokenId, targetVote, weights);
        vm.stopPrank();
    }

    function test_RevertWhen_VoteBeforeVoteWindowOpens() public {
        _createGaugeForPool1();
        uint256 tokenId = _createLockFor(alice, 1_000 ether);
        // Rewind to just before this epoch's voting window opened.
        vm.warp(Constants.EPOCH * (t0 / Constants.EPOCH));

        address[] memory targetVote = new address[](1);
        uint256[] memory weights = new uint256[](1);
        targetVote[0] = pool1;
        weights[0] = 1;

        vm.prank(alice);
        vm.expectRevert(IVoter.DistributeWindow.selector);
        voter.vote(tokenId, targetVote, weights);
    }

    function test_ResetClearsVotesInNextEpoch() public {
        _createGaugeForPool1();
        uint256 tokenId = _createLockFor(alice, 1_000 ether);
        address[] memory targetVote = new address[](1);
        uint256[] memory weights = new uint256[](1);
        targetVote[0] = pool1;
        weights[0] = 1;

        vm.prank(alice);
        voter.vote(tokenId, targetVote, weights);

        _nextEpoch();

        vm.prank(alice);
        voter.reset(tokenId);

        assertEq(voter.usedWeights(tokenId), 0);
        assertEq(voter.weights(pool1), 0);
        assertEq(voter.votes(tokenId, pool1), 0);
        assertEq(voter.totalWeight(), 0);
    }

    function test_PokeRecomputesWeightsSameEpoch() public {
        _createGaugeForPool1();
        uint256 tokenId = _createLockFor(alice, 1_000 ether);
        address[] memory targetVote = new address[](1);
        uint256[] memory weights = new uint256[](1);
        targetVote[0] = pool1;
        weights[0] = 1;

        vm.prank(alice);
        voter.vote(tokenId, targetVote, weights);
        uint256 usedBefore = voter.usedWeights(tokenId);

        vm.prank(alice);
        voter.poke(tokenId);

        assertEq(voter.usedWeights(tokenId), usedBefore);
        assertEq(voter.weights(pool1), usedBefore);
    }

    // ─── notifyRewardAmount / distribute ─────────────────────────────────────

    function test_RevertWhen_NotifyRewardAmountByNonEmissionsController() public {
        vm.expectRevert(IVoter.NotEmissionsController.selector);
        voter.notifyRewardAmount(1 ether);
    }

    function test_NotifyRewardAmountByEmissionsControllerPullsTokensAndUpdatesIndex() public {
        _createGaugeForPool1();
        uint256 tokenId = _createLockFor(alice, 1_000 ether);
        address[] memory targetVote = new address[](1);
        uint256[] memory weights = new uint256[](1);
        targetVote[0] = pool1;
        weights[0] = 1;
        vm.prank(alice);
        voter.vote(tokenId, targetVote, weights);

        _notifyReward(100 ether);
        voter.updateFor(voter.gauges(pool1)); // claimable[] only refreshes when _updateFor runs

        assertEq(town.balanceOf(address(voter)), 100 ether);
        assertGt(voter.claimable(voter.gauges(pool1)), 0);
    }

    function test_DistributeSendsClaimableToGaugeByRange() public {
        address gauge = _createGaugeForPool1();
        uint256 tokenId = _createLockFor(alice, 1_000 ether);
        address[] memory targetVote = new address[](1);
        uint256[] memory weights = new uint256[](1);
        targetVote[0] = pool1;
        weights[0] = 1;
        vm.prank(alice);
        voter.vote(tokenId, targetVote, weights);

        _notifyReward(1_000 ether);

        voter.distribute(0, voter.length());

        assertApproxEqAbs(town.balanceOf(gauge), 1_000 ether, 1e6);
        assertEq(voter.claimable(gauge), 0);
    }

    function test_DistributeSendsClaimableToGaugeByArray() public {
        address gauge = _createGaugeForPool1();
        uint256 tokenId = _createLockFor(alice, 1_000 ether);
        address[] memory targetVote = new address[](1);
        uint256[] memory weights = new uint256[](1);
        targetVote[0] = pool1;
        weights[0] = 1;
        vm.prank(alice);
        voter.vote(tokenId, targetVote, weights);

        _notifyReward(1_000 ether);

        address[] memory gauges = new address[](1);
        gauges[0] = gauge;
        voter.distribute(gauges);

        assertApproxEqAbs(town.balanceOf(gauge), 1_000 ether, 1e6);
    }

    // ─── claim access control ────────────────────────────────────────────────

    function test_RevertWhen_ClaimIncentivesByNonOwner() public {
        uint256 tokenId = _createLockFor(alice, 1_000 ether);
        address[] memory incentives = new address[](0);
        address[][] memory tokens = new address[][](0);

        vm.prank(bob);
        vm.expectRevert(IVoter.NotApprovedOrOwner.selector);
        voter.claimIncentives(incentives, tokens, tokenId);
    }

    function test_RevertWhen_ClaimFeesByNonOwner() public {
        uint256 tokenId = _createLockFor(alice, 1_000 ether);
        address[] memory fees = new address[](0);
        address[][] memory tokens = new address[][](0);

        vm.prank(bob);
        vm.expectRevert(IVoter.NotApprovedOrOwner.selector);
        voter.claimFees(fees, tokens, tokenId);
    }

    // ─── end to end: vote -> distribute -> users earn ─────────────────────────

    function _voteFor(address target, uint256 amount) internal {
        uint256 tokenId = _createLockFor(alice, amount);
        address[] memory targetVote = new address[](1);
        uint256[] memory weights = new uint256[](1);
        targetVote[0] = target;
        weights[0] = 1;
        vm.prank(alice);
        voter.vote(tokenId, targetVote, weights);
    }

    function test_EndToEnd_VaultStakersEarnEmissions() public {
        StakingGauge gauge = StakingGauge(voter.createGauge(address(vaultFactory), vaultFactory.idOf(address(vault))));
        _voteFor(address(vault), 1_000 ether);
        _notifyReward(1_000 ether);
        voter.distribute(0, voter.length());
        uint256 streamed = town.balanceOf(address(gauge));
        assertApproxEqAbs(streamed, 1_000 ether, 1e6);

        // bob stakes vault shares after the stream starts and earns until it ends
        vault.mint(bob, 500e6);
        vm.startPrank(bob);
        vault.approve(address(gauge), 500e6);
        gauge.deposit(500e6);
        vm.stopPrank();
        // via_ir may re-read TIMESTAMP after vm.warp, so read the cheatcode-tracked time explicitly
        uint256 startedAt = vm.getBlockTimestamp();
        vm.warp(gauge.periodFinish());

        uint256 expected = (gauge.periodFinish() - startedAt) * gauge.rewardRate();
        vm.prank(bob);
        gauge.getReward();
        assertApproxEqRel(town.balanceOf(bob), expected, 1e12);
    }

    function test_EndToEnd_RwaHoldersClaimViaMerkle() public {
        MerkleGauge gauge = MerkleGauge(voter.createGauge(address(rwaFactory), rwaFactory.idOf(address(rwaToken))));
        _voteFor(address(rwaToken), 1_000 ether);
        _notifyReward(1_000 ether);
        voter.distribute(0, voter.length());
        assertGt(gauge.trackRewardRate(GaugeIds.HOLDERS), 0);

        // backend snapshots RWA holders and publishes cumulative entitlements
        bytes32 bobLeaf = keccak256(bytes.concat(keccak256(abi.encode(block.chainid, address(gauge), bob, 300 ether))));
        bytes32 carolLeaf =
            keccak256(bytes.concat(keccak256(abi.encode(block.chainid, address(gauge), makeAddr("carol"), 200 ether))));
        gauge.setMerkleRoot(
            bobLeaf < carolLeaf
                ? keccak256(abi.encodePacked(bobLeaf, carolLeaf))
                : keccak256(abi.encodePacked(carolLeaf, bobLeaf))
        );
        bytes32[] memory proof = new bytes32[](1);
        proof[0] = carolLeaf;

        gauge.getReward(bob, 300 ether, proof);
        assertEq(town.balanceOf(bob), 300 ether);
    }
}
