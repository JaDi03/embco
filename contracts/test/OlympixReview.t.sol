// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test, console} from "forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {JournalAnchor} from "../src/JournalAnchor.sol";
import {DecisionVerifier, IShopFactory} from "../src/DecisionVerifier.sol";
import {IERC4626, ShopEarn} from "../src/ShopEarn.sol";
import {ShopEarnFactory} from "../src/ShopEarnFactory.sol";
import {IGatewayDeposits, ShopFunding} from "../src/ShopFunding.sol";
import {ShopFundingFactory} from "../src/ShopFundingFactory.sol";
import {ShopPayables} from "../src/ShopPayables.sol";
import {ShopPayablesFactory} from "../src/ShopPayablesFactory.sol";
import {MockUSDC} from "./MockUSDC.sol";
import {MerkleTree} from "./MerkleTree.sol";
import {MockERC4626} from "./ShopEarn.t.sol";
import {MockGateway} from "./ShopFunding.t.sol";
import {Reader, OwnedShop, ShopList} from "./DecisionVerifier.t.sol";

// =================================================================================================
// Mocks
// =================================================================================================

/// @dev A vault whose behaviour the test dials: how much of the approval `deposit` consumes, how many
///      shares it mints, and how much USDC `withdraw`/`redeem` really pays out.
contract OlyConfigVault is IERC4626 {
    address public immutable override asset;
    uint256 public override totalSupply;
    mapping(address => uint256) public override balanceOf;
    mapping(address => mapping(address => uint256)) public override allowance;

    uint256 public spendPct = 100; // percent of `assets` that deposit pulls
    uint256 public fixedShares; // 0 = mint 1:1, otherwise mint exactly this many shares per deposit
    uint256 public payout = type(uint256).max; // max = pay what was asked, otherwise pay exactly this

    constructor(address asset_) {
        asset = asset_;
    }

    function set(uint256 spendPct_, uint256 fixedShares_, uint256 payout_) external {
        spendPct = spendPct_;
        fixedShares = fixedShares_;
        payout = payout_;
    }

    function approve(address spender, uint256 amount) external override returns (bool) {
        allowance[msg.sender][spender] = amount;
        return true;
    }

    function transfer(address, uint256) external pure override returns (bool) {
        return false;
    }

    function transferFrom(address, address, uint256) external pure override returns (bool) {
        return false;
    }

    function deposit(uint256 assets, address receiver) external override returns (uint256 shares) {
        uint256 pulled = assets * spendPct / 100;
        if (pulled > 0) MockUSDC(asset).transferFrom(msg.sender, address(this), pulled);
        shares = fixedShares == 0 ? assets : fixedShares;
        balanceOf[receiver] += shares;
        totalSupply += shares;
    }

    function withdraw(uint256 assets, address receiver, address owner_) external override returns (uint256 shares) {
        shares = assets;
        _burn(owner_, shares);
        _pay(receiver, payout == type(uint256).max ? assets : payout);
    }

    function redeem(uint256 shares, address receiver, address owner_) external override returns (uint256 assets) {
        _burn(owner_, shares);
        assets = payout == type(uint256).max ? shares : payout;
        _pay(receiver, assets);
    }

    function _burn(address from, uint256 shares) private {
        require(balanceOf[from] >= shares, "shares balance");
        balanceOf[from] -= shares;
        totalSupply -= shares;
    }

    function _pay(address to, uint256 amount) private {
        MockUSDC(asset).approve(address(this), amount);
        MockUSDC(asset).transferFrom(address(this), to, amount);
    }
}

    /// @dev A malicious vault that calls back into ShopEarn from deposit / withdraw / redeem.
    ///      inner: 0 = park, 1 = unpark, 2 = unparkAll, anything else = no callback.
    contract OlyReenterVault is IERC4626 {
        address public immutable override asset;
        ShopEarn public immutable earn;
        uint8 public inner;

        constructor(address asset_, ShopEarn earn_, uint8 inner_) {
            asset = asset_;
            earn = earn_;
            inner = inner_;
        }

        function totalSupply() external pure override returns (uint256) {
            return 0;
        }

        function balanceOf(address) external pure override returns (uint256) {
            return 1;
        }

        function allowance(address, address) external pure override returns (uint256) {
            return 0;
        }

        function approve(address, uint256) external pure override returns (bool) {
            return false;
        }

        function transfer(address, uint256) external pure override returns (bool) {
            return false;
        }

        function transferFrom(address, address, uint256) external pure override returns (bool) {
            return false;
        }

        function deposit(uint256, address) external override returns (uint256) {
            _hit();
            return 1;
        }

        function withdraw(uint256, address, address) external override returns (uint256) {
            _hit();
            return 1;
        }

        function redeem(uint256, address, address) external override returns (uint256) {
            _hit();
            return 1;
        }

        function _hit() private {
            if (inner == 0) earn.park(address(this), 1, 0);
            else if (inner == 1) earn.unpark(address(this), 1, type(uint256).max);
            else if (inner == 2) earn.unparkAll(address(this), 0);
        }
    }

        /// @dev A gateway that credits the depositor but only pulls `pct` percent of the amount.
        contract OlyPartialGateway is IGatewayDeposits {
            uint256 public pct;
            mapping(address depositor => uint256 amount) public credited;

            constructor(uint256 pct_) {
                pct = pct_;
            }

            function setPct(uint256 pct_) external {
                pct = pct_;
            }

            function depositFor(address token, address depositor, uint256 value) external {
                uint256 pulled = value * pct / 100;
                if (pulled > 0) MockUSDC(token).transferFrom(msg.sender, address(this), pulled);
                credited[depositor] += pulled;
            }
        }

        // =================================================================================================
        // ShopEarn: F-01, F-04, F-09 (earn), F-13, F-14
        // =================================================================================================

        contract OlympixEarnTest is Test {
            uint256 constant USDC = 1e6;
            uint256 constant MAX_PER_PARK = 300 * USDC;
            uint256 constant WEEKLY_CAP = 1_000 * USDC;

            MockUSDC usdc;
            MockERC4626 good; // a conforming vault
            OlyConfigVault odd; // a dialled vault
            ShopEarnFactory factory;
            ShopEarn earn;

            address owner = makeAddr("owner");
            address agent = makeAddr("agent");
            address stranger = makeAddr("stranger");

            function setUp() public {
                usdc = new MockUSDC();
                good = new MockERC4626(address(usdc), 6);
                odd = new OlyConfigVault(address(usdc));
                factory = new ShopEarnFactory(IERC20(address(usdc)));
                vm.startPrank(owner);
                earn = factory.create(agent, MAX_PER_PARK, WEEKLY_CAP);
                earn.setVault(address(good), true);
                earn.setVault(address(odd), true);
                usdc.mint(owner, 10_000 * USDC);
                usdc.approve(address(earn), type(uint256).max);
                good.approve(address(earn), type(uint256).max);
                odd.approve(address(earn), type(uint256).max);
                vm.stopPrank();
            }

            function _assertNothingMoved(uint256 ownerBefore) internal view {
                assertEq(usdc.balanceOf(address(earn)), 0, "no USDC left in ShopEarn");
                assertEq(usdc.balanceOf(owner), ownerBefore, "owner balance unchanged");
                assertEq(usdc.allowance(address(earn), address(odd)), 0, "no allowance left");
                assertEq(usdc.balanceOf(address(odd)), 0, "vault holds nothing");
                assertEq(odd.balanceOf(owner), 0, "no shares minted");
                assertEq(earn.agentParkedInWeek(0), 0, "weekly counter rolled back");
            }

            // ---- F-01 ----------------------------------------------------------------------------------

            function test_F01_partialSpendVaultReverts_whenAgentParks() public {
                odd.set(50, 0, type(uint256).max);
                uint256 before = usdc.balanceOf(owner);
                vm.prank(agent);
                vm.expectRevert(abi.encodeWithSelector(ShopEarn.VaultDidNotSpendAll.selector, address(odd)));
                earn.park(address(odd), 100 * USDC, 0);
                _assertNothingMoved(before);
            }

            function test_F01_partialSpendVaultReverts_whenOwnerParks() public {
                odd.set(1, 0, type(uint256).max);
                uint256 before = usdc.balanceOf(owner);
                vm.prank(owner);
                vm.expectRevert(abi.encodeWithSelector(ShopEarn.VaultDidNotSpendAll.selector, address(odd)));
                earn.park(address(odd), 100 * USDC, 0);
                _assertNothingMoved(before);
            }

            function test_F01_vaultThatSpendsNothingReverts() public {
                odd.set(0, 0, type(uint256).max);
                uint256 before = usdc.balanceOf(owner);
                vm.prank(agent);
                vm.expectRevert(abi.encodeWithSelector(ShopEarn.VaultDidNotSpendAll.selector, address(odd)));
                earn.park(address(odd), 100 * USDC, 0);
                _assertNothingMoved(before);
            }

            function testFuzz_F01_anyPartialSpendReverts(uint256 assets, uint256 pct) public {
                assets = bound(assets, 1, MAX_PER_PARK);
                pct = bound(pct, 0, 99);
                odd.set(pct, 0, type(uint256).max);
                uint256 before = usdc.balanceOf(owner);
                vm.prank(agent);
                vm.expectRevert(abi.encodeWithSelector(ShopEarn.VaultDidNotSpendAll.selector, address(odd)));
                earn.park(address(odd), assets, 0);
                _assertNothingMoved(before);
            }

            function test_F01_conformingVaultStillParks_leavesNoAllowanceOrBalance() public {
                uint256 before = usdc.balanceOf(owner);
                vm.prank(agent);
                uint256 shares = earn.park(address(good), 100 * USDC, 0);
                assertGt(shares, 0);
                assertEq(good.balanceOf(owner), shares, "shares minted to the owner");
                assertEq(usdc.allowance(address(earn), address(good)), 0, "allowance to the vault is 0");
                assertEq(usdc.balanceOf(address(earn)), 0, "ShopEarn holds no USDC");
                assertEq(usdc.balanceOf(owner), before - 100 * USDC);
                assertEq(usdc.balanceOf(address(good)), 100 * USDC);
            }

            function testFuzz_F01_conformingVaultAlwaysLeavesZero(uint256 assets) public {
                assets = bound(assets, 1, MAX_PER_PARK);
                vm.prank(agent);
                earn.park(address(good), assets, 0);
                assertEq(usdc.allowance(address(earn), address(good)), 0);
                assertEq(usdc.balanceOf(address(earn)), 0);
            }

            // ---- F-04 (fixed: every call names the worst price it accepts) ----------------------------

            function test_F04_parkBelowMinSharesReverts() public {
                odd.set(100, 1, type(uint256).max); // pulls everything, mints ONE share
                uint256 minShares = MAX_PER_PARK * 995 / 1000;
                uint256 before = usdc.balanceOf(owner);
                vm.expectRevert(abi.encodeWithSelector(ShopEarn.Slippage.selector, 1, minShares));
                vm.prank(agent);
                earn.park(address(odd), MAX_PER_PARK, minShares);
                assertEq(usdc.balanceOf(owner), before, "nothing left the owner's wallet");
            }

            function _parkIntoOdd(uint256 assets) internal {
                vm.prank(agent);
                earn.park(address(odd), assets, 0);
                assertEq(odd.balanceOf(owner), assets);
            }

            function test_F04_unparkAllBelowMinAssetsReverts() public {
                _parkIntoOdd(MAX_PER_PARK);
                odd.set(100, 0, 1); // redeem now pays 1 wei for every share
                uint256 minAssets = MAX_PER_PARK * 995 / 1000;
                vm.expectRevert(abi.encodeWithSelector(ShopEarn.Slippage.selector, 1, minAssets));
                vm.prank(agent);
                earn.unparkAll(address(odd), minAssets);
                assertEq(odd.balanceOf(owner), MAX_PER_PARK, "the owner keeps the shares");
            }

            function test_F04_unparkThatPaysLessThanAskedReverts() public {
                _parkIntoOdd(MAX_PER_PARK);
                odd.set(100, 0, 1); // withdraw burns all the shares asked for but pays 1 wei
                vm.expectRevert(abi.encodeWithSelector(ShopEarn.Slippage.selector, 1, MAX_PER_PARK));
                vm.prank(owner);
                earn.unpark(address(odd), MAX_PER_PARK, type(uint256).max);
                assertEq(odd.balanceOf(owner), MAX_PER_PARK, "the owner keeps the shares");
            }

            function test_F04_unparkThatBurnsMoreThanMaxSharesReverts() public {
                _parkIntoOdd(MAX_PER_PARK);
                vm.expectRevert(abi.encodeWithSelector(ShopEarn.Slippage.selector, 100 * USDC, 100 * USDC - 1));
                vm.prank(agent);
                earn.unpark(address(odd), 100 * USDC, 100 * USDC - 1);
            }

            // ---- F-09 (ACCEPTED RISK, optional ShopEarn.park variant) ----------------------------------

            function test_F09_weeklyCapWindowBoundary_acceptedRisk_park() public {
                uint256 start = earn.startedAt();
                vm.warp(start + 1 weeks - 1);
                assertEq(earn.currentWeek(), 0);
                _parkCap();
                assertEq(earn.remainingThisWeek(), 0);
                vm.prank(agent);
                vm.expectRevert(abi.encodeWithSelector(ShopEarn.OverWeeklyCap.selector, 1, 0));
                earn.park(address(good), 1, 0);

                vm.warp(start + 1 weeks); // one second later, a new window
                assertEq(earn.currentWeek(), 1);
                assertEq(earn.remainingThisWeek(), WEEKLY_CAP);
                _parkCap();
                assertEq(usdc.balanceOf(address(good)), 2 * WEEKLY_CAP, "2x the weekly cap parked within 1 second");
            }

            function _parkCap() internal {
                vm.startPrank(agent);
                earn.park(address(good), 300 * USDC, 0);
                earn.park(address(good), 300 * USDC, 0);
                earn.park(address(good), 300 * USDC, 0);
                earn.park(address(good), 100 * USDC, 0);
                vm.stopPrank();
            }

            // ---- F-13 (arbitrary-send-erc20 false positive: park cannot move the owner's USDC freely) --

            function test_F13_strangerCannotPark() public {
                uint256 before = usdc.balanceOf(owner);
                vm.prank(stranger);
                vm.expectRevert(ShopEarn.NotAuthorized.selector);
                earn.park(address(good), 1 * USDC, 0);
                assertEq(usdc.balanceOf(owner), before);
                assertEq(good.balanceOf(owner), 0);
            }

            function testFuzz_F13_anyOtherCallerCannotParkOrUnpark(address caller, uint256 assets) public {
                vm.assume(caller != owner && caller != agent);
                assets = bound(assets, 1, MAX_PER_PARK);
                uint256 before = usdc.balanceOf(owner);
                vm.startPrank(caller);
                vm.expectRevert(ShopEarn.NotAuthorized.selector);
                earn.park(address(good), assets, 0);
                vm.expectRevert(ShopEarn.NotAuthorized.selector);
                earn.unpark(address(good), assets, type(uint256).max);
                vm.expectRevert(ShopEarn.NotAuthorized.selector);
                earn.unparkAll(address(good), 0);
                vm.stopPrank();
                assertEq(usdc.balanceOf(owner), before);
            }

            function test_F13_agentCannotParkIntoUnapprovedVault() public {
                MockERC4626 other = new MockERC4626(address(usdc), 6);
                uint256 before = usdc.balanceOf(owner);
                vm.prank(agent);
                vm.expectRevert(abi.encodeWithSelector(ShopEarn.VaultNotApproved.selector, address(other)));
                earn.park(address(other), 1 * USDC, 0);
                assertEq(usdc.balanceOf(owner), before);
            }

            function test_F13_agentIsHeldToLimitsAndPause() public {
                vm.startPrank(agent);
                vm.expectRevert(abi.encodeWithSelector(ShopEarn.OverParkLimit.selector, MAX_PER_PARK + 1, MAX_PER_PARK));
                earn.park(address(good), MAX_PER_PARK + 1, 0);
                earn.pause();
                vm.expectRevert(Pausable.EnforcedPause.selector);
                earn.park(address(good), 1, 0);
                vm.stopPrank();
                assertEq(usdc.balanceOf(owner), 10_000 * USDC);
            }

            function test_F13_agentCannotParkWithoutTheOwnersUsdcApproval() public {
                vm.prank(owner);
                usdc.approve(address(earn), 0);
                vm.prank(agent);
                vm.expectRevert(bytes("allowance"));
                earn.park(address(good), 1 * USDC, 0);
                assertEq(usdc.balanceOf(owner), 10_000 * USDC);
                assertEq(earn.agentParkedInWeek(0), 0);
            }

            function test_F13_sharesAndUsdcOnlyEverGoToTheOwnerAndVault() public {
                vm.prank(agent);
                earn.park(address(good), 100 * USDC, 0);
                assertEq(good.balanceOf(agent), 0);
                assertEq(good.balanceOf(stranger), 0);
                assertEq(good.balanceOf(address(earn)), 0);
                assertEq(usdc.balanceOf(agent), 0);
                assertEq(usdc.balanceOf(address(earn)), 0);
                vm.prank(agent);
                earn.unparkAll(address(good), 0);
                assertEq(usdc.balanceOf(owner), 10_000 * USDC, "unpark pays the owner, never the agent");
                assertEq(usdc.balanceOf(agent), 0);
            }

            function test_F13_ownerCannotBeRobbedByAWrongAssetVault() public {
                MockUSDC other = new MockUSDC();
                MockERC4626 wrong = new MockERC4626(address(other), 6);
                vm.prank(owner);
                vm.expectRevert(
                    abi.encodeWithSelector(ShopEarn.InvalidVaultAsset.selector, address(wrong), address(other))
                );
                earn.setVault(address(wrong), true);
            }

            // ---- F-14 (reentrancy) ---------------------------------------------------------------------

            /// @dev The malicious vault is also the agent and an approved vault, so the ONLY thing that
            ///      stops its callback is the reentrancy guard.
            function _reenterSetup(uint8 inner) internal returns (OlyReenterVault rv) {
                rv = new OlyReenterVault(address(usdc), earn, inner);
                vm.startPrank(owner);
                earn.setAgent(address(rv));
                earn.setVault(address(rv), true);
                vm.stopPrank();
            }

            function _guard() internal {
                vm.expectRevert(ReentrancyGuard.ReentrancyGuardReentrantCall.selector);
            }

            function test_F14_controlWithoutCallbackSucceeds() public {
                OlyReenterVault rv = _reenterSetup(9);
                // Past every check up to the vault: it reports 1 asset but pays nothing, so only the
                // received-USDC check refuses it.
                vm.prank(owner);
                vm.expectRevert(ShopEarn.ZeroAssets.selector);
                earn.unparkAll(address(rv), 0);
            }

            function test_F14_unparkAllCannotBeReentered_byUnparkAll() public {
                OlyReenterVault rv = _reenterSetup(2);
                vm.prank(owner);
                _guard();
                earn.unparkAll(address(rv), 0);
            }

            function test_F14_unparkAllCannotBeReentered_byUnpark() public {
                OlyReenterVault rv = _reenterSetup(1);
                vm.prank(owner);
                _guard();
                earn.unparkAll(address(rv), 0);
            }

            function test_F14_unparkAllCannotBeReentered_byPark() public {
                OlyReenterVault rv = _reenterSetup(0);
                vm.prank(owner);
                _guard();
                earn.unparkAll(address(rv), 0);
            }

            function test_F14_unparkCannotBeReentered_byEveryEntry() public {
                for (uint8 inner = 0; inner < 3; inner++) {
                    OlyReenterVault rv = _reenterSetup(inner);
                    vm.prank(owner);
                    _guard();
                    earn.unpark(address(rv), 1, type(uint256).max);
                }
            }

            function test_F14_parkCannotBeReentered_byEveryEntry() public {
                for (uint8 inner = 0; inner < 3; inner++) {
                    OlyReenterVault rv = _reenterSetup(inner);
                    uint256 before = usdc.balanceOf(owner);
                    vm.prank(owner);
                    _guard();
                    earn.park(address(rv), 5 * USDC, 0);
                    assertEq(usdc.balanceOf(owner), before, "the whole call rolled back");
                    assertEq(usdc.balanceOf(address(earn)), 0);
                }
            }

            function test_F14_controlVaultAsAgentIsAuthorisedWithoutCallback() public {
                // Same setup with the callback disabled: the vault-as-agent call is authorised, so in the
                // reentry tests above only the reentrancy guard can be what refuses the callback.
                OlyReenterVault rv = _reenterSetup(9);
                vm.prank(address(rv));
                vm.expectRevert(ShopEarn.ZeroAssets.selector);
                earn.unparkAll(address(rv), 0);
            }
        }

        // =================================================================================================
        // ShopFunding: F-08, F-09 (fund), F-12
        // =================================================================================================

        contract OlympixFundingTest is Test {
            uint256 constant USDC = 1e6;
            uint256 constant MAX_PER_MOVE = 200 * USDC;
            uint256 constant WEEKLY_CAP = 500 * USDC;

            MockUSDC usdc;
            MockGateway gateway; // conforming
            OlyPartialGateway partialGw; // takes only part of the amount
            ShopFunding funding;
            ShopFunding partialFunding;

            address owner = makeAddr("owner");
            address agent = makeAddr("agent");
            address stranger = makeAddr("stranger");

            function setUp() public {
                usdc = new MockUSDC();
                gateway = new MockGateway();
                partialGw = new OlyPartialGateway(100);
                vm.startPrank(owner);
                funding = new ShopFundingFactory(IERC20(address(usdc)), gateway).create(agent, MAX_PER_MOVE, WEEKLY_CAP);
                partialFunding =
                    new ShopFundingFactory(IERC20(address(usdc)), partialGw).create(agent, MAX_PER_MOVE, WEEKLY_CAP);
                usdc.mint(owner, 10_000 * USDC);
                usdc.approve(address(funding), type(uint256).max);
                usdc.approve(address(partialFunding), type(uint256).max);
                vm.stopPrank();
            }

            function _assertNothingMoved(uint256 ownerBefore) internal view {
                assertEq(usdc.balanceOf(owner), ownerBefore, "owner funds untouched");
                assertEq(usdc.balanceOf(address(partialFunding)), 0, "nothing stuck in ShopFunding");
                assertEq(usdc.balanceOf(address(partialGw)), 0, "gateway took nothing");
                assertEq(usdc.allowance(address(partialFunding), address(partialGw)), 0, "no allowance left");
                assertEq(partialGw.credited(owner), 0);
                assertEq(partialFunding.agentMovedInWeek(0), 0, "weekly counter rolled back");
            }

            // ---- F-08 ----------------------------------------------------------------------------------

            function test_F08_partialGatewayReverts_whenAgentFunds() public {
                partialGw.setPct(50);
                uint256 before = usdc.balanceOf(owner);
                vm.prank(agent);
                vm.expectRevert(ShopFunding.GatewayDidNotSpendAll.selector);
                partialFunding.fund(100 * USDC);
                _assertNothingMoved(before);
            }

            function test_F08_partialGatewayReverts_whenOwnerFunds() public {
                partialGw.setPct(99);
                uint256 before = usdc.balanceOf(owner);
                vm.prank(owner);
                vm.expectRevert(ShopFunding.GatewayDidNotSpendAll.selector);
                partialFunding.fund(100 * USDC);
                _assertNothingMoved(before);
            }

            function test_F08_gatewayThatTakesNothingReverts() public {
                partialGw.setPct(0);
                uint256 before = usdc.balanceOf(owner);
                vm.prank(agent);
                vm.expectRevert(ShopFunding.GatewayDidNotSpendAll.selector);
                partialFunding.fund(100 * USDC);
                _assertNothingMoved(before);
            }

            function testFuzz_F08_anyPartialSpendReverts(uint256 amount, uint256 pct) public {
                amount = bound(amount, 1, MAX_PER_MOVE);
                pct = bound(pct, 0, 99);
                partialGw.setPct(pct);
                uint256 before = usdc.balanceOf(owner);
                vm.prank(agent);
                vm.expectRevert(ShopFunding.GatewayDidNotSpendAll.selector);
                partialFunding.fund(amount);
                _assertNothingMoved(before);
            }

            function test_F08_conformingGatewayWorks_allowanceAndBalanceAreZero() public {
                uint256 before = usdc.balanceOf(owner);
                vm.prank(agent);
                funding.fund(150 * USDC);
                assertEq(gateway.credited(owner), 150 * USDC);
                assertEq(usdc.balanceOf(address(gateway)), 150 * USDC);
                assertEq(usdc.balanceOf(owner), before - 150 * USDC);
                assertEq(usdc.allowance(address(funding), address(gateway)), 0, "allowance is 0");
                assertEq(usdc.balanceOf(address(funding)), 0, "no USDC left in ShopFunding");
            }

            function testFuzz_F08_conformingGatewayAlwaysLeavesZero(uint256 amount) public {
                amount = bound(amount, 1, MAX_PER_MOVE);
                vm.prank(owner);
                funding.fund(amount);
                assertEq(usdc.allowance(address(funding), address(gateway)), 0);
                assertEq(usdc.balanceOf(address(funding)), 0);
                assertEq(gateway.credited(owner), amount);
            }

            // ---- F-09 (ACCEPTED RISK, optional ShopFunding.fund variant) -------------------------------

            function test_F09_weeklyCapWindowBoundary_acceptedRisk_fund() public {
                uint256 start = funding.startedAt();
                vm.warp(start + 1 weeks - 1);
                assertEq(funding.currentWeek(), 0);
                _fundCap();
                assertEq(funding.remainingThisWeek(), 0);
                vm.prank(agent);
                vm.expectRevert(abi.encodeWithSelector(ShopFunding.OverWeeklyCap.selector, 1, 0));
                funding.fund(1);

                vm.warp(start + 1 weeks);
                assertEq(funding.currentWeek(), 1);
                assertEq(funding.remainingThisWeek(), WEEKLY_CAP);
                _fundCap();
                assertEq(gateway.credited(owner), 2 * WEEKLY_CAP, "2x the weekly cap moved within 1 second");
            }

            function _fundCap() internal {
                vm.startPrank(agent);
                funding.fund(200 * USDC);
                funding.fund(200 * USDC);
                funding.fund(100 * USDC);
                vm.stopPrank();
            }

            // ---- F-12 (arbitrary-send-erc20 false positive: fund cannot move the owner's USDC freely) --

            function test_F12_strangerCannotFund() public {
                vm.prank(stranger);
                vm.expectRevert(ShopFunding.NotAuthorized.selector);
                funding.fund(1 * USDC);
                assertEq(usdc.balanceOf(owner), 10_000 * USDC);
                assertEq(gateway.credited(owner), 0);
            }

            function testFuzz_F12_anyOtherCallerCannotFund(address caller, uint256 amount) public {
                vm.assume(caller != owner && caller != agent);
                amount = bound(amount, 1, MAX_PER_MOVE);
                vm.prank(caller);
                vm.expectRevert(ShopFunding.NotAuthorized.selector);
                funding.fund(amount);
                assertEq(usdc.balanceOf(owner), 10_000 * USDC);
            }

            function test_F12_agentCannotFundWithoutTheOwnersUsdcApproval() public {
                vm.prank(owner);
                usdc.approve(address(funding), 0);
                vm.prank(agent);
                vm.expectRevert(bytes("allowance"));
                funding.fund(1 * USDC);
                assertEq(usdc.balanceOf(owner), 10_000 * USDC);
                assertEq(funding.agentMovedInWeek(0), 0);
            }

            function test_F12_agentIsHeldToLimitsAndPause() public {
                vm.startPrank(agent);
                vm.expectRevert(
                    abi.encodeWithSelector(ShopFunding.OverMoveLimit.selector, MAX_PER_MOVE + 1, MAX_PER_MOVE)
                );
                funding.fund(MAX_PER_MOVE + 1);
                funding.fund(200 * USDC);
                funding.fund(200 * USDC);
                funding.fund(100 * USDC);
                vm.expectRevert(abi.encodeWithSelector(ShopFunding.OverWeeklyCap.selector, 1, 0));
                funding.fund(1);
                funding.pause();
                vm.expectRevert(Pausable.EnforcedPause.selector);
                funding.fund(1);
                vm.stopPrank();
                assertEq(usdc.balanceOf(owner), 10_000 * USDC - WEEKLY_CAP);
            }

            function test_F12_theOnlyDestinationIsTheOwnersGatewayBalance() public {
                vm.prank(agent);
                funding.fund(100 * USDC);
                assertEq(gateway.credited(owner), 100 * USDC);
                assertEq(gateway.credited(agent), 0);
                assertEq(gateway.credited(stranger), 0);
                assertEq(usdc.balanceOf(agent), 0);
                assertEq(usdc.balanceOf(stranger), 0);
                assertEq(usdc.balanceOf(address(funding)), 0);
            }
        }

        // =================================================================================================
        // ShopPayables: F-09, F-11
        // =================================================================================================

        contract OlympixPayablesTest is Test {
            uint256 constant USDC = 1e6;
            uint256 constant MAX_PER_PAYMENT = 300 * USDC;
            uint256 constant WEEKLY_CAP = 1_000 * USDC;

            MockUSDC usdc;
            ShopPayablesFactory factory;
            ShopPayables shop;

            address owner = makeAddr("owner");
            address agent = makeAddr("agent");
            address supplier = makeAddr("supplier");
            address stranger = makeAddr("stranger");

            function setUp() public {
                usdc = new MockUSDC();
                factory = new ShopPayablesFactory(IERC20(address(usdc)));
                vm.startPrank(owner);
                shop = factory.create(agent, MAX_PER_PAYMENT, WEEKLY_CAP);
                usdc.mint(owner, 10_000 * USDC);
                usdc.approve(address(shop), type(uint256).max);
                shop.setPayee(supplier, true);
                vm.stopPrank();
            }

            function _agentPays(uint256 amount, uint256 n) internal {
                vm.prank(agent);
                shop.pay(supplier, amount, bytes32(n));
            }

            // ---- F-09 (ACCEPTED RISK: fixed window) ----------------------------------------------------

            function test_F09_weeklyCapWindowBoundary_acceptedRisk() public {
                uint256 start = shop.startedAt();
                vm.warp(start + 1 weeks - 1); // the very last second of week 0
                assertEq(shop.currentWeek(), 0);
                _agentPays(300 * USDC, 1);
                _agentPays(300 * USDC, 2);
                _agentPays(300 * USDC, 3);
                _agentPays(100 * USDC, 4);
                assertEq(shop.remainingThisWeek(), 0, "the week-0 cap is fully used");
                vm.prank(agent);
                vm.expectRevert(abi.encodeWithSelector(ShopPayables.OverWeeklyCap.selector, 1, 0));
                shop.pay(supplier, 1, bytes32(uint256(99)));
                assertEq(usdc.balanceOf(supplier), WEEKLY_CAP);

                vm.warp(start + 1 weeks); // one second later: week 1, counter is fresh
                assertEq(shop.currentWeek(), 1);
                assertEq(shop.remainingThisWeek(), WEEKLY_CAP);
                _agentPays(300 * USDC, 5);
                _agentPays(300 * USDC, 6);
                _agentPays(300 * USDC, 7);
                _agentPays(100 * USDC, 8);
                assertEq(shop.remainingThisWeek(), 0);
                assertEq(usdc.balanceOf(supplier), 2 * WEEKLY_CAP, "2x the weekly cap paid within 1 second");
            }

            // ---- F-11 (arbitrary-send-erc20 false positive: pay cannot move the owner's USDC freely) --

            function test_F11_strangerCannotPay_evenToAnApprovedPayee() public {
                vm.prank(stranger);
                vm.expectRevert(ShopPayables.NotAuthorized.selector);
                shop.pay(supplier, 1 * USDC, bytes32(uint256(1)));
                assertEq(usdc.balanceOf(owner), 10_000 * USDC);
                assertEq(usdc.balanceOf(supplier), 0);
                assertFalse(shop.paid(bytes32(uint256(1))));
            }

            function testFuzz_F11_anyOtherCallerCannotPay(
                address caller,
                address payee,
                uint256 amount,
                bytes32 invoice
            ) public {
                vm.assume(caller != owner && caller != agent);
                vm.assume(payee != address(0) && amount != 0 && invoice != bytes32(0));
                uint256 payeeBefore = usdc.balanceOf(payee);
                vm.prank(caller);
                vm.expectRevert(ShopPayables.NotAuthorized.selector);
                shop.pay(payee, amount, invoice);
                assertEq(usdc.balanceOf(owner), 10_000 * USDC);
                assertEq(usdc.balanceOf(payee), payeeBefore);
            }

            function testFuzz_F11_agentCannotPayAnUnapprovedPayee(address payee, uint256 amount) public {
                vm.assume(payee != address(0) && payee != supplier);
                amount = bound(amount, 1, MAX_PER_PAYMENT);
                uint256 payeeBefore = usdc.balanceOf(payee);
                vm.prank(agent);
                vm.expectRevert(abi.encodeWithSelector(ShopPayables.PayeeNotApproved.selector, payee));
                shop.pay(payee, amount, bytes32(uint256(1)));
                assertEq(usdc.balanceOf(owner), 10_000 * USDC);
                assertEq(usdc.balanceOf(payee), payeeBefore);
            }

            function test_F11_agentCannotPayItselfOrBeMadeAPayee() public {
                vm.prank(agent);
                vm.expectRevert(abi.encodeWithSelector(ShopPayables.PayeeNotApproved.selector, agent));
                shop.pay(agent, 1 * USDC, bytes32(uint256(1)));
                vm.prank(owner);
                vm.expectRevert(ShopPayables.InvalidAddress.selector);
                shop.setPayee(agent, true);
                vm.prank(agent);
                vm.expectRevert(abi.encodeWithSelector(ShopPayables.PayeeNotApproved.selector, owner));
                shop.pay(owner, 1 * USDC, bytes32(uint256(2)));
            }

            function test_F11_agentCannotPayWithoutTheOwnersUsdcApproval() public {
                vm.prank(owner);
                usdc.approve(address(shop), 0);
                vm.prank(agent);
                vm.expectRevert(bytes("allowance"));
                shop.pay(supplier, 1 * USDC, bytes32(uint256(1)));
                assertEq(usdc.balanceOf(owner), 10_000 * USDC);
                assertFalse(shop.paid(bytes32(uint256(1))), "state rolled back with the failed transfer");
                assertEq(shop.agentSpentInWeek(0), 0);
            }

            function test_F11_agentIsHeldToLimitsAndPause() public {
                vm.startPrank(agent);
                vm.expectRevert(
                    abi.encodeWithSelector(ShopPayables.OverPaymentLimit.selector, MAX_PER_PAYMENT + 1, MAX_PER_PAYMENT)
                );
                shop.pay(supplier, MAX_PER_PAYMENT + 1, bytes32(uint256(1)));
                shop.pause();
                vm.expectRevert(Pausable.EnforcedPause.selector);
                shop.pay(supplier, 1, bytes32(uint256(2)));
                vm.stopPrank();
                assertEq(usdc.balanceOf(owner), 10_000 * USDC);
            }

            function testFuzz_F11_usdcOnlyMovesFromTheOwnerToTheApprovedPayee(uint256 amount) public {
                amount = bound(amount, 1, MAX_PER_PAYMENT);
                vm.prank(agent);
                shop.pay(supplier, amount, bytes32(uint256(1)));
                assertEq(usdc.balanceOf(owner), 10_000 * USDC - amount);
                assertEq(usdc.balanceOf(supplier), amount);
                assertEq(usdc.balanceOf(agent), 0);
                assertEq(usdc.balanceOf(stranger), 0);
                assertEq(usdc.balanceOf(address(shop)), 0);
            }

            function test_F11_theOwnerHasToSignLargePaymentsThemselves() public {
                vm.prank(agent);
                vm.expectRevert(
                    abi.encodeWithSelector(ShopPayables.OverPaymentLimit.selector, MAX_PER_PAYMENT + 1, MAX_PER_PAYMENT)
                );
                shop.pay(supplier, MAX_PER_PAYMENT + 1, bytes32(uint256(1)));
                vm.prank(owner);
                shop.pay(supplier, MAX_PER_PAYMENT + 1, bytes32(uint256(1)));
                assertEq(usdc.balanceOf(supplier), MAX_PER_PAYMENT + 1);
            }
        }

        // =================================================================================================
        // F-05: zero-address constructors
        // =================================================================================================

        contract OlympixConstructorTest is Test {
            address a = makeAddr("a");
            address b = makeAddr("b");

            function test_F05_payablesFactoryRejectsZeroUsdc() public {
                vm.expectRevert(ShopPayablesFactory.InvalidAddress.selector);
                new ShopPayablesFactory(IERC20(address(0)));
                assertEq(address(new ShopPayablesFactory(IERC20(a)).usdc()), a);
            }

            function test_F05_earnFactoryRejectsZeroUsdc() public {
                vm.expectRevert(ShopEarnFactory.InvalidAddress.selector);
                new ShopEarnFactory(IERC20(address(0)));
                assertEq(address(new ShopEarnFactory(IERC20(a)).usdc()), a);
            }

            function test_F05_fundingFactoryRejectsZeroUsdcOrZeroGateway() public {
                vm.expectRevert(ShopFundingFactory.InvalidAddress.selector);
                new ShopFundingFactory(IERC20(address(0)), IGatewayDeposits(b));
                vm.expectRevert(ShopFundingFactory.InvalidAddress.selector);
                new ShopFundingFactory(IERC20(a), IGatewayDeposits(address(0)));
                vm.expectRevert(ShopFundingFactory.InvalidAddress.selector);
                new ShopFundingFactory(IERC20(address(0)), IGatewayDeposits(address(0)));
                ShopFundingFactory ok = new ShopFundingFactory(IERC20(a), IGatewayDeposits(b));
                assertEq(address(ok.usdc()), a);
                assertEq(address(ok.gateway()), b);
            }

            function test_F05_decisionVerifierRejectsZeroAnchorOrZeroFactory() public {
                vm.expectRevert(DecisionVerifier.InvalidAddress.selector);
                new DecisionVerifier(JournalAnchor(address(0)), IShopFactory(b));
                vm.expectRevert(DecisionVerifier.InvalidAddress.selector);
                new DecisionVerifier(JournalAnchor(a), IShopFactory(address(0)));
                vm.expectRevert(DecisionVerifier.InvalidAddress.selector);
                new DecisionVerifier(JournalAnchor(address(0)), IShopFactory(address(0)));
                DecisionVerifier ok = new DecisionVerifier(JournalAnchor(a), IShopFactory(b));
                assertEq(address(ok.journalAnchor()), a);
                assertEq(address(ok.factory()), b);
            }

            function test_F05_shopsRejectZeroUsdcAndFundingRejectsZeroGateway() public {
                vm.expectRevert(ShopPayables.InvalidAddress.selector);
                new ShopPayables(IERC20(address(0)), a, b, 1, 1);
                vm.expectRevert(ShopEarn.InvalidAddress.selector);
                new ShopEarn(IERC20(address(0)), a, b, 1, 1);
                vm.expectRevert(ShopFunding.InvalidAddress.selector);
                new ShopFunding(IERC20(address(0)), IGatewayDeposits(b), a, b, 1, 1);
                vm.expectRevert(ShopFunding.InvalidAddress.selector);
                new ShopFunding(IERC20(a), IGatewayDeposits(address(0)), a, b, 1, 1);
                assertEq(new ShopPayables(IERC20(a), a, b, 1, 1).owner(), a);
            }
        }

        // =================================================================================================
        // JournalAnchor: F-02, F-03 (both OPEN, current behaviour pinned)
        // =================================================================================================

        contract OlympixAnchorTest is Test {
            JournalAnchor registry;
            ShopPayables shop;

            address owner = makeAddr("owner");
            address agent = makeAddr("agent");
            address newAgent = makeAddr("newAgent");

            function setUp() public {
                registry = new JournalAnchor();
                ShopPayablesFactory factory = new ShopPayablesFactory(IERC20(address(new MockUSDC())));
                vm.prank(owner);
                shop = factory.create(agent, 1, 1);
            }

            bytes32[] none;

            function _root(uint256 n) internal pure returns (bytes32) {
                return MerkleTree.root(MerkleTree.leaves(n));
            }

            function test_F02_agentCannotExhaustSizeSpace() public {
                uint64 max = type(uint64).max;
                vm.startPrank(agent);
                registry.anchor(address(shop), _root(5), 5, none);
                vm.expectRevert(abi.encodeWithSelector(JournalAnchor.GrowthTooLarge.selector, uint64(5), max));
                registry.anchor(address(shop), bytes32("junk"), max, none);
                vm.stopPrank();

                // The shop keeps anchoring its real journal, with the same agent or a new one.
                bytes32 root6 = _root(6); // before the prank: sha256 is a call and would take it
                bytes32[] memory proof6 = MerkleTree.consistency(MerkleTree.leaves(6), 5);
                vm.prank(agent);
                registry.anchor(address(shop), root6, 6, proof6);
                vm.prank(owner);
                shop.setAgent(newAgent);
                bytes32 root7 = _root(7);
                bytes32[] memory proof7 = MerkleTree.consistency(MerkleTree.leaves(7), 6);
                vm.prank(newAgent);
                registry.anchor(address(shop), root7, 7, proof7);
                assertEq(registry.count(address(shop)), 3);
            }

            function testFuzz_F02_noAnchorLeapsPastMaxGrowth(uint64 first, uint64 size) public {
                uint64 maxGrowth = registry.MAX_GROWTH();
                first = uint64(bound(first, 1, maxGrowth));
                size = uint64(bound(size, uint256(first) + maxGrowth + 1, type(uint64).max));
                vm.startPrank(agent);
                registry.anchor(address(shop), bytes32("first"), first, none);
                vm.expectRevert(abi.encodeWithSelector(JournalAnchor.GrowthTooLarge.selector, first, size));
                registry.anchor(address(shop), bytes32("leap"), size, none);
                vm.stopPrank();
            }

            function test_F03_unrelatedRootWithLargerSizeRefused() public {
                vm.startPrank(agent);
                registry.anchor(address(shop), _root(10), 10, none);
                // A root with no relation to the first one is refused, with or without a proof.
                vm.expectRevert(JournalAnchor.NotConsistent.selector);
                registry.anchor(address(shop), keccak256("a completely different journal"), 11, none);
                bytes32[] memory proof = MerkleTree.consistency(MerkleTree.leaves(11), 10);
                vm.expectRevert(JournalAnchor.NotConsistent.selector);
                registry.anchor(address(shop), keccak256("a completely different journal"), 11, proof);
                vm.stopPrank();
                assertEq(registry.count(address(shop)), 1);
            }

            function testFuzz_F03_anyUnrelatedRootRefused(bytes32 root, uint64 size) public {
                size = uint64(bound(size, 11, 300));
                vm.assume(root != _root(size));
                bytes32[] memory proof = MerkleTree.consistency(MerkleTree.leaves(size), 10);
                vm.startPrank(agent);
                registry.anchor(address(shop), _root(10), 10, none);
                vm.expectRevert(JournalAnchor.NotConsistent.selector);
                registry.anchor(address(shop), root, size, proof);
                vm.stopPrank();
            }
        }

        // =================================================================================================
        // DecisionVerifier: F-06, F-07, F-17
        // =================================================================================================

        /// @dev Builds MANIFEST texts in exactly the shape the verifier reads, from chosen plain values.
        abstract contract OlyManifestBuilder {
            struct M {
                string at;
                string amount;
                string choice;
                string payment;
                string session;
                string tx;
                string invoice;
                uint256 n; // number of entry hashes
            }

            function _base() internal pure returns (M memory) {
                return M("2026-10-20T06:03:00+00:00", "125.5", "PAY_NOW", "paid", "s1", "0xabc", "INV-1", 3);
            }

            function _rep(bytes1 c, uint256 n) internal pure returns (bytes memory out) {
                out = new bytes(n);
                for (uint256 i = 0; i < n; i++) {
                    out[i] = c;
                }
            }

            function _entries(uint256 n) internal pure returns (bytes memory out) {
                if (n == 0) return "";
                out = new bytes(n * 69 - 1);
                uint256 w = 0;
                for (uint256 i = 0; i < n; i++) {
                    out[w++] = "\\";
                    out[w++] = '"';
                    for (uint256 k = 0; k < 64; k++) {
                        out[w++] = "a";
                    }
                    out[w++] = "\\";
                    out[w++] = '"';
                    if (i + 1 < n) out[w++] = ",";
                }
            }

            function _manifest(M memory f) internal pure returns (bytes memory) {
                return bytes.concat(
                    "embco-journal-v1\n",
                    _rep("b", 64),
                    '\n{"at":"',
                    bytes(f.at),
                    '","body":"{\\"amount\\":\\"',
                    bytes(f.amount),
                    '\\",\\"choice\\":\\"',
                    bytes(f.choice),
                    '\\",\\"entries\\":[',
                    _entries(f.n),
                    '],\\"payment\\":\\"',
                    bytes(f.payment),
                    '\\",\\"reason_hex\\":\\"6f6b\\",\\"session\\":\\"',
                    bytes(f.session),
                    '\\",\\"supplier_hex\\":\\"41\\",\\"tx\\":\\"',
                    bytes(f.tx),
                    '\\"}","invoice":"',
                    bytes(f.invoice),
                    '","kind":"MANIFEST","run":null}'
                );
            }

            /// @dev field 0..6 = at, amount, choice, payment, session, tx, invoice
            function _set(M memory f, uint256 field, string memory v) internal pure {
                if (field == 0) f.at = v;
                else if (field == 1) f.amount = v;
                else if (field == 2) f.choice = v;
                else if (field == 3) f.payment = v;
                else if (field == 4) f.session = v;
                else if (field == 5) f.tx = v;
                else f.invoice = v;
            }
        }

        contract OlympixVerifierTest is Test, OlyManifestBuilder {
            JournalAnchor registry;
            ShopList shops;
            DecisionVerifier verifier;
            Reader reader;
            bytes fixtureManifest;

            address agent = makeAddr("agent");
            address owner = makeAddr("owner");

            function setUp() public {
                registry = new JournalAnchor();
                shops = new ShopList();
                verifier = new DecisionVerifier(registry, IShopFactory(address(shops)));
                reader = new Reader();
                string memory json = vm.readFile("test/fixtures/decision-proof.json");
                fixtureManifest = abi.decode(vm.parseJsonBytes(json, ".proof"), (DecisionVerifier.Proof)).manifest;
            }

            /// @dev Anchors a one-entry journal holding `manifest` under `shop_`; returns the proof for it.
            function _anchorSingle(address shop_, bytes memory manifest) internal returns (bytes memory) {
                bytes32 leaf = sha256(manifest);
                bytes32 root = sha256(abi.encodePacked(bytes1(0x00), leaf));
                vm.prank(agent);
                registry.anchor(shop_, root, 1, new bytes32[](0));
                return abi.encode(
                    DecisionVerifier.Proof({
                        shop: shop_, anchor: 0, index: 0, path: new bytes32[](0), manifest: manifest
                    })
                );
            }

            function _verifyManifest(bytes memory manifest) internal returns (DecisionVerifier.Result memory) {
                address s = address(new OwnedShop(agent, owner));
                shops.add(owner, s);
                return verifier.verify(_anchorSingle(s, manifest));
            }

            function _ctl(bytes1 c) internal pure returns (string memory) {
                return string(abi.encodePacked("x", c, "y"));
            }

            // ---- F-07 ----------------------------------------------------------------------------------

            function test_F07_validManifestsStillParse() public view {
                DecisionVerifier.Result memory r = reader.read(fixtureManifest);
                assertEq(r.invoice, "PINV-1");
                assertEq(r.records, 8);
                DecisionVerifier.Result memory b = reader.read(_manifest(_base()));
                assertEq(b.invoice, "INV-1");
                assertEq(b.amount, "125.5");
                assertEq(b.decision, "PAY_NOW");
                assertEq(b.payment, "paid");
                assertEq(b.paymentTx, "0xabc");
                assertEq(b.decidedAt, "2026-10-20T06:03:00+00:00");
                assertEq(b.reason, "ok");
                assertEq(b.supplier, "A");
                assertEq(b.records, 3);
            }

            function test_F07_controlByteInAnyPlainValueIsRefused() public view {
                bytes1[5] memory bad = [bytes1(0x0a), 0x00, 0x1f, 0x09, 0x0d];
                for (uint256 field = 0; field < 7; field++) {
                    M memory ok = _base();
                    _set(ok, field, "xy");
                    assertEq(
                        reader.read(_manifest(ok)).invoice, field == 6 ? "xy" : "INV-1", "control case: plain value"
                    );
                    for (uint256 b = 0; b < bad.length; b++) {
                        M memory m = _base();
                        _set(m, field, _ctl(bad[b]));
                        assertEq(bytes(reader.read(_manifest(m)).invoice).length, 0, "control byte refused");
                    }
                }
            }

            function test_F07_spaceIsNotAControlByteAndIsStillAllowed() public view {
                M memory m = _base();
                m.invoice = "INV 1";
                assertEq(reader.read(_manifest(m)).invoice, "INV 1");
            }

            function test_F07_newlineInEachNamedFieldIsRefused() public view {
                M memory m = _base();
                m.invoice = "INV\n1";
                assertEq(bytes(reader.read(_manifest(m)).invoice).length, 0, "invoice");
                m = _base();
                m.amount = "12\n5";
                assertEq(bytes(reader.read(_manifest(m)).invoice).length, 0, "amount");
                m = _base();
                m.at = "2026-10-20\n";
                assertEq(bytes(reader.read(_manifest(m)).invoice).length, 0, "at");
                m = _base();
                m.payment = "\npaid";
                assertEq(bytes(reader.read(_manifest(m)).invoice).length, 0, "payment");
            }

            function testFuzz_F07_controlByteInsertedAnywhereInAValueIsRefused(uint8 field, uint8 cb, uint8 pos)
                public
                view
            {
                field = uint8(bound(field, 0, 6));
                cb = uint8(bound(cb, 0, 0x1f));
                bytes memory plain = "abcdefgh";
                uint256 at_ = bound(pos, 0, plain.length);
                bytes memory v = bytes.concat(_slice(plain, 0, at_), bytes1(cb), _slice(plain, at_, plain.length - at_));
                M memory m = _base();
                _set(m, field, string(v));
                assertEq(bytes(reader.read(_manifest(m)).invoice).length, 0);
            }

            function testFuzz_F07_controlByteAtAnyPositionOfARealManifestIsRefused(uint256 pos, uint8 cb) public view {
                cb = uint8(bound(cb, 0, 0x1f));
                pos = bound(pos, 0, fixtureManifest.length - 1);
                vm.assume(fixtureManifest[pos] != bytes1(cb));
                bytes memory t = bytes.concat(fixtureManifest);
                t[pos] = bytes1(cb);
                assertEq(bytes(reader.read(t).invoice).length, 0);
            }

            function test_F07_newlineAtEveryPositionOfARealManifestIsRefused() public view {
                for (uint256 pos = 0; pos < fixtureManifest.length; pos++) {
                    if (fixtureManifest[pos] == 0x0a) continue; // already a newline: the two framing ones are expected
                    bytes memory t = bytes.concat(fixtureManifest);
                    t[pos] = 0x0a;
                    assertEq(bytes(reader.read(t).invoice).length, 0, "newline refused");
                }
            }

            function test_F07_anchoredManifestWithControlByteIsNotReadByVerify() public {
                M memory m = _base();
                m.invoice = "INV\n1";
                DecisionVerifier.Result memory r = _verifyManifest(_manifest(m));
                assertFalse(r.verified);
                assertEq(r.answer, "this record is not a decision manifest");
                assertEq(bytes(r.invoice).length, 0);
                m = _base();
                m.amount = _ctl(0x00);
                r = _verifyManifest(_manifest(m));
                assertFalse(r.verified);
                assertEq(r.answer, "this record is not a decision manifest");
                // the same flow with clean values verifies
                r = _verifyManifest(_manifest(_base()));
                assertTrue(r.verified, r.answer);
                assertEq(r.invoice, "INV-1");
            }

            function _slice(bytes memory t, uint256 from, uint256 len) internal pure returns (bytes memory out) {
                out = new bytes(len);
                for (uint256 i = 0; i < len; i++) {
                    out[i] = t[from + i];
                }
            }

            // ---- F-17 ----------------------------------------------------------------------------------

            function _expectedAnswer(uint256 n) internal pure returns (string memory) {
                return string.concat(
                    "Anchored on Arc and unchanged since: the agent's decision on INV-1, which rests on ",
                    vm.toString(n),
                    " journal records"
                );
            }

            function _assertRecords(uint256 n) internal {
                M memory m = _base();
                m.n = n;
                DecisionVerifier.Result memory r = _verifyManifest(_manifest(m));
                assertTrue(r.verified, r.answer);
                assertEq(r.records, n);
                assertEq(r.answer, _expectedAnswer(n));
            }

            function test_F17_answerRendersSevenRecords() public {
                M memory m = _base();
                m.n = 7;
                DecisionVerifier.Result memory r = _verifyManifest(_manifest(m));
                assertTrue(r.verified, r.answer);
                assertEq(
                    r.answer,
                    "Anchored on Arc and unchanged since: the agent's decision on INV-1, which rests on 7 journal records"
                );
            }

            function test_F17_answerRendersDigitsForOneAndTensAndHundreds() public {
                uint256[7] memory ns = [uint256(1), 9, 10, 99, 100, 101, 1000];
                for (uint256 i = 0; i < ns.length; i++) {
                    _assertRecords(ns[i]);
                }
            }

            function test_F17_answerRendersALargeCount() public {
                _assertRecords(4_321);
            }

            function testFuzz_F17_answerRendersAnyCount(uint256 n) public {
                _assertRecords(bound(n, 1, 150));
            }

            /// @dev A manifest lists at least one entry hash, so "0 records" can not come out of `verify`:
            ///      an empty list is refused as "not a decision manifest" (and `_str(0)` is unreachable).
            function test_F17_zeroRecordsIsNotAManifest() public {
                M memory m = _base();
                m.n = 0;
                assertEq(bytes(reader.read(_manifest(m)).invoice).length, 0);
                DecisionVerifier.Result memory r = _verifyManifest(_manifest(m));
                assertFalse(r.verified);
                assertEq(r.answer, "this record is not a decision manifest");
            }

            // ---- F-06 (OPEN: whole-list scan of the owner's shops) -------------------------------------

            function _gasOf(DecisionVerifier v, bytes memory proof) internal view returns (uint256 used, bool ok) {
                uint256 g0 = gasleft();
                DecisionVerifier.Result memory r = v.verify(proof);
                used = g0 - gasleft();
                ok = r.verified;
            }

            function test_F06_fromFactoryScansTheWholeShopList_openFinding() public {
                ShopPayablesFactory factory = new ShopPayablesFactory(IERC20(address(new MockUSDC())));
                DecisionVerifier v = new DecisionVerifier(registry, IShopFactory(address(factory)));
                uint256 count = 300;
                address[] memory made = new address[](count);
                vm.startPrank(owner);
                for (uint256 i = 0; i < count; i++) {
                    made[i] = address(factory.create(agent, 1, 1));
                }
                vm.stopPrank();
                assertEq(factory.shopsOf(owner).length, count);
                vm.prank(makeAddr("lone"));
                address lone = address(factory.create(agent, 1, 1));

                bytes memory m = _manifest(_base());
                bytes memory pFirst = _anchorSingle(made[0], m);
                bytes memory pLast = _anchorSingle(made[count - 1], m);
                bytes memory pLone = _anchorSingle(lone, m);

                // warm up so all three measurements see the same warm storage
                _gasOf(v, pFirst);
                _gasOf(v, pLast);
                _gasOf(v, pLone);

                (uint256 gFirst, bool okFirst) = _gasOf(v, pFirst);
                (uint256 gLast, bool okLast) = _gasOf(v, pLast);
                (uint256 gLone, bool okLone) = _gasOf(v, pLone);
                console.log("verify gas, first of 300 shops:", gFirst);
                console.log("verify gas, last of 300 shops :", gLast);
                console.log("verify gas, owner with 1 shop :", gLone);

                assertTrue(okFirst && okLast && okLone, "all still verify");
                assertGt(gLast, gFirst, "the last shop costs more than the first: the list is scanned linearly");
                assertGt(
                    gFirst, gLone, "an owner with 300 shops costs more even for the first one: the whole list is copied"
                );
            }
        }
