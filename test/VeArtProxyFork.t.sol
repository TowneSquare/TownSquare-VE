// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.24;

import {Test, console} from "forge-std/Test.sol";
import {Trig} from "../src/art/Trig.sol";
import {VeArtProxy} from "../src/VeArtProxy.sol";
import {VotingEscrow} from "../src/VotingEscrow.sol";

interface ILegacyTrig {
    function dsin(int256 degrees) external pure returns (int256);
    function dcos(int256 degrees) external pure returns (int256);
}

/// @notice Regression for veNFTs whose tokenURI exceeded the Monad eth_call gas cap.
/// Run: forge test --match-contract VeArtProxyForkTest --gas-limit 1000000000 -vv
contract VeArtProxyForkTest is Test {
    // Addresses from the Monad testnet deployment logged in script/DeployProtocol.s.sol, verified with `cast code`
    VotingEscrow private constant VE = VotingEscrow(0x0ecFFa9E0Fe0FBFA70FBA70384569538c6EFD6c1);
    address private constant OLD_ART_PROXY = 0xB9e70C23b60C18609f9e02eFAb08360995cAB784;
    // Trig library linked into OLD_ART_PROXY (seen in a `cast call --trace` of tokenURI)
    ILegacyTrig private constant OLD_TRIG = ILegacyTrig(0x64060c938d1644fd86F4742250Bc1e116B94548C);
    address private constant HOLDER = 0xF7E5B472b225eE81ab02ca4D8bAf9183906C89BC;

    string private constant MONAD_TESTNET_RPC = "https://testnet-rpc.monad.xyz";
    uint256 private constant FORK_BLOCK = 90_654_262;
    // Monad testnet block gas limit; eth_call is capped around this value
    uint256 private constant MONAD_BLOCK_GAS_LIMIT = 150_000_000;

    VeArtProxy private newProxy;

    function setUp() public {
        vm.createSelectFork(MONAD_TESTNET_RPC, FORK_BLOCK);
        newProxy = new VeArtProxy(address(VE));
    }

    function testFuzz_trig_matchesLegacyTable(int256 degrees) public view {
        degrees = bound(degrees, -100_000, 100_000);
        assertEq(Trig.dsin(degrees), OLD_TRIG.dsin(degrees), "dsin");
        assertEq(Trig.dcos(degrees), OLD_TRIG.dcos(degrees), "dcos");
    }

    function test_trig_matchesLegacyTable_fullCircle() public view {
        for (int256 d = -360; d <= 720; d++) {
            assertEq(Trig.dsin(d), OLD_TRIG.dsin(d));
            assertEq(Trig.dcos(d), OLD_TRIG.dcos(d));
        }
    }

    function test_tokenURI_holderTokens_fitUnderGasCap() public {
        uint256[3] memory ids = [uint256(4), 5, 9];
        for (uint256 i; i < ids.length; i++) {
            uint256 id = ids[i];
            assertEq(VE.ownerOf(id), HOLDER);

            uint256 g = gasleft();
            VeArtProxy(OLD_ART_PROXY).tokenURI(id);
            uint256 legacyGas = g - gasleft();

            g = gasleft();
            newProxy.tokenURI(id);
            uint256 newGas = g - gasleft();

            console.log("tokenId", id);
            console.log("  legacy gas", legacyGas);
            console.log("  new gas   ", newGas);

            assertLt(newGas, MONAD_BLOCK_GAS_LIMIT / 3, "tokenURI too expensive");
        }
    }

    /// @dev Same artwork as before, minus the NUL padding bytes that made the legacy SVG invalid XML
    function test_lineArt_matchesLegacyWithoutNulBytes() public view {
        uint256[2] memory ids = [uint256(5), 9];
        for (uint256 i; i < ids.length; i++) {
            bytes memory legacy = VeArtProxy(OLD_ART_PROXY).lineArtPathsOnly(ids[i]);
            bytes memory fixedArt = newProxy.lineArtPathsOnly(ids[i]);
            assertGt(_countNul(legacy), 0, "legacy had NULs");
            assertEq(_countNul(fixedArt), 0, "fixed has NULs");
            assertEq(keccak256(fixedArt), keccak256(_stripNul(legacy)), "art changed");
        }
    }

    function _countNul(bytes memory b) private pure returns (uint256 n) {
        for (uint256 i; i < b.length; i++) {
            if (b[i] == 0) n++;
        }
    }

    function _stripNul(bytes memory b) private pure returns (bytes memory out) {
        out = new bytes(b.length - _countNul(b));
        uint256 j;
        for (uint256 i; i < b.length; i++) {
            if (b[i] != 0) out[j++] = b[i];
        }
    }

    function test_tokenURI_viaVotingEscrow_afterSetArtProxy() public {
        vm.prank(VE.team());
        VE.setArtProxy(address(newProxy));

        uint256 g = gasleft();
        string memory uri = VE.tokenURI(5);
        assertLt(g - gasleft(), MONAD_BLOCK_GAS_LIMIT / 3);
        assertGt(bytes(uri).length, 0);
    }
}
