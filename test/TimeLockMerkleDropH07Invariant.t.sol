// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {CommonBase} from "forge-std/Base.sol";
import {StdUtils} from "forge-std/StdUtils.sol";
import {Test} from "forge-std/Test.sol";
import {TimeLockMerkleDropH07 as Drop} from "../src/TimeLockMerkleDropH07.sol";

uint256 constant UNLOCK = 1798675200;
uint256 constant EXPIRY = 1798761600;
address constant OWNER = 0x293a101C65A367263141E0F354f1c6fCD190CEf3;
bytes32 constant ROOT = 0x061ddb10b7a1203c5c58bf64c42ab1159e1bcb2a8964c4ed40f7a50105d4ace9;

contract DropHandler is CommonBase, StdUtils {
    struct FirstClaim {
        address claimant;
        uint256 timestamp;
    }

    Drop private immutable drop;
    address[3] private actors;
    uint256[8] private indices;

    mapping(uint256 => FirstClaim) public firstClaim;
    mapping(address => uint256) public expectedBalance;
    uint256 public donated;
    uint256 public swept;
    bool public unexpectedOutcome;

    constructor(Drop drop_, address[3] memory actors_, uint256[8] memory indices_) {
        drop = drop_;
        actors = actors_;
        indices = indices_;
        for (uint256 i; i < actors.length; ++i) {
            expectedBalance[actors[i]] = actors[i].balance;
        }
    }

    // Move only forward, stopping at both ends of the window even for large jumps.
    function advanceTime(uint256 seed) external {
        uint256 current = vm.getBlockTimestamp();
        uint256 next = current + _bound(seed, 1 hours, 12 hours);
        if (current < UNLOCK) next = UNLOCK;
        else if (current < EXPIRY - 1 && next >= EXPIRY) next = EXPIRY - 1;
        else if (current == EXPIRY - 1) next = EXPIRY;
        vm.warp(next);
    }

    function donate(uint8 actorSeed, uint256 amount) external {
        address donor = actors[actorSeed % actors.length];
        amount = _bound(amount, 0, expectedBalance[donor]);
        if (_call(donor, amount, "", "")) {
            donated += amount;
            expectedBalance[donor] -= amount;
        }
    }

    function claim(uint8 actorSeed, uint8 indexSeed, bool invalidProof) external {
        address claimant = actors[actorSeed % actors.length];
        uint256 index = indices[indexSeed % indices.length];
        // ROOT with no siblings verifies directly. One zero sibling changes the result.
        bytes32[] memory proof = new bytes32[](invalidProof ? 1 : 0);
        uint256 timestamp = vm.getBlockTimestamp();
        bytes memory expectedError;
        if (timestamp < UNLOCK) {
            expectedError = abi.encodeWithSelector(Drop.NotYetUnlocked.selector);
        } else if (timestamp >= EXPIRY) {
            expectedError = abi.encodeWithSelector(Drop.DropExpired.selector);
        } else if (firstClaim[index].claimant != address(0)) {
            expectedError = abi.encodeWithSelector(Drop.AlreadyClaimed.selector);
        } else if (invalidProof) {
            expectedError = abi.encodeWithSelector(Drop.InvalidProof.selector);
        }

        if (_call(claimant, 0, abi.encodeCall(drop.claim, (index, ROOT, proof)), expectedError)) {
            firstClaim[index] = FirstClaim(claimant, timestamp);
        }
    }

    function sweep(bool asOwner, uint8 actorSeed, uint8 recipientSeed) external {
        address caller = asOwner ? OWNER : actors[actorSeed % actors.length];
        uint256 choice = recipientSeed % (actors.length + 1);
        // This handler has no receive function and rejects any attempted payment.
        address payable to = payable(choice == actors.length ? address(this) : actors[choice]);
        uint256 amount = donated - swept;
        bytes memory expectedError;
        if (!asOwner) {
            expectedError = abi.encodeWithSelector(Drop.Unauthorized.selector, caller);
        } else if (vm.getBlockTimestamp() < EXPIRY) {
            expectedError = abi.encodeWithSelector(Drop.NotYetExpired.selector);
        } else if (to == address(this) && amount != 0) {
            expectedError = abi.encodeWithSelector(Drop.NativeTransferFailed.selector);
        }

        if (_call(caller, 0, abi.encodeCall(drop.sweepAfterExpiry, (to)), expectedError)) {
            swept += amount;
            expectedBalance[to] += amount;
        }
    }

    // A reverting handler can be discarded by Forge. Persist any mismatch, including
    // a revert when success was required, for the invariant to observe.
    function _call(address caller, uint256 value, bytes memory data, bytes memory expectedError)
        private
        returns (bool)
    {
        vm.prank(caller);
        (bool ok, bytes memory result) = address(drop).call{value: value}(data);
        if (ok != (expectedError.length == 0) || keccak256(result) != keccak256(expectedError)) {
            unexpectedOutcome = true;
            return false;
        }
        return ok;
    }
}

