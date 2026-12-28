// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {MerkleProof} from "@openzeppelin/contracts/utils/cryptography/MerkleProof.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

/// @title Hour 07 — Night Parade: Scythe Stride 5 Wakes Every Mushroom Daemon
/// @notice Non-token claim recorder for the cee.wtf Secret Santa (#simsanta) drop.
/// @dev The specified raw-leaf interface does not bind a leaf to an index or caller.
///      A claim needs a non-empty proof, so the public root is never accepted as a claimable leaf.
///      Ownership is fixed to the launch owner; deployment needs no arguments or external calls.
contract TimeLockMerkleDropH07 is ReentrancyGuard {
    uint8 public constant DROP_HOUR = 7;
    uint256 public constant UNLOCK_AT = 1798675200;
    uint256 public constant EXPIRES_AT = 1798761600;
    bytes32 public constant MERKLE_ROOT = 0x061ddb10b7a1203c5c58bf64c42ab1159e1bcb2a8964c4ed40f7a50105d4ace9;

    // Explicit launch owner: neither the deploying factory nor tx.origin has authority.
    address private constant _OWNER = 0x293a101C65A367263141E0F354f1c6fCD190CEf3;

    struct ClaimRecord {
        address claimant;
        uint64 claimedAt;
        bytes32 leaf;
    }

    mapping(uint256 indexWord => uint256 bits) private _claimedBitmap;
    mapping(uint256 index => ClaimRecord record) private _claimRecords;

    error NotYetUnlocked();
    error DropExpired();
    error AlreadyClaimed();
    error InvalidProof();
    error Unauthorized(address caller);
    error NotYetExpired();
    error InvalidRecipient();
    error NativeTransferFailed();

    event DropClaimed(
        uint8 indexed dropHour,
        uint256 indexed index,
        address indexed claimant,
        bytes32 leaf,
        uint64 claimedAt
    );
    event NativeSwept(address indexed to, uint256 amount);

    modifier onlyOwner() {
        if (msg.sender != _OWNER) revert Unauthorized(msg.sender);
        _;
    }

    /// @dev Intentionally independent of time, chain state, caller, and external contracts.
    constructor() {}

    /// @notice Accepts optional native ETH. Claims neither require nor distribute ETH.
    receive() external payable {}

    function symbol() external pure returns (string memory) {
        return "TLMD07";
    }

    function totalSupply() external pure returns (uint256) {
        return 0;
    }

    /// @notice The fixed owner can only sweep native ETH after expiry.
    function owner() public pure returns (address) {
        return _OWNER;
    }

    function isWindowOpen() public view returns (bool) {
        return block.timestamp >= UNLOCK_AT && block.timestamp < EXPIRES_AT;
    }

    function isClaimed(uint256 index) public view returns (bool) {
        return (_claimedBitmap[index >> 8] & (uint256(1) << (index & 255))) != 0;
    }

    /// @notice Returns zeros for an index that has never been claimed.
    function claimRecord(uint256 index)
        external
        view
        returns (address claimant, bytes32 leaf, uint64 claimedAt)
    {
        ClaimRecord storage record = _claimRecords[index];
        return (record.claimant, record.leaf, record.claimedAt);
    }

    /// @notice Verifies sorted-pair Merkle membership independently of time or claim status.
    /// @dev Pure membership as specified: `verifyLeaf(MERKLE_ROOT, [])` is true, yet `claim` refuses it.
    function verifyLeaf(bytes32 leaf, bytes32[] calldata proof) external pure returns (bool) {
        return MerkleProof.verify(proof, MERKLE_ROOT, leaf);
    }

    /// @notice Records the first successful caller for an index during the fixed claim window.
    /// @dev Revert precedence is time, duplicate index, then proof. No payout or external call occurs.
    ///      An empty proof only verifies `leaf == MERKLE_ROOT`, a public constant that proves no membership,
    ///      so it is refused with InvalidProof. The published tree must therefore have at least two leaves.
    function claim(uint256 index, bytes32 leaf, bytes32[] calldata proof) external {
        if (block.timestamp < UNLOCK_AT) revert NotYetUnlocked();
        if (block.timestamp >= EXPIRES_AT) revert DropExpired();
        if (isClaimed(index)) revert AlreadyClaimed();
        if (proof.length == 0 || !MerkleProof.verify(proof, MERKLE_ROOT, leaf)) revert InvalidProof();

        _claimedBitmap[index >> 8] |= uint256(1) << (index & 255);
        // The successful time checks bound this value below EXPIRES_AT, well within uint64.
        uint64 claimedAt = uint64(block.timestamp);
        _claimRecords[index] = ClaimRecord({claimant: msg.sender, claimedAt: claimedAt, leaf: leaf});

        emit DropClaimed(DROP_HOUR, index, msg.sender, leaf, claimedAt);
    }

    /// @notice Sends all optional native ETH to the owner's chosen recipient after expiry.
    /// @dev No owner changes, partial withdrawals, token recovery, fees, or claim administration exist.
    function sweepAfterExpiry(address payable to) external nonReentrant onlyOwner {
        if (block.timestamp < EXPIRES_AT) revert NotYetExpired();
        if (to == address(0) || to == address(this)) revert InvalidRecipient();

        uint256 amount = address(this).balance;
        emit NativeSwept(to, amount);
        if (amount != 0) {
            (bool success,) = to.call{value: amount}("");
            if (!success) revert NativeTransferFailed();
        }
    }
}
