// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {TimeLockMerkleDropH07} from "../src/TimeLockMerkleDropH07.sol";

contract DropDeploymentFactory {
    function deploy(bytes32 salt) external returns (TimeLockMerkleDropH07) {
        // Raw CREATE2 also exercises deployment when Forge enables dynamic test linking.
        bytes memory code = type(TimeLockMerkleDropH07).creationCode;
        address deployed;
        assembly ("memory-safe") {
            deployed := create2(0, add(code, 32), mload(code), salt)
        }
        require(deployed != address(0) && deployed.code.length != 0, "deployment failed");
        return TimeLockMerkleDropH07(payable(deployed));
    }
}

contract TimeLockMerkleDropH07DeploymentTest is Test {
    address private constant OWNER = 0x293a101C65A367263141E0F354f1c6fCD190CEf3;
    uint256 private constant UNLOCK = 1798675200;
    uint256 private constant EXPIRY = 1798761600;

    function test_zeroArgumentFactoryDeploymentAtEveryTimeBoundary() public {
        vm.chainId(11155111);
        DropDeploymentFactory factory = new DropDeploymentFactory();
        address broadcaster = makeAddr("deployment broadcaster");
        uint256[6] memory timestamps = [uint256(0), UNLOCK - 1, UNLOCK, EXPIRY - 1, EXPIRY, type(uint256).max];

        for (uint256 i; i < timestamps.length; ++i) {
            vm.warp(timestamps[i]);
            bytes32 salt = bytes32(i);
            address predicted = address(
                uint160(
                    uint256(
                        keccak256(
                            abi.encodePacked(
                                bytes1(0xff),
                                address(factory),
                                salt,
                                keccak256(type(TimeLockMerkleDropH07).creationCode)
                            )
                        )
                    )
                )
            );
            vm.prank(broadcaster, broadcaster);
            TimeLockMerkleDropH07 drop = factory.deploy(salt);
            assertEq(address(drop), predicted);
            assertGt(address(drop).code.length, 0);
            assertEq(drop.owner(), OWNER);
            assertTrue(drop.owner() != address(factory));
            assertTrue(drop.owner() != broadcaster);
            assertEq(drop.isWindowOpen(), timestamps[i] >= UNLOCK && timestamps[i] < EXPIRY);
        }
    }

    function test_runtimeAndInitCodeWithinDeploymentLimitsAndNoEscapeOpcodes() public {
        TimeLockMerkleDropH07 drop = new TimeLockMerkleDropH07();
        bytes memory code = address(drop).code;
        assertLe(type(TimeLockMerkleDropH07).creationCode.length, 49_152);
        assertLe(code.length, 24_576);
        assertGt(code.length, 0);

        // The pinned deployment floor's reachability scan; PUSH data is never an opcode.
        bool reachable = true;
        for (uint256 i; i < code.length; ++i) {
            uint8 op = uint8(code[i]);
            if (op == 0x5b) reachable = true;
            if (op >= 0x60 && op <= 0x7f) {
                i += op - 0x5f;
                continue;
            }
            if (reachable) assertTrue(op != 0xf4 && op != 0xf2 && op != 0xff);
            if (op == 0x00 || op == 0x56 || op == 0xf3 || op == 0xfd || op == 0xfe || op == 0xff) {
                reachable = false;
            }
        }
    }

    function testFuzz_constructorNeverRevertsOnTimestamp(uint256 timestamp) public {
        vm.warp(timestamp);
        TimeLockMerkleDropH07 drop = new TimeLockMerkleDropH07();
        assertEq(drop.owner(), OWNER);
        assertEq(drop.UNLOCK_AT(), UNLOCK);
        assertEq(drop.EXPIRES_AT(), EXPIRY);
        assertEq(drop.totalSupply(), 0);
        assertEq(drop.isWindowOpen(), timestamp >= UNLOCK && timestamp < EXPIRY);
    }
}
