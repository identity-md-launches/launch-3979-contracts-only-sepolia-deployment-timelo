// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Vm} from "forge-std/Vm.sol";
import {TimeLockMerkleDropH07 as Drop} from "../src/TimeLockMerkleDropH07.sol";
import {MerkleDropFixture} from "./helpers/MerkleDropFixture.sol";

contract TimeLockMerkleDropH07LifecycleTest is MerkleDropFixture {
    uint256 private constant UNLOCK = 1798675200;
    uint256 private constant EXPIRY = 1798761600;

    /// @dev Production bytecode with the fixture tree's root; see MerkleDropFixture.
    Drop private drop;
    address private owner;

    function setUp() public {
        vm.chainId(11155111);
        vm.warp(UNLOCK - 1);
        drop = _deployFixtureDrop();
        owner = drop.owner();
    }

    function test_oneWeiSurvivesClaimsAndFailedSweepsUntilOwnerRetry() public {
        address alice = makeAddr("alice");
        address bob = makeAddr("bob");
        vm.deal(alice, 1 wei);
        vm.prank(alice);
        (bool donated,) = address(drop).call{value: 1 wei}("");
        assertTrue(donated);

        vm.recordLogs();
        vm.expectRevert(Drop.NotYetUnlocked.selector);
        drop.claim(255, leaves[0], _proof(0));
        vm.warp(UNLOCK);
        vm.prank(alice);
        drop.claim(255, leaves[0], _proof(0));

        vm.warp(EXPIRY - 1);
        vm.prank(bob);
        vm.expectRevert(Drop.AlreadyClaimed.selector);
        drop.claim(255, leaves[0], _proof(0));
        vm.prank(bob);
        drop.claim(256, leaves[2], _proof(2));
        Vm.Log[] memory logs = vm.getRecordedLogs();
        assertEq(logs.length, 2);
        _checkClaimLog(logs[0], 255, alice, leaves[0], UNLOCK);
        _checkClaimLog(logs[1], 256, bob, leaves[2], EXPIRY - 1);
        assertEq(address(drop).balance, 1 wei);

        vm.prank(owner);
        vm.expectRevert(Drop.NotYetExpired.selector);
        drop.sweepAfterExpiry(payable(alice));
        vm.warp(EXPIRY);
        vm.expectRevert(Drop.DropExpired.selector);
        drop.claim(257, leaves[1], _proof(1));

        // The owner originating a transaction does not authorize the intermediary.
        vm.prank(address(this), owner);
        vm.expectRevert(abi.encodeWithSelector(Drop.Unauthorized.selector, address(this)));
        drop.sweepAfterExpiry(payable(bob));
        vm.prank(owner);
        vm.expectRevert(Drop.NativeTransferFailed.selector);
        drop.sweepAfterExpiry(payable(address(this))); // no receive function
        assertEq(address(drop).balance, 1 wei);
        assertEq(bob.balance, 0);

        vm.prank(owner);
        drop.sweepAfterExpiry(payable(alice));
        assertEq(alice.balance, 1 wei);
        assertEq(address(drop).balance, 0);
        assertFalse(drop.isClaimed(257));
        _checkRecord(255, alice, leaves[0], UNLOCK);
        _checkRecord(256, bob, leaves[2], EXPIRY - 1);
    }

    function test_timestampWithUnlockInLow64BitsIsStillExpired() public {
        vm.warp((uint256(1) << 64) + UNLOCK);
        assertFalse(drop.isWindowOpen());
        vm.expectRevert(Drop.DropExpired.selector);
        drop.claim(0, _leaf(), _validProof());
        assertFalse(drop.isClaimed(0));
        vm.deal(address(drop), 1 wei);
        uint256 beforeSweep = owner.balance;
        vm.prank(owner);
        drop.sweepAfterExpiry(payable(owner));
        assertEq(address(drop).balance, 0);
        assertEq(owner.balance, beforeSweep + 1 wei);
    }

    function testFuzz_extraSiblingsInvalidateGenuineProofWithoutConsumingIndex(
        uint256 index,
        uint256 timestamp,
        bytes32[] memory siblings
    ) public {
        timestamp = bound(timestamp, UNLOCK, EXPIRY - 1);
        vm.warp(timestamp);
        if (siblings.length == 0) siblings = new bytes32[](1);
        // The path reaches the root and then continues: passing through the root is not enough.
        bytes32[] memory good = _validProof();
        bytes32[] memory extended = new bytes32[](good.length + siblings.length);
        for (uint256 i; i < extended.length; ++i) {
            extended[i] = i < good.length ? good[i] : siblings[i - good.length];
        }
        assertFalse(drop.verifyLeaf(_leaf(), extended));
        vm.expectRevert(Drop.InvalidProof.selector);
        drop.claim(index, _leaf(), extended);
        assertFalse(drop.isClaimed(index));

        drop.claim(index, _leaf(), good);
        _checkRecord(index, address(this), _leaf(), timestamp);
    }

    /// @dev Trees of any depth from 1 to 32, with siblings sorting on either side of the path.
    function testFuzz_genuineProofOfAnyDepthClaimsAtBothEndsOfWindow(
        bytes32 leaf,
        uint8 depthSeed,
        bytes32 salt
    ) public {
        bytes32[] memory proof = new bytes32[](bound(depthSeed, 1, 32));
        bytes32 root = leaf;
        for (uint256 i; i < proof.length; ++i) {
            proof[i] = keccak256(abi.encode(salt, i));
            root = _hashPair(root, proof[i]);
        }
        Drop deep = _deployWithRoot(root);

        vm.warp(UNLOCK);
        assertTrue(deep.verifyLeaf(leaf, proof));
        deep.claim(0, leaf, proof);
        assertTrue(deep.isClaimed(0));

        // Any one changed sibling breaks the path, wherever it is.
        uint256 position = uint256(salt) % proof.length;
        proof[position] = ~proof[position];
        vm.expectRevert(Drop.InvalidProof.selector);
        deep.claim(1, leaf, proof);
        assertFalse(deep.isClaimed(1));
        proof[position] = ~proof[position];

        vm.warp(EXPIRY - 1);
        deep.claim(1, leaf, proof);
        (address claimant, bytes32 recorded, uint64 claimedAt) = deep.claimRecord(1);
        assertEq(claimant, address(this));
        assertEq(recorded, leaf);
        assertEq(claimedAt, EXPIRY - 1);
    }

    function testFuzz_claimsPackOneBitEachWithoutTouchingAdjacentWord(uint248 word, uint8 offset) public {
        uint256 index = uint256(word) * 256 + offset;
        uint256 other = index ^ 255;
        uint256 adjacent = index ^ 256;
        vm.warp(UNLOCK);
        bytes32 slot = _bitmapSlot(index);
        assertEq(_bitmapSlot(other), slot);
        bytes32 adjacentSlot = _bitmapSlot(adjacent);
        assertNotEq(adjacentSlot, slot);

        drop.claim(index, _leaf(), _validProof());
        uint256 first = uint256(vm.load(address(drop), slot));
        assertEq(first, uint256(1) << offset);
        drop.claim(other, _leaf(), _validProof());
        assertEq(uint256(vm.load(address(drop), slot)), first | (uint256(1) << (255 - offset)));
        assertEq(vm.load(address(drop), adjacentSlot), bytes32(0));
        assertFalse(drop.isClaimed(adjacent));
    }

    // Discover the bitmap through its getter so changes to unrelated storage cannot move our probe.
    function _bitmapSlot(uint256 index) private returns (bytes32) {
        vm.record();
        drop.isClaimed(index);
        (bytes32[] memory reads,) = vm.accesses(address(drop));
        assertEq(reads.length, 1);
        return reads[0];
    }

    function _checkClaimLog(
        Vm.Log memory entry,
        uint256 index,
        address caller,
        bytes32 expectedLeaf,
        uint256 timestamp
    ) private view {
        assertEq(entry.emitter, address(drop));
        assertEq(entry.topics.length, 4);
        assertEq(entry.topics[0], keccak256("DropClaimed(uint8,uint256,address,bytes32,uint64)"));
        assertEq(entry.topics[1], bytes32(uint256(7)));
        assertEq(entry.topics[2], bytes32(index));
        assertEq(entry.topics[3], bytes32(uint256(uint160(caller))));
        assertEq(entry.data, abi.encode(expectedLeaf, timestamp));
    }

    function _checkRecord(uint256 index, address caller, bytes32 expectedLeaf, uint256 timestamp)
        private
        view
    {
        (address claimant, bytes32 leaf, uint64 claimedAt) = drop.claimRecord(index);
        assertTrue(drop.isClaimed(index));
        assertEq(claimant, caller);
        assertEq(leaf, expectedLeaf);
        assertEq(claimedAt, timestamp);
    }
}