/// forge-config: default.invariant.runs = 256
/// forge-config: default.invariant.depth = 64
contract TimeLockMerkleDropH07InvariantTest is Test {
    Drop private drop;
    DropHandler private handler;
    address[3] private actors;
    // Reuse a small set to exercise collisions within and across bitmap words.
    uint256[8] private indices = [uint256(0), 1, 254, 255, 256, 257, 511, type(uint256).max];

    function setUp() public {
        vm.warp(UNLOCK - 1);
        drop = new Drop();
        actors = [makeAddr("alice"), makeAddr("bob"), makeAddr("carol")];
        for (uint256 i; i < actors.length; ++i) {
            vm.deal(actors[i], 10 ether);
        }
        handler = new DropHandler(drop, actors, indices);
        targetContract(address(handler));
    }

    function invariant_callsRespectWindowProofAndOwnerGates() public view {
        assertFalse(handler.unexpectedOutcome(), "unexpected success or revert data");
        uint256 timestamp = vm.getBlockTimestamp();
        assertEq(drop.isWindowOpen(), timestamp >= UNLOCK && timestamp < EXPIRY);
        assertEq(drop.owner(), OWNER);
        assertEq(drop.totalSupply(), 0);
    }

    function invariant_onlyAuthorizedSweepsMoveDonations() public view {
        assertEq(address(drop).balance + handler.swept(), handler.donated());
        if (vm.getBlockTimestamp() < EXPIRY) assertEq(handler.swept(), 0);
        for (uint256 i; i < actors.length; ++i) {
            assertEq(actors[i].balance, handler.expectedBalance(actors[i]));
        }
    }

    function invariant_bitmapAndRecordsMatchFirstSuccessfulClaims() public view {
        for (uint256 i; i < indices.length; ++i) {
            uint256 index = indices[i];
            (address first, uint256 expectedTime) = handler.firstClaim(index);
            (address claimant, bytes32 leaf, uint64 claimedAt) = drop.claimRecord(index);
            bool claimed = first != address(0);
            assertEq(drop.isClaimed(index), claimed);
            assertEq(claimant, first);
            assertEq(leaf, claimed ? ROOT : bytes32(0));
            assertEq(claimedAt, expectedTime);
        }
    }

    // Every sequence must leave the owner able to recover all remaining ETH,
    // including after a failed transfer or a prior successful sweep.
    function afterInvariant() public {
        if (vm.getBlockTimestamp() < EXPIRY) vm.warp(EXPIRY);
        handler.sweep(true, 0, 0);
        assertEq(address(drop).balance, 0);
        invariant_callsRespectWindowProofAndOwnerGates();
        invariant_onlyAuthorizedSweepsMoveDonations();
        invariant_bitmapAndRecordsMatchFirstSuccessfulClaims();
    }
}
