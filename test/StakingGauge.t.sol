// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {StakingGauge} from "../src/gauges/StakingGauge.sol";
import {BaseGauge} from "../src/gauges/BaseGauge.sol";
import {IStakingGauge} from "../src/interfaces/IStakingGauge.sol";
import {StakingGaugeFactory} from "../src/factories/StakingGaugeFactory.sol";
import {Constants} from "../src/libraries/Constants.sol";
import {MockERC20} from "./mocks/MockERC20.sol";

/// @notice StakingGauge: stake vault shares, earn the emission stream pro rata to stake and time.
///         This test contract plays the Voter (notifyRewardAmount, governor(), isAlive()).
contract StakingGaugeTest is Test {
    MockERC20 private town;
    MockERC20 private vaultShares;
    StakingGaugeFactory private factory;
    StakingGauge private gauge;
    bool private alive = true;

    address private alice = makeAddr("alice");
    address private bob = makeAddr("bob");

    uint256 private constant STAKE = 100e6; // 6-decimal vault shares (e.g. a USDC vault)
    uint256 private constant REWARD = 1_200 ether;

    function governor() external view returns (address) {
        return address(this);
    }

    function isAlive(address) external view returns (bool) {
        return alive;
    }

    function setUp() public {
        vm.warp(10 * Constants.EPOCH + 1 days);
        town = new MockERC20("Town", "TOWN", 18);
        vaultShares = new MockERC20("Vault Share", "vUSDC", 6);
        factory = new StakingGaugeFactory();
        gauge = StakingGauge(factory.createGauge(address(vaultShares), address(town)));

        vaultShares.mint(alice, STAKE * 10);
        vaultShares.mint(bob, STAKE * 10);
        vm.prank(alice);
        vaultShares.approve(address(gauge), type(uint256).max);
        vm.prank(bob);
        vaultShares.approve(address(gauge), type(uint256).max);
    }

    function _notify(uint256 amount) private {
        town.mint(address(this), amount);
        town.approve(address(gauge), amount);
        gauge.notifyRewardAmount(amount);
    }

    function _stake(address who, uint256 amount) private {
        vm.prank(who);
        gauge.deposit(amount);
    }

    function test_createGauge_stakingTokenIsTarget() public view {
        assertEq(gauge.stakingToken(), address(vaultShares));
        assertEq(gauge.target(), address(vaultShares));
        assertEq(gauge.voter(), address(this));
    }

    function test_deposit_withdraw_movesSharesAndBalances() public {
        _stake(alice, STAKE);
        assertEq(gauge.balanceOf(alice), STAKE);
        assertEq(gauge.totalSupply(), STAKE);
        assertEq(vaultShares.balanceOf(address(gauge)), STAKE);

        vm.prank(alice);
        gauge.withdraw(STAKE / 4);
        assertEq(gauge.balanceOf(alice), (STAKE * 3) / 4);
        assertEq(vaultShares.balanceOf(alice), STAKE * 10 - (STAKE * 3) / 4);
    }

    function test_deposit_forRecipient_creditsRecipient() public {
        vm.prank(alice);
        gauge.deposit(STAKE, bob);
        assertEq(gauge.balanceOf(bob), STAKE);
        assertEq(gauge.balanceOf(alice), 0);
    }

    function test_singleStaker_earnsWholeStreamByPeriodEnd() public {
        _stake(alice, STAKE);
        _notify(REWARD);
        vm.warp(gauge.periodFinish() + 1 days);

        uint256 earned = gauge.earned(alice);
        // only rounding dust from rate = REWARD / duration is lost
        assertApproxEqAbs(earned, REWARD, gauge.periodFinish());

        vm.prank(alice);
        gauge.getReward();
        assertEq(town.balanceOf(alice), earned);
        assertEq(gauge.earned(alice), 0);
    }

    function test_twoStakers_splitProRataToStakeAndTime() public {
        _stake(alice, STAKE);
        _stake(bob, STAKE * 3);
        _notify(REWARD);
        uint256 half = (gauge.periodFinish() - block.timestamp) / 2;

        vm.warp(block.timestamp + half);
        // bob leaves halfway: first half split 1:3, second half all alice
        vm.prank(bob);
        gauge.withdraw(STAKE * 3);
        vm.warp(gauge.periodFinish());

        // alice gets 1/4 of the first half plus all of the second half
        uint256 firstHalf = half * gauge.rewardRate();
        uint256 rest = REWARD - firstHalf;
        assertApproxEqRel(gauge.earned(alice), firstHalf / 4 + rest, 1e15);
        assertApproxEqRel(gauge.earned(bob), (firstHalf * 3) / 4, 1e15);
    }

    function test_rewardsStopAtPeriodFinish() public {
        _stake(alice, STAKE);
        _notify(REWARD);
        vm.warp(gauge.periodFinish());
        uint256 atFinish = gauge.earned(alice);
        vm.warp(block.timestamp + 30 days);
        assertEq(gauge.earned(alice), atFinish);
    }

    function test_notifyMidPeriod_keepsAccruedRewards() public {
        _stake(alice, STAKE);
        _notify(REWARD);
        vm.warp(block.timestamp + 7 days);
        uint256 before = gauge.earned(alice);

        _notify(REWARD);
        assertEq(gauge.earned(alice), before, "re-notify must not change what was already earned");
    }

    function test_killedGauge_blocksDepositButAllowsWithdrawAndClaim() public {
        _stake(alice, STAKE);
        _notify(REWARD);
        vm.warp(block.timestamp + 1 days);
        alive = false;

        vm.prank(bob);
        vm.expectRevert(IStakingGauge.NotAlive.selector);
        gauge.deposit(STAKE);

        vm.startPrank(alice);
        gauge.withdraw(STAKE);
        gauge.getReward();
        vm.stopPrank();
        assertEq(vaultShares.balanceOf(alice), STAKE * 10);
        assertGt(town.balanceOf(alice), 0);
    }

    function test_RevertWhen_withdrawMoreThanStaked() public {
        _stake(alice, STAKE);
        vm.prank(alice);
        vm.expectRevert(IStakingGauge.InsufficientBalance.selector);
        gauge.withdraw(STAKE + 1);
    }

    function test_RevertWhen_zeroAmounts() public {
        vm.startPrank(alice);
        vm.expectRevert(BaseGauge.ZeroAmount.selector);
        gauge.deposit(0);
        vm.expectRevert(BaseGauge.ZeroAmount.selector);
        gauge.withdraw(0);
        vm.stopPrank();
    }

    function test_RevertWhen_stakingTokenIsRewardToken() public {
        vm.expectRevert(IStakingGauge.StakingTokenIsRewardToken.selector);
        factory.createGauge(address(town), address(town));
    }

    function test_RevertWhen_notifyByNonVoter() public {
        vm.prank(alice);
        vm.expectRevert(BaseGauge.NotVoter.selector);
        gauge.notifyRewardAmount(1 ether);
    }

    function test_notifyRewardWithoutClaim_byNotifyAdmin() public {
        // factory deployer (this contract) is notifyAdmin
        town.mint(address(this), REWARD);
        town.approve(address(gauge), REWARD);
        gauge.notifyRewardWithoutClaim(REWARD);
        assertGt(gauge.rewardRate(), 0);

        vm.prank(alice);
        vm.expectRevert(BaseGauge.NotAuthorized.selector);
        gauge.notifyRewardWithoutClaim(1);
    }

    /// @dev Sum of everything paid out never exceeds what was streamed
    function testFuzz_payoutsNeverExceedStream(uint96 aStake, uint96 bStake, uint32 dt1, uint32 dt2) public {
        aStake = uint96(bound(aStake, 1, STAKE * 10));
        bStake = uint96(bound(bStake, 1, STAKE * 10));
        _stake(alice, aStake);
        _notify(REWARD);
        vm.warp(block.timestamp + bound(dt1, 0, Constants.EPOCH));
        _stake(bob, bStake);
        vm.warp(block.timestamp + bound(dt2, 0, Constants.EPOCH));

        vm.prank(alice);
        gauge.getReward();
        vm.prank(bob);
        gauge.getReward();
        assertLe(town.balanceOf(alice) + town.balanceOf(bob), REWARD);
    }
}
