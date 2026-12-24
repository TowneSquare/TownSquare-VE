// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.24;

import {IProductFactory} from "../interfaces/factories/IProductFactory.sol";
import {ILoanController} from "../interfaces/ILoanController.sol";
import {GaugeIds} from "../libraries/GaugeIds.sol";

/// @notice Lending pools of the LoanController as gauge targets. Target id = LoanController pool id (uint8).
contract LendingProductFactory is IProductFactory {
    address public immutable loanController;

    constructor(address _loanController) {
        loanController = _loanController;
    }

    /// @inheritdoc IProductFactory
    function productType() external pure returns (bytes32) {
        return GaugeIds.LENDING;
    }

    /// @inheritdoc IProductFactory
    function isTarget(uint256 _id) external view returns (bool) {
        if (_id > type(uint8).max || loanController == address(0)) return false;
        return ILoanController(loanController).isPoolAdded(uint8(_id));
    }

    /// @inheritdoc IProductFactory
    function getTarget(uint256 _id) external view returns (address) {
        if (_id > type(uint8).max || loanController == address(0)) return address(0);
        return ILoanController(loanController).getPool(uint8(_id));
    }
}
