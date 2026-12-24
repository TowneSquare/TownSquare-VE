// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {MerkleProof} from "@openzeppelin/contracts/utils/cryptography/MerkleProof.sol";
import {TownsquareTimeLibrary} from "../libraries/TownsquareTimeLibrary.sol";
import {IMerkleGauge} from "../interfaces/IMerkleGauge.sol";
import {BaseGauge} from "./BaseGauge.sol";

/// @title MerkleGauge
/// @notice Gauge for products whose rewards are computed offchain because users hold no stakeable receipt:
///         lending (collateral / borrow positions), RWA holders, and any future product of that kind.
///         The emission stream is split into named reward tracks (e.g. COLLATERAL 40% / BORROW 60%, or HOLDERS
///         100%). Per-track rates are recorded onchain; the backend turns them into per-user cumulative
///         entitlements and publishes a merkle root that users claim against.
contract MerkleGauge is IMerkleGauge, BaseGauge {
    using SafeERC20 for IERC20;

    uint256 public constant MAX_TRACKS = 8;
    uint256 private constant BPS = 10_000;

    /// @inheritdoc IMerkleGauge
    bytes32 public root;

    bytes32[] private _trackIds;
    /// @inheritdoc IMerkleGauge
    mapping(bytes32 trackId => uint256 bps) public trackBps;
    /// @inheritdoc IMerkleGauge
    mapping(bytes32 trackId => uint256 rate) public trackRewardRate;
    /// @inheritdoc IMerkleGauge
    mapping(uint256 epochStart => mapping(bytes32 trackId => uint256 rate)) public trackRewardRateByEpoch;
    /// @inheritdoc IMerkleGauge
    mapping(address account => uint256 amount) public claimedAmount;

    constructor(address _voter, address _rewardToken, address _target, bytes32[] memory _ids, uint256[] memory _bps)
        BaseGauge(_voter, _rewardToken, _target)
    {
        _setTracks(_ids, _bps);
    }

    /// @inheritdoc IMerkleGauge
    function trackIds() external view returns (bytes32[] memory) {
        return _trackIds;
    }

    /// @inheritdoc IMerkleGauge
    function setTracks(bytes32[] calldata _ids, uint256[] calldata _bps) external onlyGovernor {
        _setTracks(_ids, _bps);
        // re-split the stream that is already running so recorded rates always match the active tracks
        if (block.timestamp < periodFinish) _splitTracks(rewardRate);
    }

    /// @inheritdoc IMerkleGauge
    function setMerkleRoot(bytes32 _root) external onlyGovernor {
        if (_root == bytes32(0)) revert ZeroRoot();
        root = _root;
        emit MerkleRootUpdated(_root);
    }

    /// @inheritdoc IMerkleGauge
    function getReward(address account, uint256 cumulativeAmount, bytes32[] calldata proof) external nonReentrant {
        bytes32 _root = root;
        if (_root == bytes32(0)) revert MerkleRootNotSet();

        bytes32 leaf =
            keccak256(bytes.concat(keccak256(abi.encode(block.chainid, address(this), account, cumulativeAmount))));
        if (!MerkleProof.verify(proof, _root, leaf)) revert InvalidProof();

        uint256 alreadyClaimed = claimedAmount[account];
        // also covers a root whose cumulative amount is below what was already paid
        if (cumulativeAmount <= alreadyClaimed) revert NothingToClaim();
        uint256 payout;
        unchecked {
            // cumulativeAmount > alreadyClaimed is checked above
            payout = cumulativeAmount - alreadyClaimed;
        }
        if (IERC20(rewardToken).balanceOf(address(this)) < payout) revert InsufficientContractBalance();

        claimedAmount[account] = cumulativeAmount;
        IERC20(rewardToken).safeTransfer(account, payout);

        emit Claimed(account, payout, cumulativeAmount);
    }

    function _afterNotify(uint256 _rate) internal override {
        _splitTracks(_rate);
    }

    function _splitTracks(uint256 _rate) internal {
        uint256 epochStart = TownsquareTimeLibrary.epochStart(block.timestamp);
        uint256 length = _trackIds.length;
        for (uint256 i; i < length; i++) {
            bytes32 id = _trackIds[i];
            uint256 rate = (_rate * trackBps[id]) / BPS;
            trackRewardRate[id] = rate;
            trackRewardRateByEpoch[epochStart][id] = rate;
            emit TrackRewardRate(epochStart, id, rate);
        }
    }

    function _setTracks(bytes32[] memory _ids, uint256[] memory _bps) internal {
        uint256 length = _ids.length;
        if (length == 0 || length > MAX_TRACKS || length != _bps.length) revert InvalidTracks();

        uint256 oldLength = _trackIds.length;
        for (uint256 i; i < oldLength; i++) {
            delete trackBps[_trackIds[i]];
            delete trackRewardRate[_trackIds[i]];
        }
        delete _trackIds;

        uint256 sum;
        for (uint256 i; i < length; i++) {
            bytes32 id = _ids[i];
            // trackBps is cleared above, so a non-zero value here means `id` is repeated in _ids
            if (id == bytes32(0) || _bps[i] == 0 || trackBps[id] != 0) revert InvalidTracks();
            trackBps[id] = _bps[i];
            _trackIds.push(id);
            sum += _bps[i];
        }
        if (sum != BPS) revert InvalidTracks();
        emit TracksUpdated(_ids, _bps);
    }
}
