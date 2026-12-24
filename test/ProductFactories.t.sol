// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {LendingProductFactory} from "../src/factories/LendingProductFactory.sol";
import {AllowlistProductFactory} from "../src/factories/AllowlistProductFactory.sol";
import {GaugeIds} from "../src/libraries/GaugeIds.sol";
import {MockLoanController} from "./mocks/MockLoanController.sol";

contract ProductFactoriesTest is Test {
    MockLoanController private loanController;
    LendingProductFactory private lending;
    AllowlistProductFactory private vaults;

    address private owner = makeAddr("owner");
    address private pool1 = makeAddr("pool1");
    address private vault = makeAddr("vault");

    function setUp() public {
        loanController = new MockLoanController();
        loanController.addPool(1, pool1);
        lending = new LendingProductFactory(address(loanController));
        vaults = new AllowlistProductFactory(GaugeIds.VAULT, owner);
    }

    // ─── LendingProductFactory ─────────────────────────────────────────────────

    function test_lending_resolvesLoanControllerPools() public view {
        assertEq(lending.productType(), GaugeIds.LENDING);
        assertTrue(lending.isTarget(1));
        assertEq(lending.getTarget(1), pool1);
        assertFalse(lending.isTarget(2));
    }

    function test_lending_idsAboveUint8_areNotTargets() public view {
        assertFalse(lending.isTarget(256 + 1)); // would alias pool 1 if truncated
        assertEq(lending.getTarget(256 + 1), address(0));
    }

    function test_lending_withoutLoanController_hasNoTargets() public {
        LendingProductFactory disabled = new LendingProductFactory(address(0));
        assertFalse(disabled.isTarget(1));
        assertEq(disabled.getTarget(1), address(0));
    }

    // ─── AllowlistProductFactory ───────────────────────────────────────────────

    function test_allowlist_listAndDelist() public {
        uint256 id = vaults.idOf(vault);
        assertEq(vaults.getTarget(id), vault);
        assertFalse(vaults.isTarget(id));

        vm.prank(owner);
        vaults.listTarget(vault);
        assertTrue(vaults.isTarget(id));

        vm.prank(owner);
        vaults.delistTarget(vault);
        assertFalse(vaults.isTarget(id));
    }

    function test_allowlist_idsAboveUint160_areNotTargets() public view {
        uint256 id = uint256(type(uint160).max) + 1;
        assertFalse(vaults.isTarget(id));
        assertEq(vaults.getTarget(id), address(0));
    }

    function test_RevertWhen_allowlist_byNonOwner() public {
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, address(this)));
        vaults.listTarget(vault);
    }

    function test_RevertWhen_allowlist_invalidChanges() public {
        vm.startPrank(owner);
        vm.expectRevert(AllowlistProductFactory.ZeroAddress.selector);
        vaults.listTarget(address(0));
        vaults.listTarget(vault);
        vm.expectRevert(abi.encodeWithSelector(AllowlistProductFactory.AlreadyListed.selector, vault));
        vaults.listTarget(vault);
        vm.expectRevert(abi.encodeWithSelector(AllowlistProductFactory.NotListed.selector, pool1));
        vaults.delistTarget(pool1);
        vm.stopPrank();
    }

    function test_RevertWhen_allowlist_zeroProductType() public {
        vm.expectRevert(AllowlistProductFactory.ZeroProductType.selector);
        new AllowlistProductFactory(bytes32(0), owner);
    }
}
