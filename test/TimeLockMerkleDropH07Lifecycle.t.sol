// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test, Vm} from "forge-std/Test.sol";
import {TimeLockMerkleDropH07 as Drop} from "../src/TimeLockMerkleDropH07.sol";

contract TimeLockMerkleDropH07LifecycleTest is Test {
    uint256 private constant UNLOCK = 1798675200;
    uint256 private constant EXPIRY = 1798761600;
    bytes32 private constant ROOT = 0x061ddb10b7a1203c5c58bf64c42ab1159e1bcb2a8964c4ed40f7a50105d4ace9;

    Drop private drop;
    address private owner;

    function setUp() public {
        vm.chainId(11155111);
        vm.warp(UNLOCK - 1);
        drop = new Drop();
        owner = drop.owner();
    }

    function test_oneWeiSurvivesClaimsAndFailedSweepsUntilOwnerRetry() public {
        address alice = makeAddr("alice");
        address bob = makeAddr("bob");
        bytes32[] memory proof = new bytes32[](0);
        vm.deal(alice, 1 wei);
        vm.prank(alice);
        (bool donated,) = address(drop).call{value: 1 wei}("");
        assertTrue(donated);

        vm.recordLogs();
        vm.expectRevert(Drop.NotYetUnlocked.selector);
        drop.claim(255, ROOT, proof);
        vm.warp(UNLOCK);
        vm.prank(alice);
        drop.claim(255, ROOT, proof);

        vm.warp(EXPIRY - 1);
        vm.prank(bob);
        vm.expectRevert(Drop.AlreadyClaimed.selector);
        drop.claim(255, ROOT, proof);
        vm.prank(bob);
        drop.claim(256, ROOT, proof);
        Vm.Log[] memory logs = vm.getRecordedLogs();
        assertEq(logs.length, 2);
        _checkClaimLog(logs[0], 255, alice, UNLOCK);
        _checkClaimLog(logs[1], 256, bob, EXPIRY - 1);
        assertEq(address(drop).balance, 1 wei);

        vm.prank(owner);
        vm.expectRevert(Drop.NotYetExpired.selector);
        drop.sweepAfterExpiry(payable(alice));
        vm.warp(EXPIRY);
        vm.expectRevert(Drop.DropExpired.selector);
        drop.claim(257, ROOT, proof);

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
        _checkRecord(255, alice, UNLOCK);
        _checkRecord(256, bob, EXPIRY - 1);
    }

    function test_timestampWithUnlockInLow64BitsIsStillExpired() public {
        vm.warp((uint256(1) << 64) + UNLOCK);
        assertFalse(drop.isWindowOpen());
        vm.expectRevert(Drop.DropExpired.selector);
        drop.claim(0, ROOT, new bytes32[](0));
        assertFalse(drop.isClaimed(0));
        vm.deal(address(drop), 1 wei);
        uint256 beforeSweep = owner.balance;
        vm.prank(owner);
        drop.sweepAfterExpiry(payable(owner));
        assertEq(address(drop).balance, 0);
        assertEq(owner.balance, beforeSweep + 1 wei);
    }

    function testFuzz_extraSiblingsInvalidateRootProofWithoutConsumingIndex(
        uint256 index,
        uint256 timestamp,
        bytes32[] memory siblings
    ) public {
        timestamp = bound(timestamp, UNLOCK, EXPIRY - 1);
        vm.warp(timestamp);
        // No publisher tree was supplied. ROOT verifies with an empty path, but the
        // verifier must process the whole path even when its starting value is ROOT.
        if (siblings.length == 0) siblings = new bytes32[](1);
        assertFalse(drop.verifyLeaf(ROOT, siblings));
        vm.expectRevert(Drop.InvalidProof.selector);
        drop.claim(index, ROOT, siblings);
        assertFalse(drop.isClaimed(index));

        bytes32[] memory empty = new bytes32[](0);
        assertTrue(drop.verifyLeaf(ROOT, empty));
        drop.claim(index, ROOT, empty);
        _checkRecord(index, address(this), timestamp);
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

        bytes32[] memory proof = new bytes32[](0);
        drop.claim(index, ROOT, proof);
        uint256 first = uint256(vm.load(address(drop), slot));
        assertEq(first, uint256(1) << offset);
        drop.claim(other, ROOT, proof);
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

    function _checkClaimLog(Vm.Log memory entry, uint256 index, address caller, uint256 timestamp)
        private
        view
    {
        assertEq(entry.emitter, address(drop));
        assertEq(entry.topics.length, 4);
        assertEq(entry.topics[0], keccak256("DropClaimed(uint8,uint256,address,bytes32,uint64)"));
        assertEq(entry.topics[1], bytes32(uint256(7)));
        assertEq(entry.topics[2], bytes32(index));
        assertEq(entry.topics[3], bytes32(uint256(uint160(caller))));
        assertEq(entry.data, abi.encode(ROOT, timestamp));
    }

    function _checkRecord(uint256 index, address caller, uint256 timestamp) private view {
        (address claimant, bytes32 leaf, uint64 claimedAt) = drop.claimRecord(index);
        assertTrue(drop.isClaimed(index));
        assertEq(claimant, caller);
        assertEq(leaf, ROOT);
        assertEq(claimedAt, timestamp);
    }
}
