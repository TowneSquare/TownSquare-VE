// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.24;

import {MerkleGauge} from "../gauges/MerkleGauge.sol";
import {IGaugeFactory} from "../interfaces/factories/IGaugeFactory.sol";
import {BaseGaugeFactory} from "./BaseGaugeFactory.sol";

/// @notice Creates MerkleGauges with this factory's default reward tracks. Deploy one factory per track layout,
///         e.g. lending (COLLATERAL 4000 / BORROW 6000) and RWA (HOLDERS 10000). The governor can change a gauge's
///         tracks afterwards with MerkleGauge.setTracks.
contract MerkleGaugeFactory is BaseGaugeFactory {
    bytes32[] private _defaultTrackIds;
    uint256[] private _defaultTrackBps;

    /// @dev Tracks are validated by MerkleGauge; an invalid layout makes every createGauge revert
    constructor(bytes32[] memory _ids, uint256[] memory _bps) {
        _defaultTrackIds = _ids;
        _defaultTrackBps = _bps;
    }

    /// @notice Default reward tracks given to new gauges
    function defaultTracks() external view returns (bytes32[] memory ids, uint256[] memory bps) {
        return (_defaultTrackIds, _defaultTrackBps);
    }

    /// @inheritdoc IGaugeFactory
    function createGauge(address _target, address _rewardToken) external returns (address gauge) {
        gauge = address(new MerkleGauge(msg.sender, _rewardToken, _target, _defaultTrackIds, _defaultTrackBps));
    }
}
