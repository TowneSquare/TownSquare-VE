// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.24;

import {Ownable, Ownable2Step} from "@openzeppelin/contracts/access/Ownable2Step.sol";
import {IProductFactory} from "../interfaces/factories/IProductFactory.sol";

/// @notice Product type defined by an owner-curated list of addresses, e.g. vaults (staking gauges on the vault
///         share) or RWA tokens (merkle gauges rewarding holders). Deploy one instance per product type; any future
///         address-based product reuses this contract. Target id = uint256(uint160(targetAddress)).
contract AllowlistProductFactory is IProductFactory, Ownable2Step {
    /// @inheritdoc IProductFactory
    bytes32 public immutable productType;

    /// @notice Whether `target` is listed
    mapping(address target => bool listed) public isListed;

    error ZeroAddress();
    error ZeroProductType();
    error AlreadyListed(address target);
    error NotListed(address target);

    event TargetListed(address indexed target);
    event TargetDelisted(address indexed target);

    constructor(bytes32 _productType, address _owner) Ownable(_owner) {
        if (_productType == bytes32(0)) revert ZeroProductType();
        productType = _productType;
    }

    /// @notice Lists `target` so anyone can create its gauge. Delisting does not affect an existing gauge.
    function listTarget(address _target) external onlyOwner {
        if (_target == address(0)) revert ZeroAddress();
        if (isListed[_target]) revert AlreadyListed(_target);
        isListed[_target] = true;
        emit TargetListed(_target);
    }

    /// @notice Delists `target`; only the governor can then create a gauge for it
    function delistTarget(address _target) external onlyOwner {
        if (!isListed[_target]) revert NotListed(_target);
        isListed[_target] = false;
        emit TargetDelisted(_target);
    }

    /// @notice Target id to pass to Voter.createGauge for `target`
    function idOf(address _target) external pure returns (uint256) {
        return uint256(uint160(_target));
    }

    /// @inheritdoc IProductFactory
    function isTarget(uint256 _id) external view returns (bool) {
        if (_id > type(uint160).max) return false;
        return isListed[address(uint160(_id))];
    }

    /// @inheritdoc IProductFactory
    /// @dev Returns the address even when unlisted, so the governor can create gauges for unlisted targets
    function getTarget(uint256 _id) external pure returns (address) {
        if (_id > type(uint160).max) return address(0);
        return address(uint160(_id));
    }
}
