// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {JournalAnchor} from "../src/JournalAnchor.sol";
import {MerkleTree} from "./MerkleTree.sol";

contract FakeShop {
    address public agent;

    constructor(address agent_) {
        agent = agent_;
    }

    function setAgent(address agent_) external {
        agent = agent_;
    }
}

contract JournalAnchorTest is Test {
    JournalAnchor registry;
    FakeShop shop;
    address agent = makeAddr("agent");
    address stranger = makeAddr("stranger");
    bytes32[] none;

    event Anchored(address indexed shop, uint256 indexed index, bytes32 root, uint64 size, address agent);

    function setUp() public {
        registry = new JournalAnchor();
        shop = new FakeShop(agent);
    }

    function _root(uint256 n) internal pure returns (bytes32) {
        return MerkleTree.root(MerkleTree.leaves(n));
    }

    /// @dev Anchors the first `n` entries of the test journal, with the proof from the last anchor.
    function _grow(address who, uint64 n) internal {
        uint64 last = registry.latest(address(shop)).size;
        bytes32[] memory proof = last == 0 ? none : MerkleTree.consistency(MerkleTree.leaves(n), last);
        bytes32 root = _root(n); // before the prank: sha256 is a call and would take it
        vm.prank(who);
        registry.anchor(address(shop), root, n, proof);
    }

    function test_agentAnchorsAndAnyoneReadsIt() public {
        vm.warp(1_760_000_000);
        vm.expectEmit(true, true, false, true);
        emit Anchored(address(shop), 0, _root(10), 10, agent);
        _grow(agent, 10);

        JournalAnchor.Anchor memory last = registry.latest(address(shop));
        assertEq(last.root, _root(10));
        assertEq(last.size, 10);
        assertEq(last.anchoredAt, 1_760_000_000);
        assertEq(registry.count(address(shop)), 1);
    }

    function test_historyIsKeptInOrder() public {
        _grow(agent, 10);
        _grow(agent, 25);

        assertEq(registry.count(address(shop)), 2);
        assertEq(registry.anchorAt(address(shop), 0).root, _root(10));
        assertEq(registry.anchorAt(address(shop), 1).size, 25);
        assertEq(registry.latest(address(shop)).root, _root(25));
    }

    function test_onlyTheShopsAgentAnchors() public {
        vm.expectRevert(abi.encodeWithSelector(JournalAnchor.NotShopAgent.selector, address(shop), stranger));
        vm.prank(stranger);
        registry.anchor(address(shop), bytes32("forged"), 10, none);
    }

    function test_aNewAgentTakesOverAndTheOldOneCannot() public {
        _grow(agent, 10);
        address next = makeAddr("next");
        shop.setAgent(next);

        bytes32[] memory proof = MerkleTree.consistency(MerkleTree.leaves(20), 10);
        bytes32 root20 = _root(20);
        vm.expectRevert(abi.encodeWithSelector(JournalAnchor.NotShopAgent.selector, address(shop), agent));
        vm.prank(agent);
        registry.anchor(address(shop), root20, 20, proof);

        _grow(next, 20);
        assertEq(registry.count(address(shop)), 2);
    }

    function test_aStolenAgentKeyCannotStopTheShopAnchoringForGood() public {
        _grow(agent, 4);
        // the stolen key extends the real 4 entries with 3 junk ones, with a valid proof
        bytes32[] memory junk = MerkleTree.leaves(7);
        for (uint256 i = 4; i < 7; i++) {
            junk[i] = keccak256(abi.encode("junk", i));
        }
        bytes32[] memory junkProof = MerkleTree.consistency(junk, 4);
        bytes32 junkRoot = MerkleTree.root(junk);
        vm.prank(agent);
        registry.anchor(address(shop), junkRoot, 7, junkProof);

        // the owner names a new agent, which anchors the real journal as a new chain
        address next = makeAddr("next");
        shop.setAgent(next);
        bytes32 root5 = _root(5);
        vm.prank(next);
        registry.anchor(address(shop), root5, 5, none);
        _grow(next, 9);

        assertEq(registry.count(address(shop)), 4);
        assertEq(registry.anchoredBy(address(shop), 1), agent);
        assertEq(registry.anchoredBy(address(shop), 2), next);
        assertEq(registry.latest(address(shop)).root, _root(9));
    }

    function test_aNewChainStillProvesEachStepAndStartsCapped() public {
        _grow(agent, 10);
        address next = makeAddr("next");
        shop.setAgent(next);
        uint64 tooBig = registry.MAX_GROWTH() + 1;
        vm.expectRevert(abi.encodeWithSelector(JournalAnchor.GrowthTooLarge.selector, uint64(0), tooBig));
        vm.prank(next);
        registry.anchor(address(shop), bytes32("big"), tooBig, none);

        bytes32 root3 = _root(3);
        vm.prank(next);
        registry.anchor(address(shop), root3, 3, none);
        // from here on the new agent's own anchors must extend each other
        bytes32 root6 = _root(6);
        vm.expectRevert(JournalAnchor.NotConsistent.selector);
        vm.prank(next);
        registry.anchor(address(shop), root6, 6, none);
    }

    function test_anAgentNamedAgainResumesFromTheLastAnchorOnlyIfItWroteIt() public {
        _grow(agent, 10);
        address next = makeAddr("next");
        shop.setAgent(next);
        shop.setAgent(agent);
        // nobody anchored in between: the same agent's chain goes on
        bytes32 root12 = _root(12);
        vm.expectRevert(JournalAnchor.NotConsistent.selector);
        vm.prank(agent);
        registry.anchor(address(shop), root12, 12, none);
        _grow(agent, 12);
    }

    function test_theJournalCanOnlyGrow() public {
        _grow(agent, 10);
        address other = address(new FakeShop(agent));
        vm.startPrank(agent);
        vm.expectRevert(abi.encodeWithSelector(JournalAnchor.SizeMustGrow.selector, uint64(10), uint64(10)));
        registry.anchor(address(shop), bytes32("rewritten"), 10, none);
        vm.expectRevert(abi.encodeWithSelector(JournalAnchor.SizeMustGrow.selector, uint64(10), uint64(4)));
        registry.anchor(address(shop), bytes32("shorter"), 4, none);
        vm.expectRevert(abi.encodeWithSelector(JournalAnchor.SizeMustGrow.selector, uint64(0), uint64(0)));
        registry.anchor(other, bytes32("empty"), 0, none);
        vm.stopPrank();
    }

    function test_aRewrittenPastIsRefused() public {
        _grow(agent, 10);
        bytes32[] memory other = MerkleTree.leaves(11);
        other[3] = MerkleTree.leaf(999); // entry 3 changed after it was anchored
        bytes32[] memory proof = MerkleTree.consistency(other, 10);
        bytes32 otherRoot = MerkleTree.root(other);
        vm.expectRevert(JournalAnchor.NotConsistent.selector);
        vm.prank(agent);
        registry.anchor(address(shop), otherRoot, 11, proof);
    }

    function test_aMissingOrChangedProofIsRefused() public {
        _grow(agent, 10);
        bytes32[] memory proof = MerkleTree.consistency(MerkleTree.leaves(20), 10);
        bytes32 root20 = _root(20);
        vm.startPrank(agent);
        vm.expectRevert(JournalAnchor.NotConsistent.selector);
        registry.anchor(address(shop), root20, 20, none);
        proof[0] = bytes32("changed");
        vm.expectRevert(JournalAnchor.NotConsistent.selector);
        registry.anchor(address(shop), root20, 20, proof);
        vm.stopPrank();
    }

    function test_oneAnchorAddsAtMostMaxGrowth() public {
        uint64 max = registry.MAX_GROWTH();
        vm.expectRevert(abi.encodeWithSelector(JournalAnchor.GrowthTooLarge.selector, uint64(0), max + 1));
        vm.prank(agent);
        registry.anchor(address(shop), bytes32("first"), max + 1, none);

        _grow(agent, 10);
        vm.expectRevert(abi.encodeWithSelector(JournalAnchor.GrowthTooLarge.selector, uint64(10), 10 + max + 1));
        vm.prank(agent);
        registry.anchor(address(shop), bytes32("leap"), 10 + max + 1, none);
        vm.expectRevert(abi.encodeWithSelector(JournalAnchor.GrowthTooLarge.selector, uint64(10), type(uint64).max));
        vm.prank(agent);
        registry.anchor(address(shop), bytes32("leap"), type(uint64).max, none);
    }

    function test_exactlyMaxGrowthIsAccepted() public {
        uint64 max = registry.MAX_GROWTH();
        _grow(agent, 10);
        _grow(agent, 10 + max);
        assertEq(registry.latest(address(shop)).size, 10 + max);
    }

    /// @dev Strangers on both sides of the agent's address are refused alike.
    function test_noStrangerAnchorsWhateverItsAddress() public {
        address[2] memory strangers = [address(uint160(agent) + 1), address(uint160(agent) - 1)];
        for (uint256 k = 0; k < 2; k++) {
            vm.expectRevert(abi.encodeWithSelector(JournalAnchor.NotShopAgent.selector, address(shop), strangers[k]));
            vm.prank(strangers[k]);
            registry.anchor(address(shop), bytes32("forged"), 10, none);
        }
    }

    function test_aNewAgentBelowTheOldOneStartsItsOwnChain() public {
        _grow(agent, 10);
        address next = address(uint160(agent) - 1);
        shop.setAgent(next);
        bytes32 root3 = _root(3);
        vm.prank(next);
        registry.anchor(address(shop), root3, 3, none);
        assertEq(registry.latest(address(shop)).size, 3);
    }

    /// @dev The chain is decided by the anchor right before, not by an older one.
    function test_theAnchorRightBeforeDecidesTheChain() public {
        _grow(agent, 4);
        _grow(agent, 8);
        address next = makeAddr("next");
        shop.setAgent(next);
        bytes32 root3 = _root(3);
        vm.prank(next);
        registry.anchor(address(shop), root3, 3, none);
        bytes32 root6 = _root(6);
        vm.expectRevert(JournalAnchor.NotConsistent.selector);
        vm.prank(next);
        registry.anchor(address(shop), root6, 6, none);
    }

    /// @dev 16 and 16 + MAX_GROWTH share no bits, so only the difference counts.
    function test_maxGrowthIsMeasuredAsTheDifference() public {
        uint64 max = registry.MAX_GROWTH();
        _grow(agent, 16);
        _grow(agent, 16 + max);
        assertEq(registry.latest(address(shop)).size, 16 + max);
    }

    function test_emptyShopHasNoAnchor() public view {
        JournalAnchor.Anchor memory empty = registry.latest(address(shop));
        assertEq(empty.size, 0);
        assertEq(empty.root, bytes32(0));
    }

    function test_aFakeShopOnlyWritesUnderItsOwnAddress() public {
        FakeShop fake = new FakeShop(stranger);
        vm.prank(stranger);
        registry.anchor(address(fake), bytes32("fake"), 99, none);
        assertEq(registry.count(address(shop)), 0);
        assertEq(registry.count(address(fake)), 1);
    }

    function testFuzz_sizeMustStrictlyGrow(uint64 first, uint64 second) public {
        first = uint64(bound(first, 1, 200));
        second = uint64(bound(second, 0, 400));
        _grow(agent, first);
        if (second <= first) {
            vm.expectRevert(abi.encodeWithSelector(JournalAnchor.SizeMustGrow.selector, first, second));
            vm.prank(agent);
            registry.anchor(address(shop), bytes32("b"), second, none);
        } else {
            _grow(agent, second);
            assertEq(registry.latest(address(shop)).size, second);
        }
    }

    function testFuzz_anyChangedEntryBreaksConsistency(uint64 first, uint64 second, uint256 changed) public {
        first = uint64(bound(first, 1, 150));
        second = uint64(bound(second, first + 1, 300));
        changed = bound(changed, 0, first - 1);
        _grow(agent, first);
        bytes32[] memory other = MerkleTree.leaves(second);
        other[changed] = MerkleTree.leaf(changed + 1_000_000);
        bytes32[] memory proof = MerkleTree.consistency(other, first);
        bytes32 otherRoot = MerkleTree.root(other);
        vm.expectRevert(JournalAnchor.NotConsistent.selector);
        vm.prank(agent);
        registry.anchor(address(shop), otherRoot, second, proof);
    }
}
