// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Vm} from "forge-std/Vm.sol";
import {TimeLockMerkleDropH07} from "../src/TimeLockMerkleDropH07.sol";
import {MerkleDropFixture} from "./helpers/MerkleDropFixture.sol";

contract TimeLockMerkleDropH07Test is MerkleDropFixture {
    uint256 private constant UNLOCK = 1798675200;
    uint256 private constant EXPIRY = 1798761600;
    address private constant OWNER = 0x293a101C65A367263141E0F354f1c6fCD190CEf3;

    /// @dev Production bytecode with the fixture tree's root; see MerkleDropFixture.
    TimeLockMerkleDropH07 private drop;
    /// @dev The unmodified production contract with the real MERKLE_ROOT.
    TimeLockMerkleDropH07 private live;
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
        live = new TimeLockMerkleDropH07();
        drop = _deployFixtureDrop();
        alice = makeAddr("claimant Alice");
        bob = makeAddr("claimant Bob");
    }

    function test_constantsAndInitialState() public view {
        assertEq(live.DROP_HOUR(), 7);
        assertEq(live.UNLOCK_AT(), UNLOCK);
        assertEq(live.EXPIRES_AT(), EXPIRY);
        assertEq(live.EXPIRES_AT() - live.UNLOCK_AT(), 1 days);
        assertEq(live.MERKLE_ROOT(), ROOT);
        assertEq(live.owner(), OWNER);
        assertEq(live.symbol(), "TLMD07");
        assertEq(live.totalSupply(), 0);
        assertEq(address(live).balance, 0);
        assertFalse(live.isClaimed(0));
        assertFalse(live.isClaimed(type(uint256).max));
        _assertUnclaimed(0);
        _assertUnclaimed(type(uint256).max);
    }

    function test_fixtureDropIsProductionBytecodeWithOnlyTheRootReplaced() public view {
        assertEq(drop.MERKLE_ROOT(), treeRoot);
        assertTrue(treeRoot != ROOT);
        _assertOnlyRootDiffers(drop, live);
        assertEq(drop.DROP_HOUR(), 7);
        assertEq(drop.UNLOCK_AT(), UNLOCK);
        assertEq(drop.EXPIRES_AT(), EXPIRY);
        assertEq(drop.owner(), OWNER);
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
        drop.claim(7, _leaf(), _validProof());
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
        drop.claim(7, _leaf(), _validProof());
        _assertUnclaimed(7);
    }

    function test_duplicateCannotOverwriteOriginalClaim() public {
        _claimAndAssert(7, alice, UNLOCK);
        vm.warp(EXPIRY - 1);
        vm.prank(bob);
        vm.expectRevert(TimeLockMerkleDropH07.AlreadyClaimed.selector);
        drop.claim(7, _leaf(), _validProof());
        _assertRecord(7, alice, _leaf(), uint64(UNLOCK));
    }

    function test_revertPrecedenceTimeThenDuplicateThenProof() public {
        vm.warp(UNLOCK - 1);
        vm.expectRevert(TimeLockMerkleDropH07.NotYetUnlocked.selector);
        drop.claim(7, bytes32(0), _emptyProof());

        vm.warp(UNLOCK);
        drop.claim(7, _leaf(), _validProof());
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
        drop.claim(7, _leaf(), _validProof());
    }

    function test_invalidProofLeavesNoRecordOrEventAndAllowsRetry() public {
        vm.warp(UNLOCK);
        bytes32[] memory proof = new bytes32[](2);
        proof[0] = keccak256("invalid sibling one");
        proof[1] = keccak256("invalid sibling two");

        assertFalse(drop.verifyLeaf(_leaf(), proof));
        vm.recordLogs();
        vm.expectRevert(TimeLockMerkleDropH07.InvalidProof.selector);
        drop.claim(7, _leaf(), proof);
        Vm.Log[] memory logs = vm.getRecordedLogs();
        assertEq(logs.length, 0);
        _assertUnclaimed(7);
        _claimAndAssert(7, alice, UNLOCK);
    }

    function test_verifyLeafRemainsIndependentOfTimeAndClaimStatus() public {
        vm.warp(UNLOCK - 1);
        assertTrue(drop.verifyLeaf(_leaf(), _validProof()));
        assertFalse(drop.verifyLeaf(bytes32(0), _emptyProof()));
        _claimAndAssert(7, alice, UNLOCK);
        assertTrue(drop.verifyLeaf(_leaf(), _validProof()));
        vm.warp(EXPIRY);
        assertTrue(drop.verifyLeaf(_leaf(), _validProof()));
        // verifyLeaf is pure membership as specified, so it still reports the root itself; claim does not.
        assertTrue(live.verifyLeaf(ROOT, _emptyProof()));
        assertTrue(drop.verifyLeaf(treeRoot, _emptyProof()));
    }

    function test_rawLeafCanBeReusedAtDifferentIndicesByDifferentCallers() public {
        // This is the explicitly requested raw-leaf API, not an address-bound allowlist.
        // The witness is a genuine non-empty proof; the leaf is still not tied to an index or caller.
        _claimAndAssert(7, alice, UNLOCK);
        _claimAndAssert(8, bob, UNLOCK + 1);
        _assertRecord(7, alice, _leaf(), uint64(UNLOCK));
        _assertRecord(8, bob, _leaf(), uint64(UNLOCK + 1));
    }

    function test_bitmapWordBoundariesAndMaximumIndex() public {
        uint256[9] memory indices = [uint256(0), 1, 254, 255, 256, 257, 511, 512, type(uint256).max];
        vm.warp(UNLOCK);
        for (uint256 i; i < indices.length; ++i) {
            assertFalse(drop.isClaimed(indices[i]));
            vm.prank(alice);
            drop.claim(indices[i], _leaf(), _validProof());
            for (uint256 j; j <= i; ++j) {
                _assertRecord(indices[j], alice, _leaf(), uint64(UNLOCK));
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
            drop.claim(i, _leaf(), _validProof());
        }
        for (uint256 i = 256; i < 512; ++i) {
            assertTrue(drop.isClaimed(i));
        }
        _assertUnclaimed(255);
        _assertUnclaimed(512);
        vm.expectRevert(TimeLockMerkleDropH07.AlreadyClaimed.selector);
        drop.claim(511, _leaf(), _validProof());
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
            abi.encodeCall(TimeLockMerkleDropH07.claim, (7, _leaf(), _validProof()))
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
        drop.claim(index, _leaf(), _validProof());
    }

    function testFuzz_claimBeforeUnlock(uint256 index, uint256 timestamp) public {
        timestamp = bound(timestamp, 0, UNLOCK - 1);
        vm.warp(timestamp);
        vm.expectRevert(TimeLockMerkleDropH07.NotYetUnlocked.selector);
        drop.claim(index, _leaf(), _validProof());
        _assertUnclaimed(index);
    }

    function testFuzz_claimAtOrAfterExpiry(uint256 index, uint256 timestamp) public {
        timestamp = bound(timestamp, EXPIRY, type(uint256).max);
        vm.warp(timestamp);
        vm.expectRevert(TimeLockMerkleDropH07.DropExpired.selector);
        drop.claim(index, _leaf(), _validProof());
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
        _assertRecord(index, alice, _leaf(), uint64(UNLOCK));
    }

    function testFuzz_emptyProofNeverClaimsAndDoesNotConsumeIndex(uint256 index, bytes32 leaf) public {
        vm.warp(UNLOCK);
        assertEq(drop.verifyLeaf(leaf, _emptyProof()), leaf == treeRoot);
        vm.expectRevert(TimeLockMerkleDropH07.InvalidProof.selector);
        drop.claim(index, leaf, _emptyProof());
        vm.expectRevert(TimeLockMerkleDropH07.InvalidProof.selector);
        live.claim(index, leaf, _emptyProof());
        _assertUnclaimed(index);
        assertFalse(live.isClaimed(index));
        _claimAndAssert(index, alice, UNLOCK);
    }

    function testFuzz_publicRootIsNeverAClaim(uint256 index, address caller, uint256 timestamp) public {
        timestamp = bound(timestamp, UNLOCK, EXPIRY - 1);
        vm.warp(timestamp);
        vm.startPrank(caller);
        vm.expectRevert(TimeLockMerkleDropH07.InvalidProof.selector);
        live.claim(index, ROOT, _emptyProof());
        vm.expectRevert(TimeLockMerkleDropH07.InvalidProof.selector);
        drop.claim(index, treeRoot, _emptyProof());
        vm.stopPrank();
        assertFalse(live.isClaimed(index));
        (address claimant, bytes32 leaf, uint64 claimedAt) = live.claimRecord(index);
        assertEq(claimant, address(0));
        assertEq(leaf, bytes32(0));
        assertEq(claimedAt, 0);
        _assertUnclaimed(index);
    }

    function testFuzz_productionTimeGatesPrecedeProofCheck(uint256 index, uint256 timestamp) public {
        vm.warp(timestamp);
        if (timestamp < UNLOCK) {
            vm.expectRevert(TimeLockMerkleDropH07.NotYetUnlocked.selector);
        } else if (timestamp >= EXPIRY) {
            vm.expectRevert(TimeLockMerkleDropH07.DropExpired.selector);
        } else {
            vm.expectRevert(TimeLockMerkleDropH07.InvalidProof.selector);
        }
        live.claim(index, ROOT, _emptyProof());
        assertFalse(live.isClaimed(index));
    }

    function testFuzz_randomWitnessNeverClaimsOnProductionRoot(
        uint256 index,
        bytes32 leaf,
        bytes32[] memory proof
    ) public {
        vm.warp(UNLOCK);
        vm.expectRevert(TimeLockMerkleDropH07.InvalidProof.selector);
        live.claim(index, leaf, proof);
        assertFalse(live.isClaimed(index));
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
        assertEq(live.verifyLeaf(leaf, proof), computed == ROOT);
        assertEq(drop.verifyLeaf(leaf, proof), computed == treeRoot);
    }

    function test_publicRootWithEmptyProofIsRefusedAtBothEndsOfTheWindow() public {
        uint256[2] memory timestamps = [UNLOCK, EXPIRY - 1];
        for (uint256 i; i < timestamps.length; ++i) {
            vm.warp(timestamps[i]);
            vm.recordLogs();
            vm.prank(bob);
            vm.expectRevert(TimeLockMerkleDropH07.InvalidProof.selector);
            live.claim(7, ROOT, _emptyProof());
            vm.prank(bob);
            vm.expectRevert(TimeLockMerkleDropH07.InvalidProof.selector);
            drop.claim(7, treeRoot, _emptyProof());
            assertEq(vm.getRecordedLogs().length, 0);
            assertFalse(live.isClaimed(7));
            _assertUnclaimed(7);
        }
    }

    function test_everyFixtureLeafClaimsWithItsOwnProof() public {
        vm.warp(UNLOCK);
        for (uint256 i; i < leaves.length; ++i) {
            address caller = makeAddr(string.concat("member ", vm.toString(i)));
            assertTrue(drop.verifyLeaf(leaves[i], _proof(i)));
            vm.expectEmit(true, true, true, true, address(drop));
            emit DropClaimed(7, i, caller, leaves[i], uint64(UNLOCK));
            vm.prank(caller);
            drop.claim(i, leaves[i], _proof(i));
            _assertRecord(i, caller, leaves[i], uint64(UNLOCK));
        }
    }

    function test_tamperedWitnessesAreRefused() public {
        vm.warp(UNLOCK);
        bytes32[] memory good = _validProof();

        // A leaf that is not in the tree, with a genuine proof.
        _expectInvalid(keccak256("not a member"), good);
        // A genuine leaf with another leaf's proof.
        _expectInvalid(leaves[0], _proof(2));
        // Siblings in the wrong order.
        bytes32[] memory swapped = new bytes32[](2);
        swapped[0] = good[1];
        swapped[1] = good[0];
        _expectInvalid(leaves[0], swapped);
        // Truncated and extended proofs.
        bytes32[] memory truncated = new bytes32[](1);
        truncated[0] = good[0];
        _expectInvalid(leaves[0], truncated);
        bytes32[] memory extended = new bytes32[](3);
        extended[0] = good[0];
        extended[1] = good[1];
        extended[2] = bytes32(0);
        _expectInvalid(leaves[0], extended);
        // The same witness is not valid for the production root.
        vm.expectRevert(TimeLockMerkleDropH07.InvalidProof.selector);
        live.claim(7, leaves[0], good);

        _assertUnclaimed(7);
        _claimAndAssert(7, alice, UNLOCK);
    }

    function test_twoLeafTreeClaimsWithSingleSiblingProof() public {
        bytes32 a = keccak256("two-leaf tree: a");
        bytes32 b = keccak256("two-leaf tree: b");
        TimeLockMerkleDropH07 small = _deployWithRoot(_hashPair(a, b));
        bytes32[] memory proof = new bytes32[](1);
        proof[0] = b;
        vm.warp(UNLOCK);
        vm.prank(alice);
        small.claim(0, a, proof);
        proof[0] = a;
        vm.prank(bob);
        small.claim(1, b, proof);
        assertTrue(small.isClaimed(0));
        assertTrue(small.isClaimed(1));
    }

    function test_singleLeafTreeIsUnclaimableByDesign() public {
        // A one-leaf tree's only witness is (root, []): the leaf is the public root, so it gates nothing.
        bytes32 only = keccak256("single leaf");
        TimeLockMerkleDropH07 single = _deployWithRoot(only);
        vm.warp(UNLOCK);
        assertTrue(single.verifyLeaf(only, _emptyProof()));
        vm.expectRevert(TimeLockMerkleDropH07.InvalidProof.selector);
        single.claim(0, only, _emptyProof());
        assertFalse(single.isClaimed(0));
    }

    function test_knownLimitation_witnessIsBearerAndInteriorNodesVerify() public {
        // Disclosed in the README: the specified raw-leaf API binds a witness to neither caller nor index
        // and cannot tell a leaf from an interior node. These assertions pin that behaviour so that it is
        // never mistaken for an address-bound allowlist.
        vm.warp(UNLOCK);
        // Copying a member's visible calldata wins the index; the member can still record elsewhere.
        vm.prank(bob);
        drop.claim(0, leaves[0], _proof(0));
        vm.prank(alice);
        vm.expectRevert(TimeLockMerkleDropH07.AlreadyClaimed.selector);
        drop.claim(0, leaves[0], _proof(0));
        vm.prank(alice);
        drop.claim(1, leaves[0], _proof(0));
        _assertRecord(0, bob, leaves[0], uint64(UNLOCK));
        _assertRecord(1, alice, leaves[0], uint64(UNLOCK));
        // An interior node passes as a leaf with the remaining (non-empty) part of the path.
        bytes32[] memory upper = new bytes32[](1);
        upper[0] = node23;
        assertTrue(drop.verifyLeaf(node01, upper));
        vm.prank(bob);
        drop.claim(9, node01, upper);
        _assertRecord(9, bob, node01, uint64(UNLOCK));
    }

    function _expectInvalid(bytes32 leaf, bytes32[] memory proof) private {
        assertFalse(drop.verifyLeaf(leaf, proof));
        vm.expectRevert(TimeLockMerkleDropH07.InvalidProof.selector);
        drop.claim(7, leaf, proof);
    }

    function _claimAndAssert(uint256 index, address caller, uint256 timestamp) private {
        vm.warp(timestamp);
        vm.expectEmit(true, true, true, true, address(drop));
        emit DropClaimed(7, index, caller, _leaf(), uint64(timestamp));
        vm.prank(caller);
        drop.claim(index, _leaf(), _validProof());
        _assertRecord(index, caller, _leaf(), uint64(timestamp));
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
}
