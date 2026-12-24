// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuardTransient} from "@openzeppelin/contracts/utils/ReentrancyGuardTransient.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {TownsquareTimeLibrary} from "../libraries/TownsquareTimeLibrary.sol";
import {IGauge} from "../interfaces/IGauge.sol";
import {IGaugeFactory} from "../interfaces/factories/IGaugeFactory.sol";
import {IVoter} from "../interfaces/IVoter.sol";

/// @title BaseGauge
/// @notice Emission intake shared by every gauge type: Voter (or the factory's notifyAdmin) funds the gauge and the
///         amount, plus whatever was still streaming, is spread evenly until the end of the current epoch.
///         Gauge types differ only in how that stream is paid out to users (merkle claims, staking, ...).
abstract contract BaseGauge is IGauge, ReentrancyGuardTransient {
    using SafeERC20 for IERC20;

    /// @inheritdoc IGauge
    address public immutable voter;
    /// @inheritdoc IGauge
    address public immutable gaugeFactory;
    /// @inheritdoc IGauge
    address public immutable rewardToken;
    /// @inheritdoc IGauge
    address public immutable target;

    /// @inheritdoc IGauge
    uint256 public periodFinish;
    /// @notice rewardToken streamed per second in the current period
    uint256 public rewardRate;
    /// @notice Last time the reward stream was (re)set or, for staking gauges, accrued
    uint256 public lastUpdateTime;

    error NotVoter();
    error NotGovernor();
    error NotAuthorized();
    error ZeroAmount();
    error ZeroAddress();
    error ZeroRewardRate();
    error RewardRateTooHigh();

    event NotifyReward(address indexed from, uint256 amount, uint256 rewardRate, uint256 periodFinish);

    modifier onlyGovernor() {
        if (msg.sender != IVoter(voter).governor()) revert NotGovernor();
        _;
    }

    constructor(address _voter, address _rewardToken, address _target) {
        if (_voter == address(0) || _rewardToken == address(0) || _target == address(0)) revert ZeroAddress();
        voter = _voter;
        rewardToken = _rewardToken;
        target = _target;
        gaugeFactory = msg.sender;
    }

    /// @inheritdoc IGauge
    function notifyRewardAmount(uint256 _amount) external nonReentrant {
        if (msg.sender != voter) revert NotVoter();
        _notifyRewardAmount(msg.sender, _amount);
    }

    /// @inheritdoc IGauge
    function notifyRewardWithoutClaim(uint256 _amount) external nonReentrant {
        if (msg.sender != IGaugeFactory(gaugeFactory).notifyAdmin()) revert NotAuthorized();
        _notifyRewardAmount(msg.sender, _amount);
    }

    /// @inheritdoc IGauge
    function left() external view returns (uint256) {
        if (block.timestamp >= periodFinish) return 0;
        return (periodFinish - block.timestamp) * rewardRate;
    }

    /// @notice min(now, periodFinish): rewards stop accruing once the period has ended
    function lastTimeRewardApplicable() public view returns (uint256) {
        return Math.min(block.timestamp, periodFinish);
    }

    function _notifyRewardAmount(address _sender, uint256 _amount) internal {
        if (_amount == 0) revert ZeroAmount();
        _beforeNotify();

        uint256 timestamp = block.timestamp;
        uint256 duration = TownsquareTimeLibrary.epochNext(timestamp) - timestamp;

        IERC20(rewardToken).safeTransferFrom(_sender, address(this), _amount);

        uint256 total = _amount;
        if (timestamp < periodFinish) total += (periodFinish - timestamp) * rewardRate;
        uint256 rate = total / duration;
        if (rate == 0) revert ZeroRewardRate();
        // keeps the rate backed by tokens actually held, which also bounds it against overflow
        if (rate > _rewardBalance() / duration) revert RewardRateTooHigh();

        rewardRate = rate;
        lastUpdateTime = timestamp;
        periodFinish = timestamp + duration;

        _afterNotify(rate);
        emit NotifyReward(_sender, _amount, rate, timestamp + duration);
    }

    /// @dev Hook run before the stream is reset, e.g. to checkpoint accrued staking rewards
    function _beforeNotify() internal virtual {}

    /// @dev Hook run after the new stream is set, e.g. to split it into reward tracks
    function _afterNotify(uint256 _rate) internal virtual {}

    /// @dev rewardToken held by the gauge that backs rewards (excludes any user deposits of the same token)
    function _rewardBalance() internal view virtual returns (uint256) {
        return IERC20(rewardToken).balanceOf(address(this));
    }
}
