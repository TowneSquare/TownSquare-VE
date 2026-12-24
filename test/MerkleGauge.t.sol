// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {MerkleGauge} from "../src/gauges/MerkleGauge.sol";
import {BaseGauge} from "../src/gauges/BaseGauge.sol";
import {IMerkleGauge} from "../src/interfaces/IMerkleGauge.sol";
import {MerkleGaugeFactory} from "../src/factories/MerkleGaugeFactory.sol";
import {GaugeIds} from "../src/libraries/GaugeIds.sol";
import {Constants} from "../src/libraries/Constants.sol";
import {MockERC20} from "./mocks/MockERC20.sol";

/// @notice MerkleGauge: reward tracks + cumulative merkle claims.
///         This test contract plays the Voter, and its governor() (governor-only calls check Voter.governor()).
contract MerkleGaugeTest is Test {
    MockERC20 private town;
    MerkleGaugeFactory private factory;
    MerkleGauge private gauge;

    address private alice = makeAddr("alice");
    address private bob = makeAddr("bob");
    address private relayer = makeAddr("relayer");
    address private pool = makeAddr("lendingPool");
    address private governorAddr;

    uint256 private constant GAUGE_BALANCE = 1_000 ether;

    event Claimed(address indexed account, uint256 amount, uint256 cumulativeAmount);

    function governor() external view returns (address) {
        return governorAddr;
    }

    function setUp() public {
        governorAddr = address(this);
        vm.warp(10 * Constants.EPOCH + 1 days);
        town = new MockERC20("Town", "TOWN", 18);
        factory = new MerkleGaugeFactory(_ids2(GaugeIds.COLLATERAL, GaugeIds.BORROW), _bps2(4_000, 6_000));
        gauge = _newGauge();
    }

    function _newGauge() private returns (MerkleGauge g) {
        g = MerkleGauge(factory.createGauge(pool, address(town)));
        town.mint(address(g), GAUGE_BALANCE);
    }

    function _ids2(bytes32 a, bytes32 b) private pure returns (bytes32[] memory ids) {
        ids = new bytes32[](2);
        (ids[0], ids[1]) = (a, b);
    }

    function _bps2(uint256 a, uint256 b) private pure returns (uint256[] memory bps) {
        bps = new uint256[](2);
        (bps[0], bps[1]) = (a, b);
    }

    function _notify(uint256 amount) private {
        town.mint(address(this), amount);
        town.approve(address(gauge), amount);
        gauge.notifyRewardAmount(amount);
    }

    // ─── Merkle helpers: 2-leaf tree, OZ-compatible (double-hashed leaves, sorted-pair hashing) ─────────

    function _leaf(MerkleGauge g, address account, uint256 cumulative) private view returns (bytes32) {
        return keccak256(bytes.concat(keccak256(abi.encode(block.chainid, address(g), account, cumulative))));
    }

    /// @dev Publishes a root for (alice, aliceCum), (bob, bobCum) on `g`; returns each account's proof
    function _publish(MerkleGauge g, uint256 aliceCum, uint256 bobCum)
        private
        returns (bytes32[] memory aliceProof, bytes32[] memory bobProof)
    {
        bytes32 a = _leaf(g, alice, aliceCum);
        bytes32 b = _leaf(g, bob, bobCum);
        g.setMerkleRoot(a < b ? keccak256(abi.encodePacked(a, b)) : keccak256(abi.encodePacked(b, a)));
        aliceProof = new bytes32[](1);
        aliceProof[0] = b;
        bobProof = new bytes32[](1);
        bobProof[0] = a;
    }

    // ─── setup / tracks ────────────────────────────────────────────────────────

    function test_createGauge_setsTargetVoterAndDefaultTracks() public view {
        assertEq(gauge.target(), pool);
        assertEq(gauge.voter(), address(this));
        assertEq(gauge.gaugeFactory(), address(factory));
        assertEq(gauge.rewardToken(), address(town));
        bytes32[] memory ids = gauge.trackIds();
        assertEq(ids.length, 2);
        assertEq(gauge.trackBps(GaugeIds.COLLATERAL), 4_000);
        assertEq(gauge.trackBps(GaugeIds.BORROW), 6_000);
    }

    function test_notifyRewardAmount_splitsStreamIntoTracks() public {
        uint256 amount = 120 ether;
        _notify(amount);

        uint256 rate = gauge.rewardRate();
        uint256 epochStart = (block.timestamp / Constants.EPOCH) * Constants.EPOCH;
        assertEq(gauge.periodFinish(), epochStart + Constants.EPOCH);
        assertEq(rate, amount / (gauge.periodFinish() - block.timestamp));
        assertEq(gauge.trackRewardRate(GaugeIds.COLLATERAL), (rate * 4_000) / 10_000);
        assertEq(gauge.trackRewardRate(GaugeIds.BORROW), (rate * 6_000) / 10_000);
        assertEq(gauge.trackRewardRateByEpoch(epochStart, GaugeIds.BORROW), (rate * 6_000) / 10_000);
    }

    function test_notifyRewardAmount_midPeriod_rollsOverLeftover() public {
        _notify(100 ether);
        uint256 firstRate = gauge.rewardRate();
        vm.warp(block.timestamp + 1 days);
        uint256 leftover = gauge.left();

        _notify(50 ether);
        uint256 remaining = gauge.periodFinish() - block.timestamp;
        assertEq(gauge.rewardRate(), (50 ether + leftover) / remaining);
        assertGt(gauge.rewardRate(), firstRate);
    }

    function test_setTracks_rwaHolders_replacesTracksAndResplitsRunningStream() public {
        _notify(100 ether);
        bytes32[] memory ids = new bytes32[](1);
        uint256[] memory bps = new uint256[](1);
        (ids[0], bps[0]) = (GaugeIds.HOLDERS, 10_000);

        gauge.setTracks(ids, bps);

        assertEq(gauge.trackIds().length, 1);
        assertEq(gauge.trackBps(GaugeIds.HOLDERS), 10_000);
        assertEq(gauge.trackBps(GaugeIds.COLLATERAL), 0);
        assertEq(gauge.trackRewardRate(GaugeIds.COLLATERAL), 0);
        assertEq(gauge.trackRewardRate(GaugeIds.HOLDERS), gauge.rewardRate());
    }

    function test_RevertWhen_setTracks_invalid() public {
        // sum != 10_000
        vm.expectRevert(IMerkleGauge.InvalidTracks.selector);
        gauge.setTracks(_ids2(GaugeIds.COLLATERAL, GaugeIds.BORROW), _bps2(4_000, 5_000));
        // duplicate id
        vm.expectRevert(IMerkleGauge.InvalidTracks.selector);
        gauge.setTracks(_ids2(GaugeIds.COLLATERAL, GaugeIds.COLLATERAL), _bps2(5_000, 5_000));
        // zero bps
        vm.expectRevert(IMerkleGauge.InvalidTracks.selector);
        gauge.setTracks(_ids2(GaugeIds.COLLATERAL, GaugeIds.BORROW), _bps2(10_000, 0));
        // zero id
        vm.expectRevert(IMerkleGauge.InvalidTracks.selector);
        gauge.setTracks(_ids2(bytes32(0), GaugeIds.BORROW), _bps2(5_000, 5_000));
        // empty
        vm.expectRevert(IMerkleGauge.InvalidTracks.selector);
        gauge.setTracks(new bytes32[](0), new uint256[](0));
        // too many
        uint256 n = gauge.MAX_TRACKS() + 1;
        bytes32[] memory ids = new bytes32[](n);
        uint256[] memory bps = new uint256[](n);
        vm.expectRevert(IMerkleGauge.InvalidTracks.selector);
        gauge.setTracks(ids, bps);
    }

    function test_RevertWhen_setTracksOrRoot_byNonGovernor() public {
        vm.startPrank(alice);
        vm.expectRevert(BaseGauge.NotGovernor.selector);
        gauge.setTracks(_ids2(GaugeIds.COLLATERAL, GaugeIds.BORROW), _bps2(5_000, 5_000));
        vm.expectRevert(BaseGauge.NotGovernor.selector);
        gauge.setMerkleRoot(bytes32(uint256(1)));
        vm.stopPrank();
    }

    function test_RevertWhen_notifyRewardAmount_byNonVoter() public {
        vm.prank(alice);
        vm.expectRevert(BaseGauge.NotVoter.selector);
        gauge.notifyRewardAmount(1 ether);
    }

    function test_RevertWhen_factoryHasInvalidDefaultTracks() public {
        MerkleGaugeFactory bad = new MerkleGaugeFactory(new bytes32[](0), new uint256[](0));
        vm.expectRevert(IMerkleGauge.InvalidTracks.selector);
        bad.createGauge(pool, address(town));
    }

    // ─── cumulative claims ─────────────────────────────────────────────────────

    function test_getReward_firstClaim_paysFullCumulative() public {
        (bytes32[] memory aliceProof,) = _publish(gauge, 100 ether, 50 ether);

        vm.expectEmit(true, false, false, true, address(gauge));
        emit Claimed(alice, 100 ether, 100 ether);
        vm.prank(alice);
        gauge.getReward(alice, 100 ether, aliceProof);

        assertEq(town.balanceOf(alice), 100 ether);
        assertEq(gauge.claimedAmount(alice), 100 ether);
    }

    function test_getReward_newRootWithHigherCumulative_paysOnlyDelta() public {
        (bytes32[] memory p1,) = _publish(gauge, 100 ether, 50 ether);
        gauge.getReward(alice, 100 ether, p1);

        (bytes32[] memory p2,) = _publish(gauge, 150 ether, 80 ether);
        gauge.getReward(alice, 150 ether, p2);

        assertEq(town.balanceOf(alice), 150 ether);
        assertEq(gauge.claimedAmount(alice), 150 ether);
    }

    /// @dev Regression for the snapshot/publication race: a claim on the old root that lands after the backend's
    ///      snapshot but before setMerkleRoot used to be paid again by the new root (alice received 250 of 150).
    function test_getReward_claimDuringRootUpdate_isNotPaidTwice() public {
        (bytes32[] memory p1,) = _publish(gauge, 100 ether, 100 ether);
        gauge.getReward(alice, 100 ether, p1);

        (bytes32[] memory p2, bytes32[] memory bobP2) = _publish(gauge, 150 ether, 150 ether);
        gauge.getReward(alice, 150 ether, p2);
        assertEq(town.balanceOf(alice), 150 ether, "alice paid exactly her cumulative entitlement");

        gauge.getReward(bob, 150 ether, bobP2);
        assertEq(town.balanceOf(bob), 150 ether);
        assertEq(town.balanceOf(address(gauge)), GAUGE_BALANCE - 300 ether);
    }

    function test_getReward_skippedRoots_payEverythingOwedOnce() public {
        _publish(gauge, 100 ether, 0);
        _publish(gauge, 200 ether, 0);
        (bytes32[] memory p3,) = _publish(gauge, 300 ether, 0);

        gauge.getReward(alice, 300 ether, p3);
        assertEq(town.balanceOf(alice), 300 ether);
    }

    function test_getReward_byThirdParty_paysAccountNotCaller() public {
        (bytes32[] memory aliceProof,) = _publish(gauge, 100 ether, 50 ether);

        vm.prank(relayer);
        gauge.getReward(alice, 100 ether, aliceProof);

        assertEq(town.balanceOf(alice), 100 ether);
        assertEq(town.balanceOf(relayer), 0);
    }

    function test_RevertWhen_getReward_replayedOnSameRoot() public {
        (bytes32[] memory aliceProof,) = _publish(gauge, 100 ether, 50 ether);
        gauge.getReward(alice, 100 ether, aliceProof);

        vm.expectRevert(IMerkleGauge.NothingToClaim.selector);
        gauge.getReward(alice, 100 ether, aliceProof);
    }

    function test_RevertWhen_getReward_newRootBelowAlreadyClaimed() public {
        (bytes32[] memory p1,) = _publish(gauge, 100 ether, 50 ether);
        gauge.getReward(alice, 100 ether, p1);

        (bytes32[] memory p2,) = _publish(gauge, 60 ether, 50 ether);
        vm.expectRevert(IMerkleGauge.NothingToClaim.selector);
        gauge.getReward(alice, 60 ether, p2);
    }

    function test_RevertWhen_getReward_amountNotInTree() public {
        (bytes32[] memory aliceProof,) = _publish(gauge, 100 ether, 50 ether);
        vm.expectRevert(IMerkleGauge.InvalidProof.selector);
        gauge.getReward(alice, 101 ether, aliceProof);
    }

    function test_RevertWhen_getReward_proofUsedForOtherAccount() public {
        (bytes32[] memory aliceProof,) = _publish(gauge, 100 ether, 100 ether);
        vm.expectRevert(IMerkleGauge.InvalidProof.selector);
        gauge.getReward(bob, 100 ether, aliceProof);
    }

    function test_RevertWhen_getReward_leafBuiltForAnotherGauge() public {
        MerkleGauge other = _newGauge();
        bytes32 a = _leaf(other, alice, 100 ether);
        bytes32 b = _leaf(other, bob, 100 ether);
        gauge.setMerkleRoot(a < b ? keccak256(abi.encodePacked(a, b)) : keccak256(abi.encodePacked(b, a)));
        bytes32[] memory proof = new bytes32[](1);
        proof[0] = b;

        vm.expectRevert(IMerkleGauge.InvalidProof.selector);
        gauge.getReward(alice, 100 ether, proof);
    }

    function test_RevertWhen_getReward_rootFromAnotherChain() public {
        vm.chainId(97);
        (bytes32[] memory aliceProof,) = _publish(gauge, 100 ether, 50 ether);

        vm.chainId(84_532);
        vm.expectRevert(IMerkleGauge.InvalidProof.selector);
        gauge.getReward(alice, 100 ether, aliceProof);
    }

    function test_RevertWhen_getReward_rootNotSet() public {
        vm.expectRevert(IMerkleGauge.MerkleRootNotSet.selector);
        gauge.getReward(alice, 100 ether, new bytes32[](0));
    }

    function test_RevertWhen_getReward_gaugeUnderfunded() public {
        (bytes32[] memory aliceProof,) = _publish(gauge, GAUGE_BALANCE + 1, 0);
        vm.expectRevert(IMerkleGauge.InsufficientContractBalance.selector);
        gauge.getReward(alice, GAUGE_BALANCE + 1, aliceProof);
    }

    /// @dev However roots and claims interleave, an account is paid exactly its latest claimed cumulative total
    function testFuzz_getReward_totalPaidEqualsCumulative(uint96[4] memory increments, uint8 claimMask) public {
        uint256 cumulative;
        uint256 highestClaimed;
        for (uint256 i; i < increments.length; i++) {
            cumulative += bound(uint256(increments[i]), 0, GAUGE_BALANCE / 8);
            (bytes32[] memory proof,) = _publish(gauge, cumulative, 0);
            if ((claimMask >> i) & 1 == 1) {
                if (cumulative > highestClaimed) {
                    gauge.getReward(alice, cumulative, proof);
                    highestClaimed = cumulative;
                } else {
                    vm.expectRevert(IMerkleGauge.NothingToClaim.selector);
                    gauge.getReward(alice, cumulative, proof);
                }
            }
        }
        assertEq(town.balanceOf(alice), highestClaimed);
        assertEq(gauge.claimedAmount(alice), highestClaimed);
    }
}
