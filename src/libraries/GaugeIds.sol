// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @notice Well-known product types and merkle reward track ids. Contracts accept any bytes32, so new products and
///         tracks need no change here; these exist so scripts, tests and the backend agree on the common ones.
library GaugeIds {
    // product types (IProductFactory.productType)
    bytes32 internal constant LENDING = keccak256("LENDING");
    bytes32 internal constant VAULT = keccak256("VAULT");
    bytes32 internal constant RWA = keccak256("RWA");

    // merkle reward tracks (IMerkleGauge.trackIds)
    bytes32 internal constant COLLATERAL = keccak256("COLLATERAL");
    bytes32 internal constant BORROW = keccak256("BORROW");
    bytes32 internal constant HOLDERS = keccak256("HOLDERS");
}
