// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {IStakingGauge} from "../interfaces/IStakingGauge.sol";
import {IVoter} from "../interfaces/IVoter.sol";
import {BaseGauge} from "./BaseGauge.sol";

/// @title StakingGauge
/// @notice Gauge for products that give users a receipt token: vault shares now, LP tokens or similar later.
///         Users stake the receipt token here and earn the emission stream pro rata to stake and time
///         (Synthetix StakingRewards accounting), fully onchain.
/// @dev Rewards streamed while nothing is staked are not distributed and stay in the gauge.
///      Assumes stakingToken is a standard ERC20 (no fee on transfer, no rebasing): vault shares qualify.
contract StakingGauge is IStakingGauge, BaseGauge {
    using SafeERC20 for IERC20;

    uint256 private constant PRECISION = 1e18;

    /// @inheritdoc IStakingGauge
    uint256 public totalSupply;
    /// @inheritdoc IStakingGauge
    uint256 public rewardPerTokenStored;
    /// @inheritdoc IStakingGauge
    mapping(address account => uint256 amount) public balanceOf;
    /// @inheritdoc IStakingGauge
    mapping(address account => uint256 rewardPerToken) public userRewardPerTokenPaid;
    /// @inheritdoc IStakingGauge
    mapping(address account => uint256 amount) public rewards;

    constructor(address _voter, address _rewardToken, address _stakingToken)
        BaseGauge(_voter, _rewardToken, _stakingToken)
    {
        // otherwise staked principal would count as reward backing in _rewardBalance
        if (_stakingToken == _rewardToken) revert StakingTokenIsRewardToken();
    }

    /// @inheritdoc IStakingGauge
    function stakingToken() external view returns (address) {
        return target;
    }

    /// @inheritdoc IStakingGauge
    function rewardPerToken() public view returns (uint256) {
        if (totalSupply == 0) return rewardPerTokenStored;
        return
            rewardPerTokenStored + ((lastTimeRewardApplicable() - lastUpdateTime) * rewardRate * PRECISION)
                / totalSupply;
    }

    /// @inheritdoc IStakingGauge
    function earned(address _account) public view returns (uint256) {
        return
            rewards[_account] + (balanceOf[_account] * (rewardPerToken() - userRewardPerTokenPaid[_account]))
                / PRECISION;
    }

    /// @inheritdoc IStakingGauge
    function deposit(uint256 _amount) external {
        _deposit(_amount, msg.sender);
    }

    /// @inheritdoc IStakingGauge
    function deposit(uint256 _amount, address _recipient) external {
        _deposit(_amount, _recipient);
    }

    /// @inheritdoc IStakingGauge
    function withdraw(uint256 _amount) external nonReentrant {
        if (_amount == 0) revert ZeroAmount();
        _updateReward(msg.sender);
        uint256 balance = balanceOf[msg.sender];
        if (balance < _amount) revert InsufficientBalance();

        unchecked {
            // _amount <= balance <= totalSupply
            balanceOf[msg.sender] = balance - _amount;
            totalSupply -= _amount;
        }
        IERC20(target).safeTransfer(msg.sender, _amount);

        emit Withdraw(msg.sender, _amount);
    }

    /// @inheritdoc IStakingGauge
    function getReward() external nonReentrant {
        _updateReward(msg.sender);
        uint256 reward = rewards[msg.sender];
        if (reward == 0) return;

        rewards[msg.sender] = 0;
        IERC20(rewardToken).safeTransfer(msg.sender, reward);

        emit ClaimRewards(msg.sender, reward);
    }

    function _deposit(uint256 _amount, address _recipient) internal nonReentrant {
        if (_amount == 0) revert ZeroAmount();
        if (_recipient == address(0)) revert ZeroAddress();
        if (!IVoter(voter).isAlive(address(this))) revert NotAlive();
        _updateReward(_recipient);

        IERC20(target).safeTransferFrom(msg.sender, address(this), _amount);
        totalSupply += _amount;
        balanceOf[_recipient] += _amount;

        emit Deposit(msg.sender, _recipient, _amount);
    }

    function _updateReward(address _account) internal {
        uint256 rpt = rewardPerToken();
        rewardPerTokenStored = rpt;
        lastUpdateTime = lastTimeRewardApplicable();
        rewards[_account] = earned(_account);
        userRewardPerTokenPaid[_account] = rpt;
    }

    /// @dev Accrue the old stream before BaseGauge replaces rewardRate / lastUpdateTime
    function _beforeNotify() internal override {
        rewardPerTokenStored = rewardPerToken();
    }
}
