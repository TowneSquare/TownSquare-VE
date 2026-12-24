// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IGauge} from "./IGauge.sol";

/// @notice Gauge paying offchain-computed rewards through cumulative merkle claims, split into reward tracks.
interface IMerkleGauge is IGauge {
    error InvalidTracks();
    error ZeroRoot();
    error MerkleRootNotSet();
    error InvalidProof();
    error NothingToClaim();
    error InsufficientContractBalance();

    event TracksUpdated(bytes32[] ids, uint256[] bps);
    /// @notice Rate of `trackId` from now until the end of the period; emitted on every notify and track change
    event TrackRewardRate(uint256 indexed epochStart, bytes32 indexed trackId, uint256 rate);
    event MerkleRootUpdated(bytes32 root);
    /// @param account Receiver of the payout
    /// @param amount Amount paid by this claim
    /// @param cumulativeAmount Total paid to `account` by this gauge after this claim
    event Claimed(address indexed account, uint256 amount, uint256 cumulativeAmount);

    /// @notice Merkle root of cumulative entitlements
    function root() external view returns (bytes32);

    /// @notice Active reward track ids, e.g. keccak256("COLLATERAL"), keccak256("BORROW"), keccak256("HOLDERS")
    function trackIds() external view returns (bytes32[] memory);

    /// @notice Share of the emission stream given to `trackId`, in basis points (tracks sum to 10_000)
    function trackBps(bytes32 trackId) external view returns (uint256);

    /// @notice Current per-second rate of `trackId`
    function trackRewardRate(bytes32 trackId) external view returns (uint256);

    /// @notice Last per-second rate of `trackId` set during the epoch starting at `epochStart`
    function trackRewardRateByEpoch(uint256 epochStart, bytes32 trackId) external view returns (uint256);

    /// @notice Cumulative rewardToken paid to `account` by this gauge
    function claimedAmount(address account) external view returns (uint256);

    /// @notice Replaces the reward tracks. Takes effect immediately for the running stream.
    /// @dev Only callable by Voter's governor. 1 to MAX_TRACKS tracks, non-zero unique ids, non-zero bps summing
    ///      to 10_000.
    function setTracks(bytes32[] calldata ids, uint256[] calldata bps) external;

    /// @notice Publishes a new root of cumulative entitlements
    /// @dev Only callable by Voter's governor
    function setMerkleRoot(bytes32 root) external;

    /// @notice Pays `account` its unclaimed share of a cumulative entitlement proven against the current root
    /// @dev Permissionless; the payout always goes to `account`.
    ///      Leaf = keccak256(bytes.concat(keccak256(abi.encode(chainid, gauge, account, cumulativeAmount))))
    /// @param account Account whose rewards are claimed and that receives them
    /// @param cumulativeAmount Total rewardToken `account` has earned from this gauge since deployment
    /// @param proof Merkle proof of the leaf against the current root
    function getReward(address account, uint256 cumulativeAmount, bytes32[] calldata proof) external;
}
