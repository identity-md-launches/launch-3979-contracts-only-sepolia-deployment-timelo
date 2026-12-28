// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {TimeLockMerkleDropH07} from "../../src/TimeLockMerkleDropH07.sol";

/// @dev Test-only. The publisher's tree behind the production root was not supplied, and the public root
///      with an empty proof is no longer a claim, so no accepted claim input for the production root
///      exists here. Success paths therefore run on the production creation code with only the 32-byte
///      MERKLE_ROOT constant replaced by the root of the four-leaf tree built below. Nothing is mocked
///      and no storage is edited; `_assertOnlyRootDiffers` proves the runtime code is otherwise identical.
///      The fixture leaves are opaque digests, exactly as the contract treats every leaf.
abstract contract MerkleDropFixture is Test {
    bytes32 internal constant ROOT = 0x061ddb10b7a1203c5c58bf64c42ab1159e1bcb2a8964c4ed40f7a50105d4ace9;

    bytes32[4] internal leaves;
    bytes32 internal node01;
    bytes32 internal node23;
    bytes32 internal treeRoot;

    function _buildTree() internal {
        for (uint256 i; i < leaves.length; ++i) {
            leaves[i] = keccak256(abi.encode("TLMD07 fixture leaf", i));
        }
        node01 = _hashPair(leaves[0], leaves[1]);
        node23 = _hashPair(leaves[2], leaves[3]);
        treeRoot = _hashPair(node01, node23);
    }

    /// @dev Production bytecode whose root is the fixture tree's root.
    function _deployFixtureDrop() internal returns (TimeLockMerkleDropH07) {
        if (treeRoot == bytes32(0)) _buildTree();
        return _deployWithRoot(treeRoot);
    }

    function _deployWithRoot(bytes32 newRoot) internal returns (TimeLockMerkleDropH07 patched) {
        bytes memory code = type(TimeLockMerkleDropH07).creationCode;
        assertGt(_replaceWord(code, ROOT, newRoot), 0, "root constant not found in creation code");
        address deployed;
        assembly ("memory-safe") {
            deployed := create(0, add(code, 32), mload(code))
        }
        assertTrue(deployed != address(0) && deployed.code.length != 0, "patched deployment failed");
        patched = TimeLockMerkleDropH07(payable(deployed));
        assertEq(patched.MERKLE_ROOT(), newRoot);
    }

    function _assertOnlyRootDiffers(TimeLockMerkleDropH07 patched, TimeLockMerkleDropH07 production)
        internal
        view
    {
        bytes memory code = address(patched).code;
        assertTrue(keccak256(code) != keccak256(address(production).code));
        assertGt(_replaceWord(code, patched.MERKLE_ROOT(), production.MERKLE_ROOT()), 0);
        assertEq(keccak256(code), keccak256(address(production).code));
    }

    function _leaf() internal view returns (bytes32) {
        return leaves[0];
    }

    function _validProof() internal view returns (bytes32[] memory) {
        return _proof(0);
    }

    function _proof(uint256 leafIndex) internal view returns (bytes32[] memory proof) {
        proof = new bytes32[](2);
        proof[0] = leaves[leafIndex ^ 1];
        proof[1] = leafIndex < 2 ? node23 : node01;
    }

    function _emptyProof() internal pure returns (bytes32[] memory) {
        return new bytes32[](0);
    }

    function _hashPair(bytes32 a, bytes32 b) internal pure returns (bytes32) {
        return a < b ? keccak256(abi.encode(a, b)) : keccak256(abi.encode(b, a));
    }

    function _replaceWord(bytes memory data, bytes32 from, bytes32 to) internal pure returns (uint256 count) {
        if (data.length < 32) return 0;
        uint256 last = data.length - 32;
        for (uint256 i; i <= last; ++i) {
            bytes32 word;
            assembly ("memory-safe") {
                word := mload(add(add(data, 32), i))
            }
            if (word == from) {
                assembly ("memory-safe") {
                    mstore(add(add(data, 32), i), to)
                }
                ++count;
                i += 31;
            }
        }
    }
}
