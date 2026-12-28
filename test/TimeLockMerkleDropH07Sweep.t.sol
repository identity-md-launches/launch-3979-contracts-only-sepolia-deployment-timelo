// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {TimeLockMerkleDropH07} from "../src/TimeLockMerkleDropH07.sol";
import {MerkleDropFixture} from "./helpers/MerkleDropFixture.sol";

contract RejectingETHReceiver {
    receive() external payable {
        revert("recipient refuses ETH");
    }
}

contract StorageWritingETHReceiver {
    uint256 public received;

    receive() external payable {
        received += msg.value;
    }
}

/// @dev Test-only code placed at the fixed owner to exercise an authorized reentrant callback.
contract ReentrantSweepOwner {
    TimeLockMerkleDropH07 private immutable _drop;
    bool public nestedSuccess;
    bytes4 public nestedError;
    uint256 public callbacks;

    constructor(TimeLockMerkleDropH07 drop_) {
        _drop = drop_;
    }

    receive() external payable {
        ++callbacks;
        (bool success, bytes memory result) = address(_drop)
            .call(abi.encodeCall(TimeLockMerkleDropH07.sweepAfterExpiry, (payable(address(this)))));
        nestedSuccess = success;
        if (result.length >= 4) nestedError = bytes4(result);
    }
}

