# TimeLockMerkleDropH07

Hour 07 of 24 in the cee.wtf Secret Santa (#simsanta) hourly Time-Lock Merkle Drop:
**“Hour 07 — Night Parade: Scythe Stride 5 Wakes Every Mushroom Daemon.”**

A single standalone Solidity contract records claims during a fixed 24-hour window.
It is a non-token vault: `symbol()` is `TLMD07`, `totalSupply()` is always zero,
and claims do not mint, transfer, or promise any asset. There is no protocol token,
fee, pause, proxy, upgrade, initialization step, or mutable configuration.

## Deployment parameters

| Parameter | Value |
| --- | --- |
| Network | Sepolia, chain ID `11155111` |
| Application | `src/TimeLockMerkleDropH07.sol:TimeLockMerkleDropH07` |
| Constructor arguments | None |
| Deployment value | `0` ETH; constructor is nonpayable |
| Fixed owner | `0x293a101C65A367263141E0F354f1c6fCD190CEf3` |
| `DROP_HOUR` | `7` |
| `UNLOCK_AT` | `1798675200` — 2026-12-31 00:00:00 UTC, inclusive |
| `EXPIRES_AT` | `1798761600` — 2027-01-01 00:00:00 UTC, exclusive for claims |
| Window length | `86400` seconds |
| `MERKLE_ROOT` | `0x061ddb10b7a1203c5c58bf64c42ab1159e1bcb2a8964c4ed40f7a50105d4ace9` |
| Compiler | Solidity `0.8.24`, pinned in `foundry.toml` |
| Build settings | Shanghai EVM, optimizer enabled with 200 runs, `bytecode_hash = "none"` |

The requested Solidity version takes precedence over the background reference's
generic 0.8.26 recommendation. All imports are vendored ordinary files under `lib/`.
The contract needs no external contract, linked library address, network request,
or preexisting on-chain state. Its constructor never checks the timestamp; it can
be deployed before, during, or after the claim window. Deploying late does not
extend the window. There is no on-chain chain-ID restriction; Sepolia is the
deployment target the launch service must select.

The fixed owner is the address supplied in the assignment. It is embedded in the
bytecode because the constructor must have zero arguments. Neither the factory
nor the broadcaster becomes owner. Ownership cannot be transferred or renounced.

This repository is the build and deployment handoff. The launch service creates
the manifest, deploys the one application, and publishes its confirmed address.
No transaction has been broadcast and no deployment address is asserted here.
Test helpers under `test/` are not applications to deploy.

## Claims and views

`claim(uint256 index, bytes32 leaf, bytes32[] proof)` is nonpayable and checks:

1. Before `UNLOCK_AT`: `NotYetUnlocked()`.
2. At or after `EXPIRES_AT`: `DropExpired()`.
3. Already claimed index: `AlreadyClaimed()`.
4. Empty `proof`, or failed `MerkleProof.verify(proof, MERKLE_ROOT, leaf)`: `InvalidProof()`.

The empty-proof rule is the one place `claim` is stricter than a bare `MerkleProof.verify`.
With no siblings, verification only compares `leaf` with `MERKLE_ROOT`, and the root is a
public constant: without the rule any address could claim any index with
`claim(index, MERKLE_ROOT, [])` and no knowledge of the tree.

On success, it sets one bit in a bitmap containing 256 indices per word, stores
the caller, the supplied leaf, and `uint64(block.timestamp)`, and emits:

```solidity
event DropClaimed(
    uint8 indexed dropHour,
    uint256 indexed index,
    address indexed claimant,
    bytes32 leaf,
    uint64 claimedAt
);
```

The entire `uint256` index range is supported. A failed claim leaves no record
or event. Claims make no external calls. The successful time checks ensure the
timestamp fits into `uint64`. Records remain readable after expiry and sweeps.

| View | Result |
| --- | --- |
| `symbol()` | `"TLMD07"` |
| `totalSupply()` | `0` |
| `owner()` | Fixed launch owner |
| `isWindowOpen()` | `UNLOCK_AT <= block.timestamp < EXPIRES_AT` |
| `isClaimed(index)` | Whether that index's bitmap bit is set |
| `claimRecord(index)` | `(address claimant, bytes32 leaf, uint64 claimedAt)`; all zero before a claim |
| `verifyLeaf(leaf, proof)` | OpenZeppelin sorted-pair Merkle verification, independent of time and claim status. Pure membership as specified: `verifyLeaf(MERKLE_ROOT, [])` is `true` although `claim` refuses that pair |

### Raw-leaf semantics and assumptions

**This API does not authenticate identity or an index-to-leaf association.**
It accepts a caller-supplied digest and verifies it directly, exactly as specified.
It does not derive the leaf from `index` or `msg.sender` and cannot tell a leaf from
an interior node of the tree. A witness (`leaf` plus its proof) is a bearer value:

- A claim always needs a non-empty proof. The public root on its own is refused, so a
  caller needs at least one genuine node of the publisher's tree and its sibling path.
- Once a witness is visible (mempool, mined calldata, a published proof file), anyone
  can submit it. A copied transaction that lands first is recorded as claimant of that
  index, and the original sender gets `AlreadyClaimed()` there.
- A valid witness can be reused at any other unclaimed index, by any caller. A member
  whose index was taken can therefore still record the leaf at a free index, and an
  observer can occupy indices other members meant to use.
- Every hash on a member's path, and every sibling in a proof, verifies as a `leaf`
  with the remaining shorter proof.
- A relayer is recorded as claimant, not the person on whose behalf it submits.

Off-chain consumers must not treat a record alone as proof that the claimant was
an intended recipient: check the recorded `leaf` against the publisher's leaf list
and apply the campaign's own rule for who a leaf belongs to. Claims move no ETH and
no token, so what is at stake is the meaning of the record, not funds.

**Open decision for the requester.** Binding a claim to its index and caller on chain
(for example requiring `leaf == keccak256(bytes.concat(keccak256(abi.encode(index, msg.sender))))`)
closes all four cases above, but it is only correct if the tree behind `MERKLE_ROOT`
was built from leaves of exactly that shape. The leaf encoding was not part of the
brief, and a wrong guess would make every genuine claim revert in a contract that
cannot be repaired. The raw-leaf interface is therefore kept as specified. If the
publisher's encoding includes the index and the claimant address, that rule should be
added before deployment; after deployment nothing can change it.

**The tree must have at least two leaves.** A one-leaf tree has the root as its only
leaf and the empty proof as its only witness, which `claim` refuses. If the published
tree for this hour is a single leaf, no claim can ever succeed and the root or the
rule must change before deployment.

No tree, leaf list or proof for the fixed root was supplied, so no accepted claim
input for the production root exists in this repository. Tests split accordingly:

- On the unmodified contract: constants, time gates, the refusal of the public root
  and of every empty proof, and fuzzed random witnesses.
- Successful claims, duplicates, bitmap behaviour and tampered witnesses run on the
  production creation code with only the 32-byte `MERKLE_ROOT` constant replaced by the
  root of a four-leaf fixture tree (`test/helpers/MerkleDropFixture.sol`). A test
  asserts that the runtime code is otherwise byte-identical. Nothing is mocked and no
  storage is edited.

A claim with one of the publisher's real proofs against the production root remains
an integration check for the campaign to run, on a fork or after launch.

## Optional ETH and the owner's responsibility

The contract accepts native ETH through `receive()` at any time. Funding is
optional; claims do not charge or pay ETH. Depositors have no refund or balance
entitlement. Do not send ERC-20 tokens or NFTs: there is no token recovery method.

The only administrative action is
`sweepAfterExpiry(address payable to)`, protected by OpenZeppelin `ReentrancyGuard`
and restricted to the fixed owner. It becomes available exactly at `EXPIRES_AT`,
when claims become unavailable, and sends the entire current native balance.
There is no fee or treasury split. Subsequent donations can be swept again.

- Before expiry, a call by the owner reverts with `NotYetExpired()`.
- A non-owner call reverts with `Unauthorized(caller)` outside a nested sweep.
- A nested sweep reverts with `ReentrancyGuardReentrantCall()`.
- A zero-address or self recipient reverts with `InvalidRecipient()`.
- A recipient rejecting ETH causes `NativeTransferFailed()`; the transaction,
  event, and transfer roll back. The owner can retry with a different recipient.
- An empty balance succeeds without calling the recipient.
- A successful sweep emits `NativeSwept(to, amount)`, including zero amounts.

The owner cannot edit claims, change dates or root, pause, upgrade, mint, or charge
fees. If the owner loses control of its address, the optional ETH cannot be swept;
there is no replacement-owner or recovery mechanism. Block inclusion timestamps,
rather than a user's local clock, determine the window.

## After launch

There are no settings or setters to initialize. The launch operator must verify
the deployed source and bytecode on Sepolia, publish the confirmed contract address,
and check the constant getters and `owner()` against the table above. The campaign
publisher is responsible for any leaf data, proofs, index convention, and off-chain
interpretation of records, for a tree of at least two leaves, and for keeping witnesses
private until their holders have claimed. The owner is responsible for safeguarding its account
and choosing an ETH-capable sweep recipient at or after expiry.

Independent adversarial review belongs before release. Local tests are not a
security audit. They cover the specified behavior and explicitly pin the
raw-leaf limitation (`test_knownLimitation_*`, `test_rawLeafCanBeReused*`) instead of
asserting an address-bound allowlist.

## Build and test

Use Foundry with Solidity 0.8.24 available to its compiler manager:

```sh
forge build
FOUNDRY_FUZZ_SEED=0x17e4adf0750f8fad9f14cad6c4acb6dc60f299af229cb84fce586a2310718608 forge test
forge fmt --check
```

The suite uses no RPC, fork, environment-variable reads, FFI, filesystem cheatcodes,
or credentials. The configured fuzz count is 1,024 cases per fuzz test; no seed is
pinned in the configuration, so the verifier's supplied seed is respected.
Dependencies are included for offline builds. A compiler binary is not included.

- `test/TimeLockMerkleDropH07.t.sol`: claim success/failure, exact boundaries,
  records/events, error precedence, bitmap isolation and full words, maximum
  indices, refusal of the public root and of empty proofs, tampered witnesses,
  two-leaf and one-leaf trees, raw-leaf semantics, and zero token/fee behavior.
- `test/helpers/MerkleDropFixture.sol`: the fixture tree and the root-replaced build
  described above. It is test scaffolding, not an application to deploy.
- `test/TimeLockMerkleDropH07Sweep.t.sol`: expiry and owner gates, balance
  conservation, rejecting recipients and retries, authorized reentrancy, optional
  funding, and preservation of historical claims.
- `test/TimeLockMerkleDropH07Deployment.t.sol`: zero-argument CREATE2 deployment,
  fixed ownership independent of factory/broadcaster, arbitrary construction
  timestamps, size bounds, and the pinned floor's forbidden-opcode scan.

The supplied protected harnesses are verifier inputs and need the later launch
manifest and infrastructure; they are not copied into the application test suite.
The local deployment tests exercise their relevant constructor and runtime
properties using the requested compiler.

## Vendored dependencies

Production uses unmodified
[OpenZeppelin Contracts v5.0.2](https://github.com/OpenZeppelin/openzeppelin-contracts/tree/v5.0.2):
`MerkleProof.sol` and `ReentrancyGuard.sol`, with the upstream MIT license.
Only their required files are vendored; all called library functions are internal.
Tests use [forge-std v1.9.6](https://github.com/foundry-rs/forge-std/releases/tag/v1.9.6),
with its MIT and Apache licenses. No submodules or package installation are needed.
`dependencies.lock.json` records the SHA-256 of every vendored file and its upstream URL.
The files under `lib/` are byte-identical to upstream, and `foundry.toml` excludes `lib/`
from `forge fmt` so they stay that way; do not format them by explicit file path.
To check the tree against the lock:

```sh
python3 -c "import json,hashlib,sys; bad=[f['path'] for f in json.load(open('dependencies.lock.json'))['files'] if hashlib.sha256(open(f['path'],'rb').read()).hexdigest()!=f['sha256']]; print(bad or 'all vendored files match'); sys.exit(bool(bad))"
```
