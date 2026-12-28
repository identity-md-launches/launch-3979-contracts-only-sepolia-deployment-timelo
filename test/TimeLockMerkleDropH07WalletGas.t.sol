// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {MerkleDropFixture} from "./helpers/MerkleDropFixture.sol";
import {WalletGas} from "./helpers/WalletGas.sol";
import {TimeLockMerkleDropH07} from "../src/TimeLockMerkleDropH07.sol";

contract SweepPayee {
    uint256 public received;

    event PaymentReceived(address indexed sender, uint256 total);

    receive() external payable {
        received += msg.value;
        // The vault emits NativeSwept before the call. This log also proves the payee ran.
        emit PaymentReceived(msg.sender, received);
    }
}

contract TimeLockMerkleDropH07WalletGasTest is WalletGas, MerkleDropFixture {
    TimeLockMerkleDropH07 private drop;

    function setUp() public {
        drop = new TimeLockMerkleDropH07();
    }

    function test_walletGasFundAndSweepToStorageWritingPayee() public {
        address donor = makeAddr("donor");
        SweepPayee payee = new SweepPayee();
        vm.deal(donor, 1 ether);
        assertSameAtWalletGas(donor, address(drop), 1 ether, "");
        vm.prank(donor);
        (bool funded,) = address(drop).call{value: 1 ether}("");
        assertTrue(funded);

        vm.warp(drop.EXPIRES_AT());
        address owner = drop.owner();
        address payable to = payable(address(payee));
        bytes memory data = abi.encodeCall(drop.sweepAfterExpiry, (to));
        assertSameAtWalletGas(owner, address(drop), data);

        // The helper restores the funded state. Confirm what the reference call delivers.
        assertEq(address(drop).balance, 1 ether);
        vm.prank(owner);
        drop.sweepAfterExpiry(to);
        assertEq(address(drop).balance, 0);
        assertEq(to.balance, 1 ether);
        assertEq(payee.received(), 1 ether);
        assertSameAtWalletGas(owner, address(drop), data);
    }

    function test_walletGasClaimInNewAndPartlyFilledBitmapWord() public {
        address claimant = makeAddr("claimant");
        // Genuine two-level proofs, so the measured gas includes the Merkle hashing of a real claim.
        drop = _deployFixtureDrop();
        vm.warp(drop.UNLOCK_AT());
        bytes memory data = abi.encodeCall(drop.claim, (255, leaves[3], _proof(3)));
        assertSameAtWalletGas(claimant, address(drop), data);
        drop.claim(0, leaves[0], _proof(0));
        assertSameAtWalletGas(claimant, address(drop), data);
        vm.prank(claimant);
        drop.claim(255, leaves[3], _proof(3));
        assertTrue(drop.isClaimed(0));
        assertTrue(drop.isClaimed(255));
    }
}
