// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {Vm} from "forge-std/Vm.sol";
import {TimeLockMerkleDropH07} from "../src/TimeLockMerkleDropH07.sol";

contract TimeLockMerkleDropH07Test is Test {
    uint256 private constant UNLOCK = 1798675200;
    uint256 private constant EXPIRY = 1798761600;
    bytes32 private constant ROOT = 0x061ddb10b7a1203c5c58bf64c42ab1159e1bcb2a8964c4ed40f7a50105d4ace9;
    address private constant OWNER = 0x293a101C65A367263141E0F354f1c6fCD190CEf3;

    TimeLockMerkleDropH07 private drop;
    address private alice;
    address private bob;

    event DropClaimed(
        uint8 indexed dropHour,
        uint256 indexed index,
        address indexed claimant,
        bytes32 leaf,
        uint64 claimedAt
    );

    function setUp() public {
        drop = new TimeLockMerkleDropH07();
        alice = makeAddr("claimant Alice");
        bob = makeAddr("claimant Bob");
    }

    function test_constantsAndInitialState() public view {
        assertEq(drop.DROP_HOUR(), 7);
        assertEq(drop.UNLOCK_AT(), UNLOCK);
        assertEq(drop.EXPIRES_AT(), EXPIRY);
        assertEq(drop.EXPIRES_AT() - drop.UNLOCK_AT(), 1 days);
        assertEq(drop.MERKLE_ROOT(), ROOT);
        assertEq(drop.owner(), OWNER);
        assertEq(drop.symbol(), "TLMD07");
        assertEq(drop.totalSupply(), 0);
        assertEq(address(drop).balance, 0);
        _assertUnclaimed(0);
        _assertUnclaimed(type(uint256).max);
    }

    function test_windowBoundaries() public {
        vm.warp(UNLOCK - 1);
        assertFalse(drop.isWindowOpen());
        vm.warp(UNLOCK);
        assertTrue(drop.isWindowOpen());
        vm.warp(EXPIRY - 1);
        assertTrue(drop.isWindowOpen());
        vm.warp(EXPIRY);
        assertFalse(drop.isWindowOpen());
    }

    function test_claimRevertsAtUnlockMinusOneWithoutChangingState() public {
        vm.warp(UNLOCK - 1);
        vm.expectRevert(TimeLockMerkleDropH07.NotYetUnlocked.selector);
        drop.claim(7, ROOT, _emptyProof());
        _assertUnclaimed(7);
    }

    function test_claimAtUnlockRecordsCallerLeafTimeAndEvent() public {
        _claimAndAssert(7, alice, UNLOCK);
    }

    function test_claimAtExpiryMinusOneRecordsCallerLeafTimeAndEvent() public {
        _claimAndAssert(7, bob, EXPIRY - 1);
    }

    function test_claimRevertsExactlyAtExpiryWithoutChangingState() public {
        vm.warp(EXPIRY);
        vm.expectRevert(TimeLockMerkleDropH07.DropExpired.selector);
        drop.claim(7, ROOT, _emptyProof());
        _assertUnclaimed(7);
    }

    function test_duplicateCannotOverwriteOriginalClaim() public {
        _claimAndAssert(7, alice, UNLOCK);
        vm.warp(EXPIRY - 1);
        vm.prank(bob);
        vm.expectRevert(TimeLockMerkleDropH07.AlreadyClaimed.selector);
        drop.claim(7, ROOT, _emptyProof());
        _assertRecord(7, alice, ROOT, uint64(UNLOCK));
    }

    function test_revertPrecedenceTimeThenDuplicateThenProof() public {
        vm.warp(UNLOCK - 1);
        vm.expectRevert(TimeLockMerkleDropH07.NotYetUnlocked.selector);
        drop.claim(7, bytes32(0), _emptyProof());

        vm.warp(UNLOCK);
        drop.claim(7, ROOT, _emptyProof());
        vm.expectRevert(TimeLockMerkleDropH07.AlreadyClaimed.selector);
        drop.claim(7, bytes32(0), _emptyProof());

        vm.warp(EXPIRY);
        vm.expectRevert(TimeLockMerkleDropH07.DropExpired.selector);
        drop.claim(7, bytes32(0), _emptyProof());
        vm.expectRevert(TimeLockMerkleDropH07.DropExpired.selector);
        drop.claim(8, bytes32(0), _emptyProof());

        // A backward warp exists only in this test and proves the precise check order.
        vm.warp(UNLOCK - 1);
        vm.expectRevert(TimeLockMerkleDropH07.NotYetUnlocked.selector);
        drop.claim(7, ROOT, _emptyProof());
    }

    function test_invalidProofLeavesNoRecordOrEventAndAllowsRetry() public {
        vm.warp(UNLOCK);
        bytes32[] memory proof = new bytes32[](2);
        proof[0] = keccak256("invalid sibling one");
        proof[1] = keccak256("invalid sibling two");

        assertFalse(drop.verifyLeaf(ROOT, proof));
        vm.recordLogs();
        vm.expectRevert(TimeLockMerkleDropH07.InvalidProof.selector);
        drop.claim(7, ROOT, proof);
        Vm.Log[] memory logs = vm.getRecordedLogs();
        assertEq(logs.length, 0);
        _assertUnclaimed(7);
        _claimAndAssert(7, alice, UNLOCK);
    }

    function test_verifyLeafRemainsIndependentOfTimeAndClaimStatus() public {
        vm.warp(UNLOCK - 1);
        assertTrue(drop.verifyLeaf(ROOT, _emptyProof()));
        assertFalse(drop.verifyLeaf(bytes32(0), _emptyProof()));
        _claimAndAssert(7, alice, UNLOCK);
        assertTrue(drop.verifyLeaf(ROOT, _emptyProof()));
        vm.warp(EXPIRY);
        assertTrue(drop.verifyLeaf(ROOT, _emptyProof()));
    }

    function test_rawLeafCanBeReusedAtDifferentIndicesByDifferentCallers() public {
        // This is the explicitly requested raw-leaf API, not an address-bound allowlist.
        _claimAndAssert(7, alice, UNLOCK);
        _claimAndAssert(8, bob, UNLOCK + 1);
        _assertRecord(7, alice, ROOT, uint64(UNLOCK));
        _assertRecord(8, bob, ROOT, uint64(UNLOCK + 1));
    }

    function test_bitmapWordBoundariesAndMaximumIndex() public {
        uint256[9] memory indices = [uint256(0), 1, 254, 255, 256, 257, 511, 512, type(uint256).max];
        vm.warp(UNLOCK);
        for (uint256 i; i < indices.length; ++i) {
            assertFalse(drop.isClaimed(indices[i]));
            vm.prank(alice);
            drop.claim(indices[i], ROOT, _emptyProof());
            for (uint256 j; j <= i; ++j) {
                _assertRecord(indices[j], alice, ROOT, uint64(UNLOCK));
            }
        }
        _assertUnclaimed(2);
        _assertUnclaimed(253);
        _assertUnclaimed(258);
        _assertUnclaimed(510);
        _assertUnclaimed(513);
        _assertUnclaimed(type(uint256).max - 1);
    }

    function test_fullBitmapWordDoesNotChangeAdjacentWords() public {
        vm.warp(UNLOCK);
        for (uint256 i = 256; i < 512; ++i) {
            drop.claim(i, ROOT, _emptyProof());
        }
        for (uint256 i = 256; i < 512; ++i) {
            assertTrue(drop.isClaimed(i));
        }
        _assertUnclaimed(255);
        _assertUnclaimed(512);
        vm.expectRevert(TimeLockMerkleDropH07.AlreadyClaimed.selector);
        drop.claim(511, ROOT, _emptyProof());
    }

    function test_claimIsFreeAndNeverPaysOutOrMints() public {
        vm.deal(address(drop), 3 ether);
        vm.deal(alice, 1 ether);
        _claimAndAssert(7, alice, UNLOCK);
        assertEq(address(drop).balance, 3 ether);
        assertEq(alice.balance, 1 ether);
        assertEq(drop.totalSupply(), 0);
    }

    function test_claimRejectsAttachedETH() public {
        vm.warp(UNLOCK);
        vm.deal(alice, 1 ether);
        vm.prank(alice);
        (bool success,) = address(drop).call{value: 1 wei}(
            abi.encodeCall(TimeLockMerkleDropH07.claim, (7, ROOT, _emptyProof()))
        );
        assertFalse(success);
        _assertUnclaimed(7);
        assertEq(address(drop).balance, 0);
    }

    function test_noTokenPauseUpgradeOrOwnershipMutationEntryPoints() public {
        bytes[7] memory calls = [
            abi.encodeWithSignature("transfer(address,uint256)", bob, 1),
            abi.encodeWithSignature("approve(address,uint256)", bob, 1),
            abi.encodeWithSignature("mint(address,uint256)", bob, 1),
            abi.encodeWithSignature("pause()"),
            abi.encodeWithSignature("upgradeTo(address)", bob),
            abi.encodeWithSignature("transferOwnership(address)", bob),
            abi.encodeWithSignature("renounceOwnership()")
        ];
        for (uint256 i; i < calls.length; ++i) {
            vm.prank(OWNER);
            (bool success,) = address(drop).call(calls[i]);
            assertFalse(success);
        }
        assertEq(drop.owner(), OWNER);
    }

    function testFuzz_windowMatchesSpecification(uint256 timestamp) public {
        vm.warp(timestamp);
        assertEq(drop.isWindowOpen(), timestamp >= UNLOCK && timestamp < EXPIRY);
    }

    function testFuzz_claimInWindow(uint256 index, address caller, uint256 timestamp) public {
        vm.assume(caller != address(0) && caller != address(vm));
        timestamp = bound(timestamp, UNLOCK, EXPIRY - 1);
        _claimAndAssert(index, caller, timestamp);
        assertEq(drop.totalSupply(), 0);
        vm.prank(caller);
        vm.expectRevert(TimeLockMerkleDropH07.AlreadyClaimed.selector);
        drop.claim(index, ROOT, _emptyProof());
    }

    function testFuzz_claimBeforeUnlock(uint256 index, uint256 timestamp) public {
        timestamp = bound(timestamp, 0, UNLOCK - 1);
        vm.warp(timestamp);
        vm.expectRevert(TimeLockMerkleDropH07.NotYetUnlocked.selector);
        drop.claim(index, ROOT, _emptyProof());
        _assertUnclaimed(index);
    }

    function testFuzz_claimAtOrAfterExpiry(uint256 index, uint256 timestamp) public {
        timestamp = bound(timestamp, EXPIRY, type(uint256).max);
        vm.warp(timestamp);
        vm.expectRevert(TimeLockMerkleDropH07.DropExpired.selector);
        drop.claim(index, ROOT, _emptyProof());
        _assertUnclaimed(index);
    }

    function testFuzz_bitmapIndicesAreIndependent(uint256 index) public {
        uint256 sameWordNeighbor = index ^ 1;
        uint256 nextWordSameBit = index ^ 256;
        _claimAndAssert(index, alice, UNLOCK);
        _assertUnclaimed(sameWordNeighbor);
        _assertUnclaimed(nextWordSameBit);
        _claimAndAssert(sameWordNeighbor, bob, UNLOCK + 1);
        _claimAndAssert(nextWordSameBit, bob, UNLOCK + 2);
        _assertRecord(index, alice, ROOT, uint64(UNLOCK));
    }

    function testFuzz_invalidEmptyProofDoesNotConsumeIndex(uint256 index, bytes32 leaf) public {
        vm.assume(leaf != ROOT);
        vm.warp(UNLOCK);
        assertFalse(drop.verifyLeaf(leaf, _emptyProof()));
        vm.expectRevert(TimeLockMerkleDropH07.InvalidProof.selector);
        drop.claim(index, leaf, _emptyProof());
        _assertUnclaimed(index);
        _claimAndAssert(index, alice, UNLOCK);
    }

    function testFuzz_verifyLeafMatchesSortedPairCalculation(bytes32 leaf, bytes32[] memory proof)
        public
        view
    {
        bytes32 computed = leaf;
        for (uint256 i; i < proof.length; ++i) {
            computed = computed < proof[i]
                ? keccak256(abi.encode(computed, proof[i]))
                : keccak256(abi.encode(proof[i], computed));
        }
        assertEq(drop.verifyLeaf(leaf, proof), computed == ROOT);
    }

    function _claimAndAssert(uint256 index, address caller, uint256 timestamp) private {
        vm.warp(timestamp);
        vm.expectEmit(true, true, true, true, address(drop));
        emit DropClaimed(7, index, caller, ROOT, uint64(timestamp));
        vm.prank(caller);
        drop.claim(index, ROOT, _emptyProof());
        _assertRecord(index, caller, ROOT, uint64(timestamp));
    }

    function _assertUnclaimed(uint256 index) private view {
        assertFalse(drop.isClaimed(index));
        (address claimant, bytes32 leaf, uint64 claimedAt) = drop.claimRecord(index);
        assertEq(claimant, address(0));
        assertEq(leaf, bytes32(0));
        assertEq(claimedAt, 0);
    }

    function _assertRecord(uint256 index, address caller, bytes32 expectedLeaf, uint64 timestamp)
        private
        view
    {
        assertTrue(drop.isClaimed(index));
        (address claimant, bytes32 leaf, uint64 claimedAt) = drop.claimRecord(index);
        assertEq(claimant, caller);
        assertEq(leaf, expectedLeaf);
        assertEq(claimedAt, timestamp);
    }

    function _emptyProof() private pure returns (bytes32[] memory) {
        // No publisher tree or witness was supplied. The specified verifier accepts ROOT with [].
        return new bytes32[](0);
    }
}