contract TimeLockMerkleDropH07SweepTest is MerkleDropFixture {
    uint256 private constant UNLOCK = 1798675200;
    uint256 private constant EXPIRY = 1798761600;
    address private constant OWNER = 0x293a101C65A367263141E0F354f1c6fCD190CEf3;

    TimeLockMerkleDropH07 private drop;
    address payable private recipient;
    address private donor;

    event NativeSwept(address indexed to, uint256 amount);

    function setUp() public {
        drop = new TimeLockMerkleDropH07();
        recipient = payable(makeAddr("native ETH recipient"));
        donor = makeAddr("optional donor");
    }

    function test_receiveAcceptsETHBeforeDuringAndAfterWindow() public {
        _donate(1 ether, UNLOCK - 1);
        _donate(2 ether, UNLOCK);
        _donate(3 ether, EXPIRY);
        assertEq(address(drop).balance, 6 ether);
    }

    function test_ownerCannotSweepAtAnyBoundaryBeforeExpiry() public {
        vm.deal(address(drop), 1 ether);
        uint256[4] memory timestamps = [uint256(0), UNLOCK - 1, UNLOCK, EXPIRY - 1];
        for (uint256 i; i < timestamps.length; ++i) {
            vm.warp(timestamps[i]);
            vm.prank(OWNER);
            vm.expectRevert(TimeLockMerkleDropH07.NotYetExpired.selector);
            drop.sweepAfterExpiry(recipient);
            assertEq(address(drop).balance, 1 ether);
            assertEq(recipient.balance, 0);
        }
    }

    function test_sweepExactlyAtExpiryTransfersEntireBalanceAndEmitsEvent() public {
        _donate(3 ether, UNLOCK);
        vm.warp(EXPIRY);
        vm.expectEmit(true, false, false, true, address(drop));
        emit NativeSwept(recipient, 3 ether);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(recipient);
        assertEq(address(drop).balance, 0);
        assertEq(recipient.balance, 3 ether);
        assertEq(drop.totalSupply(), 0);
    }

    function test_sweepLaterThanExpiryAndNewDonationsCanBeSweptAgain() public {
        _donate(2 ether, EXPIRY + 1);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(recipient);
        _donate(3 ether, EXPIRY + 1 days);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(recipient);
        assertEq(recipient.balance, 5 ether);
        assertEq(address(drop).balance, 0);
    }

    function test_deployerAndNonOwnerCannotSweep() public {
        vm.deal(address(drop), 1 ether);
        vm.warp(EXPIRY);
        vm.expectRevert(abi.encodeWithSelector(TimeLockMerkleDropH07.Unauthorized.selector, address(this)));
        drop.sweepAfterExpiry(recipient);
        vm.prank(donor);
        vm.expectRevert(abi.encodeWithSelector(TimeLockMerkleDropH07.Unauthorized.selector, donor));
        drop.sweepAfterExpiry(recipient);
        assertEq(address(drop).balance, 1 ether);
        assertEq(recipient.balance, 0);
    }

    function test_sweepRejectsZeroAndSelfRecipients() public {
        vm.deal(address(drop), 1 ether);
        vm.warp(EXPIRY);
        vm.startPrank(OWNER);
        vm.expectRevert(TimeLockMerkleDropH07.InvalidRecipient.selector);
        drop.sweepAfterExpiry(payable(address(0)));
        vm.expectRevert(TimeLockMerkleDropH07.InvalidRecipient.selector);
        drop.sweepAfterExpiry(payable(address(drop)));
        vm.stopPrank();
        assertEq(address(drop).balance, 1 ether);
    }

    function test_zeroBalanceSweepIsAnObservableNoOp() public {
        RejectingETHReceiver rejecting = new RejectingETHReceiver();
        vm.warp(EXPIRY);
        vm.expectEmit(true, false, false, true, address(drop));
        emit NativeSwept(address(rejecting), 0);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(payable(address(rejecting)));
        assertEq(address(drop).balance, 0);
        assertEq(address(rejecting).balance, 0);
    }

    function test_failedTransferRetainsFundsAndGuardAllowsRetry() public {
        RejectingETHReceiver rejecting = new RejectingETHReceiver();
        vm.deal(address(drop), 4 ether);
        vm.warp(EXPIRY);
        vm.prank(OWNER);
        vm.expectRevert(TimeLockMerkleDropH07.NativeTransferFailed.selector);
        drop.sweepAfterExpiry(payable(address(rejecting)));
        // recordLogs includes attempted logs from reverted calls; check the revert and value rollback.
        assertEq(address(drop).balance, 4 ether);
        assertEq(address(rejecting).balance, 0);

        vm.prank(OWNER);
        drop.sweepAfterExpiry(recipient);
        assertEq(recipient.balance, 4 ether);
        assertEq(address(drop).balance, 0);
    }

    function test_sweepSupportsRecipientThatNeedsMoreThanTransferStipend() public {
        StorageWritingETHReceiver receiver = new StorageWritingETHReceiver();
        vm.deal(address(drop), 2 ether);
        vm.warp(EXPIRY);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(payable(address(receiver)));
        assertEq(receiver.received(), 2 ether);
        assertEq(address(receiver).balance, 2 ether);
        assertEq(address(drop).balance, 0);
    }

    function test_authorizedReentrantSweepHitsGuardAndOuterSweepSucceeds() public {
        ReentrantSweepOwner implementation = new ReentrantSweepOwner(drop);
        vm.etch(OWNER, address(implementation).code);
        vm.deal(OWNER, 0);
        vm.deal(address(drop), 5 ether);
        vm.warp(EXPIRY);

        vm.prank(OWNER);
        drop.sweepAfterExpiry(payable(OWNER));
        ReentrantSweepOwner callback = ReentrantSweepOwner(payable(OWNER));
        assertEq(callback.callbacks(), 1);
        assertFalse(callback.nestedSuccess());
        assertEq(callback.nestedError(), ReentrancyGuard.ReentrancyGuardReentrantCall.selector);
        assertEq(OWNER.balance, 5 ether);
        assertEq(address(drop).balance, 0);

        // A subsequent separate call proves that the guard was reset after the successful sweep.
        vm.deal(address(drop), 1 ether);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(recipient);
        assertEq(recipient.balance, 1 ether);
    }

    function test_sweepPreservesHistoricalClaimsAndCannotReopenWindow() public {
        // A recorded claim needs a real witness, so this test uses the fixture-root build.
        TimeLockMerkleDropH07 claimable = _deployFixtureDrop();
        vm.warp(UNLOCK);
        vm.prank(donor);
        claimable.claim(7, _leaf(), _validProof());
        vm.deal(address(claimable), 1 ether);
        vm.warp(EXPIRY);
        vm.prank(OWNER);
        claimable.sweepAfterExpiry(recipient);
        assertEq(recipient.balance, 1 ether);
        assertEq(address(claimable).balance, 0);

        assertFalse(claimable.isWindowOpen());
        assertTrue(claimable.isClaimed(7));
        (address claimant, bytes32 leaf, uint64 claimedAt) = claimable.claimRecord(7);
        assertEq(claimant, donor);
        assertEq(leaf, _leaf());
        assertEq(claimedAt, UNLOCK);
        vm.expectRevert(TimeLockMerkleDropH07.DropExpired.selector);
        claimable.claim(8, _leaf(), _validProof());
    }

    function testFuzz_ownerCannotSweepBeforeExpiry(uint256 timestamp, uint96 amount) public {
        timestamp = bound(timestamp, 0, EXPIRY - 1);
        vm.warp(timestamp);
        vm.deal(address(drop), amount);
        vm.prank(OWNER);
        vm.expectRevert(TimeLockMerkleDropH07.NotYetExpired.selector);
        drop.sweepAfterExpiry(recipient);
        assertEq(address(drop).balance, amount);
        assertEq(recipient.balance, 0);
    }

    function testFuzz_onlyOwnerCanSweepAfterExpiry(address caller, uint256 timestamp, uint96 amount) public {
        vm.assume(caller != OWNER);
        timestamp = bound(timestamp, EXPIRY, type(uint256).max);
        vm.warp(timestamp);
        vm.deal(address(drop), amount);
        vm.prank(caller);
        vm.expectRevert(abi.encodeWithSelector(TimeLockMerkleDropH07.Unauthorized.selector, caller));
        drop.sweepAfterExpiry(recipient);
        assertEq(address(drop).balance, amount);
        assertEq(recipient.balance, 0);
    }

    function testFuzz_sweepConservesNativeETH(uint96 amount, uint96 existingBalance, uint256 timestamp)
        public
    {
        timestamp = bound(timestamp, EXPIRY, type(uint256).max);
        vm.warp(timestamp);
        vm.deal(address(drop), amount);
        vm.deal(recipient, existingBalance);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(recipient);
        assertEq(address(drop).balance, 0);
        assertEq(recipient.balance, uint256(existingBalance) + amount);
        assertEq(drop.totalSupply(), 0);
    }

    function _donate(uint256 amount, uint256 timestamp) private {
        vm.warp(timestamp);
        vm.deal(donor, amount);
        vm.prank(donor);
        (bool success,) = address(drop).call{value: amount}("");
        assertTrue(success);
    }
}
