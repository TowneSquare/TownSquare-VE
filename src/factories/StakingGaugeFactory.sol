// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.24;

import {StakingGauge} from "../gauges/StakingGauge.sol";
import {IGaugeFactory} from "../interfaces/factories/IGaugeFactory.sol";
import {BaseGaugeFactory} from "./BaseGaugeFactory.sol";

/// @notice Creates StakingGauges where the gauge target (vault, LP token, ...) is the token users stake
contract StakingGaugeFactory is BaseGaugeFactory {
    /// @inheritdoc IGaugeFactory
    function createGauge(address _target, address _rewardToken) external returns (address gauge) {
        gauge = address(new StakingGauge(msg.sender, _rewardToken, _target));
    }
}
