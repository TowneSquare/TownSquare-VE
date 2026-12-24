// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.24;

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {IVotingRewardsFactory} from "./interfaces/factories/IVotingRewardsFactory.sol";
import {IGauge} from "./interfaces/IGauge.sol";
import {IGaugeFactory} from "./interfaces/factories/IGaugeFactory.sol";
import {IEmissionsController} from "./interfaces/IEmissionsController.sol";
import {IProductFactory} from "./interfaces/factories/IProductFactory.sol";
import {IReward} from "./interfaces/IReward.sol";
import {IVoter} from "./interfaces/IVoter.sol";
import {IVotingEscrow} from "./interfaces/IVotingEscrow.sol";
import {IFactoryRegistry} from "./interfaces/factories/IFactoryRegistry.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ERC2771Context} from "@openzeppelin/contracts/metatx/ERC2771Context.sol";
import {ReentrancyGuardTransient} from "@openzeppelin/contracts/utils/ReentrancyGuardTransient.sol";
import {TownsquareTimeLibrary} from "./libraries/TownsquareTimeLibrary.sol";

/// @title TownSquare Voter
/// @author velodrome.finance, Solidly, @figs999, @pegahcarter
/// @notice Manage votes, emission distribution, and gauge creation within the TownSquare ecosystem.
///         Also provides support for depositing and withdrawing from managed veNFTs.
contract Voter is IVoter, ERC2771Context, ReentrancyGuardTransient {
    using SafeERC20 for IERC20;

    /// @inheritdoc IVoter
    address public immutable forwarder;
    /// @inheritdoc IVoter
    address public immutable ve;
    /// @inheritdoc IVoter
    address public immutable factoryRegistry;
    /// @notice Base token of ve contract
    address internal immutable rewardToken;
    /// @notice Rewards are released over 7 days
    uint256 internal constant DURATION = 12 weeks;
    /// @inheritdoc IVoter
    address public emissionsController;
    /// @inheritdoc IVoter
    address public governor;
    /// @inheritdoc IVoter
    address public epochGovernor;
    /// @inheritdoc IVoter
    address public emergencyCouncil;

    /// @inheritdoc IVoter
    uint256 public totalWeight;
    /// @inheritdoc IVoter
    uint256 public maxVotingNum;
    uint256 internal constant MIN_MAXVOTINGNUM = 10;

    /// @dev All targets viable for incentives
    address[] public targets;
    /// @inheritdoc IVoter
    mapping(address => address) public gauges;
    /// @inheritdoc IVoter
    mapping(address => address) public targetForGauge;
    /// @inheritdoc IVoter
    //mapping(address => address) public gaugeToFees;
    /// @inheritdoc IVoter
    mapping(address => address) public gaugeToIncentive;
    /// @inheritdoc IVoter
    mapping(address => uint256) public weights;
    /// @inheritdoc IVoter
    mapping(uint256 => mapping(address => uint256)) public votes;
    /// @dev NFT => List of targets voted for by NFT
    mapping(uint256 => address[]) public targetVote;
    /// @inheritdoc IVoter
    mapping(uint256 => uint256) public usedWeights;
    /// @inheritdoc IVoter
    mapping(uint256 => uint256) public lastVoted;
    /// @inheritdoc IVoter
    mapping(address => bool) public isGauge;
    /// @inheritdoc IVoter
    mapping(address => bool) public isWhitelistedToken;
    /// @inheritdoc IVoter
    mapping(uint256 => bool) public isWhitelistedNFT;
    /// @inheritdoc IVoter
    mapping(address => bool) public isAlive;
    /// @dev Accumulated distributions per vote
    uint256 internal index;
    /// @dev Gauge => Accumulated gauge distributions
    mapping(address => uint256) internal supplyIndex;
    /// @inheritdoc IVoter
    mapping(address => uint256) public claimable;

    constructor(address _forwarder, address _ve, address _factoryRegistry) ERC2771Context(_forwarder) {
        forwarder = _forwarder;
        ve = _ve;
        factoryRegistry = _factoryRegistry;
        rewardToken = IVotingEscrow(_ve).token();
        address _sender = _msgSender();
        emissionsController = _sender;
        governor = _sender;
        epochGovernor = _sender;
        emergencyCouncil = _sender;
        maxVotingNum = 30;
    }

    modifier onlyNewEpoch(uint256 _tokenId) {
        // ensure new epoch since last vote
        if (TownsquareTimeLibrary.epochStart(block.timestamp) <= lastVoted[_tokenId]) revert AlreadyVotedOrDeposited();
        if (block.timestamp <= TownsquareTimeLibrary.epochVoteStart(block.timestamp)) revert DistributeWindow();
        _;
    }

    function epochStart(uint256 _timestamp) external pure returns (uint256) {
        return TownsquareTimeLibrary.epochStart(_timestamp);
    }

    function epochNext(uint256 _timestamp) external pure returns (uint256) {
        return TownsquareTimeLibrary.epochNext(_timestamp);
    }

    function epochVoteStart(uint256 _timestamp) external pure returns (uint256) {
        return TownsquareTimeLibrary.epochVoteStart(_timestamp);
    }

    function epochVoteEnd(uint256 _timestamp) external pure returns (uint256) {
        return TownsquareTimeLibrary.epochVoteEnd(_timestamp);
    }

    /// @dev requires initialization with at least rewardToken
    function initialize(address[] calldata _tokens, address _emissionsController) external {
        if (_msgSender() != emissionsController) revert NotEmissionsController();
        uint256 _length = _tokens.length;
        for (uint256 i = 0; i < _length; i++) {
            _whitelistToken(_tokens[i], true);
        }
        emissionsController = _emissionsController;
    }

    /// @inheritdoc IVoter
    function setEmissionsController(address _emissionsController) external nonReentrant {
        if (_msgSender() != emissionsController) revert NotEmissionsController();
        if (_emissionsController == address(0)) revert ZeroAddress();
        emissionsController = _emissionsController;
    }

    function setGovernor(address _governor) public {
        if (_msgSender() != governor) revert NotGovernor();
        if (_governor == address(0)) revert ZeroAddress();
        governor = _governor;
    }

    /// @inheritdoc IVoter
    function setEpochGovernor(address _epochGovernor) public {
        if (_msgSender() != governor) revert NotGovernor();
        if (_epochGovernor == address(0)) revert ZeroAddress();
        epochGovernor = _epochGovernor;
    }

    /// @inheritdoc IVoter
    function setEmergencyCouncil(address _council) public {
        if (_msgSender() != emergencyCouncil) revert NotEmergencyCouncil();
        if (_council == address(0)) revert ZeroAddress();
        emergencyCouncil = _council;
    }

    /// @inheritdoc IVoter
    function setMaxVotingNum(uint256 _maxVotingNum) external {
        if (_msgSender() != governor) revert NotGovernor();
        if (_maxVotingNum < MIN_MAXVOTINGNUM) {
            revert MaximumVotingNumberTooLow();
        }
        if (_maxVotingNum == maxVotingNum) revert SameValue();
        maxVotingNum = _maxVotingNum;
    }

    /// @inheritdoc IVoter
    function reset(uint256 _tokenId) external onlyNewEpoch(_tokenId) nonReentrant {
        if (!IVotingEscrow(ve).isApprovedOrOwner(msg.sender, _tokenId)) {
            revert NotApprovedOrOwner();
        }
        _reset(_tokenId);
    }

    function _reset(uint256 _tokenId) internal {
        address[] storage _targetVote = targetVote[_tokenId];
        uint256 _targetVoteCnt = _targetVote.length;
        uint256 _totalWeight = 0;

        for (uint256 i = 0; i < _targetVoteCnt; i++) {
            address _target = _targetVote[i];
            uint256 _votes = votes[_tokenId][_target];

            if (_votes != 0) {
                _updateFor(gauges[_target]);
                weights[_target] -= _votes;
                delete votes[_tokenId][_target];
                //IReward(gaugeToFees[gauges[_target]])._withdraw(_votes, _tokenId);
                IReward(gaugeToIncentive[gauges[_target]])._withdraw(_votes, _tokenId);
                _totalWeight += _votes;
                emit Abstained(_msgSender(), _target, _tokenId, _votes, weights[_target], block.timestamp);
            }
        }
        IVotingEscrow(ve).voting(_tokenId, false);
        totalWeight -= _totalWeight;
        usedWeights[_tokenId] = 0;
        delete targetVote[_tokenId];
    }

    /// @inheritdoc IVoter
    function poke(uint256 _tokenId) external nonReentrant {
        address _sender = _msgSender();
        if (!IVotingEscrow(ve).isApprovedOrOwner(_sender, _tokenId)) {
            revert NotApprovedOrOwner();
        }
        if (block.timestamp <= TownsquareTimeLibrary.epochVoteStart(block.timestamp)) revert DistributeWindow();
        uint256 _weight = IVotingEscrow(ve).balanceOfNFT(_tokenId);
        _poke(_tokenId, _weight);
    }

    function _poke(uint256 _tokenId, uint256 _weight) internal {
        address[] memory _targetVote = targetVote[_tokenId];
        uint256 _targetCnt = _targetVote.length;
        uint256[] memory _weights = new uint256[](_targetCnt);

        for (uint256 i = 0; i < _targetCnt; i++) {
            _weights[i] = votes[_tokenId][_targetVote[i]];
        }
        _vote(_tokenId, _weight, _targetVote, _weights);
    }

    function _vote(uint256 _tokenId, uint256 _weight, address[] memory _targetVote, uint256[] memory _weights)
        internal
    {
        _reset(_tokenId);
        uint256 _targetCnt = _targetVote.length;
        uint256 _totalVoteWeight = 0;
        uint256 _totalWeight = 0;
        uint256 _usedWeight = 0;

        for (uint256 i = 0; i < _targetCnt; i++) {
            _totalVoteWeight += _weights[i];
        }

        for (uint256 i = 0; i < _targetCnt; i++) {
            address _target = _targetVote[i];
            address _gauge = gauges[_target];
            if (_gauge == address(0)) revert GaugeDoesNotExist(_target);
            if (!isAlive[_gauge]) revert GaugeNotAlive(_gauge);

            if (isGauge[_gauge]) {
                uint256 _targetWeight = (_weights[i] * _weight) / _totalVoteWeight;
                if (votes[_tokenId][_target] != 0) revert NonZeroVotes();
                if (_targetWeight == 0) revert ZeroBalance();
                _updateFor(_gauge);

                targetVote[_tokenId].push(_target);

                weights[_target] += _targetWeight;
                votes[_tokenId][_target] += _targetWeight;
                //IReward(gaugeToFees[_gauge])._deposit(_targetWeight, _tokenId);
                IReward(gaugeToIncentive[_gauge])._deposit(_targetWeight, _tokenId);
                _usedWeight += _targetWeight;
                _totalWeight += _targetWeight;
                emit Voted(_msgSender(), _target, _tokenId, _targetWeight, weights[_target], block.timestamp);
            }
        }
        if (_usedWeight > 0) IVotingEscrow(ve).voting(_tokenId, true);
        totalWeight += _totalWeight;
        usedWeights[_tokenId] = _usedWeight;
    }

    /// @inheritdoc IVoter
    function vote(uint256 _tokenId, address[] calldata _targetVote, uint256[] calldata _weights)
        external
        onlyNewEpoch(_tokenId)
        nonReentrant
    {
        address _sender = _msgSender();
        if (!IVotingEscrow(ve).isApprovedOrOwner(_sender, _tokenId)) {
            revert NotApprovedOrOwner();
        }
        if (_targetVote.length != _weights.length) revert UnequalLengths();
        if (_targetVote.length > maxVotingNum) revert TooManyTargets();
        if (IVotingEscrow(ve).deactivated(_tokenId)) {
            revert InactiveManagedNFT();
        }
        uint256 _timestamp = block.timestamp;
        if ((_timestamp > TownsquareTimeLibrary.epochVoteEnd(_timestamp)) && !isWhitelistedNFT[_tokenId]) {
            revert NotWhitelistedNFT();
        }
        lastVoted[_tokenId] = _timestamp;
        uint256 _weight = IVotingEscrow(ve).balanceOfNFT(_tokenId);
        _vote(_tokenId, _weight, _targetVote, _weights);
    }

    /// @inheritdoc IVoter
    function depositManaged(uint256 _tokenId, uint256 _mTokenId) external nonReentrant onlyNewEpoch(_tokenId) {
        address _sender = _msgSender();
        if (!IVotingEscrow(ve).isApprovedOrOwner(_sender, _tokenId)) {
            revert NotApprovedOrOwner();
        }
        if (IVotingEscrow(ve).deactivated(_mTokenId)) {
            revert InactiveManagedNFT();
        }
        _reset(_tokenId);
        uint256 _timestamp = block.timestamp;
        if (_timestamp > TownsquareTimeLibrary.epochVoteEnd(_timestamp)) {
            revert SpecialVotingWindow();
        }
        lastVoted[_tokenId] = _timestamp;
        IVotingEscrow(ve).depositManaged(_tokenId, _mTokenId);
        uint256 _weight = IVotingEscrow(ve).balanceOfNFTAt(_mTokenId, block.timestamp);
        _poke(_mTokenId, _weight);
    }

    /// @inheritdoc IVoter
    function withdrawManaged(uint256 _tokenId) external nonReentrant onlyNewEpoch(_tokenId) {
        if (!IVotingEscrow(ve).isApprovedOrOwner(_msgSender(), _tokenId)) {
            revert NotApprovedOrOwner();
        }
        uint256 _mTokenId = IVotingEscrow(ve).idToManaged(_tokenId);
        IVotingEscrow(ve).withdrawManaged(_tokenId);
        // If the NORMAL veNFT was the last tokenId locked into _mTokenId, reset vote as there is
        // no longer voting power available to the _mTokenId.  Otherwise, updating voting power to accurately
        // reflect the withdrawn voting power.
        uint256 _weight = IVotingEscrow(ve).balanceOfNFTAt(_mTokenId, block.timestamp);
        if (_weight == 0) {
            _reset(_mTokenId);
            // clear out lastVoted to allow re-voting in the current epoch
            delete lastVoted[_mTokenId];
        } else {
            _poke(_mTokenId, _weight);
        }
    }

    /// @inheritdoc IVoter
    function whitelistToken(address _token, bool _bool) external {
        if (_msgSender() != governor) revert NotGovernor();
        _whitelistToken(_token, _bool);
    }

    function _whitelistToken(address _token, bool _bool) internal {
        isWhitelistedToken[_token] = _bool;
        emit WhitelistToken(_msgSender(), _token, _bool);
    }

    /// @inheritdoc IVoter
    function whitelistNFT(uint256 _tokenId, bool _bool) external {
        address _sender = _msgSender();
        if (_sender != governor) revert NotGovernor();
        isWhitelistedNFT[_tokenId] = _bool;
        emit WhitelistNFT(_sender, _tokenId, _bool);
    }

    /// @inheritdoc IVoter
    function createGauge(address _productFactory, uint256 _id) external nonReentrant returns (address) {
        address sender = _msgSender();
        IFactoryRegistry registry = IFactoryRegistry(factoryRegistry);
        if (!registry.isProductFactoryApproved(_productFactory)) revert FactoryPathNotApproved();

        // the target (lending pool, vault, RWA token, ...) is what veNFTs vote on
        address _target = IProductFactory(_productFactory).getTarget(_id);
        if (_target == address(0)) revert NotATarget();
        if (gauges[_target] != address(0)) revert GaugeExists();
        if (sender != governor && !IProductFactory(_productFactory).isTarget(_id)) revert NotATarget();

        (address votingRewardsFactory, address gaugeFactory) = registry.factoriesToProductFactory(_productFactory);
        address[] memory rewards = new address[](1);
        address _incentiveVotingReward = IVotingRewardsFactory(votingRewardsFactory).createRewards(rewards);
        address _gauge = IGaugeFactory(gaugeFactory).createGauge(_target, rewardToken);

        gaugeToIncentive[_gauge] = _incentiveVotingReward;
        gauges[_target] = _gauge;
        targetForGauge[_gauge] = _target;
        isGauge[_gauge] = true;
        isAlive[_gauge] = true;
        _updateFor(_gauge);
        targets.push(_target);

        emit GaugeCreated(
            _productFactory, votingRewardsFactory, gaugeFactory, _target, _incentiveVotingReward, _gauge, sender
        );
        return _gauge;
    }

    /// @inheritdoc IVoter
    function killGauge(address _gauge) external {
        if (_msgSender() != emergencyCouncil) revert NotEmergencyCouncil();
        if (!isAlive[_gauge]) revert GaugeAlreadyKilled();
        // Return claimable back to emissionsController
        uint256 _claimable = claimable[_gauge];
        if (_claimable > 0) {
            IERC20(rewardToken).safeTransfer(emissionsController, _claimable);
            delete claimable[_gauge];
        }
        isAlive[_gauge] = false;
        emit GaugeKilled(_gauge);
    }

    /// @inheritdoc IVoter
    function reviveGauge(address _gauge) external {
        if (_msgSender() != emergencyCouncil) revert NotEmergencyCouncil();
        if (isAlive[_gauge]) revert GaugeAlreadyRevived();
        isAlive[_gauge] = true;
        emit GaugeRevived(_gauge);
    }

    /// @inheritdoc IVoter
    function length() external view returns (uint256) {
        return targets.length;
    }

    /// @inheritdoc IVoter
    function notifyRewardAmount(uint256 _amount) external {
        address sender = _msgSender();
        if (sender != emissionsController) revert NotEmissionsController();
        IERC20(rewardToken).safeTransferFrom(sender, address(this), _amount); // transfer the distribution in
        uint256 _ratio = (_amount * 1e18) / Math.max(totalWeight, 1); // 1e18 adjustment is removed during claim
        if (_ratio > 0) {
            index += _ratio;
        }
        emit NotifyReward(sender, rewardToken, _amount);
    }

    /// @inheritdoc IVoter
    function updateFor(address[] memory _gauges) external {
        uint256 _length = _gauges.length;
        for (uint256 i = 0; i < _length; i++) {
            _updateFor(_gauges[i]);
        }
    }

    /// @inheritdoc IVoter
    function updateFor(uint256 start, uint256 end) external {
        for (uint256 i = start; i < end; i++) {
            _updateFor(gauges[targets[i]]);
        }
    }

    /// @inheritdoc IVoter
    function updateFor(address _gauge) external {
        _updateFor(_gauge);
    }

    function _updateFor(address _gauge) internal {
        address _target = targetForGauge[_gauge];
        uint256 _supplied = weights[_target];
        if (_supplied > 0) {
            uint256 _supplyIndex = supplyIndex[_gauge];
            uint256 _index = index; // get global index0 for accumulated distribution
            supplyIndex[_gauge] = _index; // update _gauge current position to global position
            uint256 _delta = _index - _supplyIndex; // see if there is any difference that need to be accrued
            if (_delta > 0) {
                uint256 _share = (_supplied * _delta) / 1e18; // add accrued difference for each supplied token
                if (isAlive[_gauge]) {
                    claimable[_gauge] += _share;
                } else {
                    IERC20(rewardToken).safeTransfer(emissionsController, _share); // send rewards back to EmissionsController so they're not stuck in Voter
                }
            }
        } else {
            supplyIndex[_gauge] = index; // new users are set to the default global state
        }
    }

    /// @inheritdoc IVoter
    function claimIncentives(address[] memory _incentives, address[][] memory _tokens, uint256 _tokenId) external {
        if (!IVotingEscrow(ve).isApprovedOrOwner(_msgSender(), _tokenId)) {
            revert NotApprovedOrOwner();
        }
        uint256 _length = _incentives.length;
        for (uint256 i = 0; i < _length; i++) {
            IReward(_incentives[i]).getReward(_tokenId, _tokens[i]);
        }
    }

    /// @inheritdoc IVoter
    function claimFees(address[] memory _fees, address[][] memory _tokens, uint256 _tokenId) external {
        if (!IVotingEscrow(ve).isApprovedOrOwner(_msgSender(), _tokenId)) {
            revert NotApprovedOrOwner();
        }
        uint256 _length = _fees.length;
        for (uint256 i = 0; i < _length; i++) {
            IReward(_fees[i]).getReward(_tokenId, _tokens[i]);
        }
    }

    function _distribute(address _gauge) internal {
        _updateFor(_gauge); // should set claimable to 0 if killed
        uint256 _claimable = claimable[_gauge];
        if (_claimable > IGauge(_gauge).left() && _claimable > DURATION) {
            claimable[_gauge] = 0;
            IERC20(rewardToken).safeIncreaseAllowance(_gauge, _claimable);
            IGauge(_gauge).notifyRewardAmount(_claimable);
            emit DistributeReward(_msgSender(), _gauge, _claimable);
        }
    }

    /// @inheritdoc IVoter
    function distribute(uint256 _start, uint256 _finish) external nonReentrant {
        IEmissionsController(emissionsController).updatePeriod();
        for (uint256 x = _start; x < _finish; x++) {
            _distribute(gauges[targets[x]]);
        }
    }

    /// @inheritdoc IVoter
    function distribute(address[] memory _gauges) external nonReentrant {
        IEmissionsController(emissionsController).updatePeriod();
        uint256 _length = _gauges.length;
        for (uint256 x = 0; x < _length; x++) {
            _distribute(_gauges[x]);
        }
    }
}
