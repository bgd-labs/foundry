# Folded mapping slot search gives up once the project has a few hundred literals

`forge test --symbolic` stops two trivially provable properties with

```
incomplete symbolic execution (Stuck): unsupported symbolic execution feature: folded mapping slot search incomplete
```

The properties themselves have nothing to do with mappings. What makes them fail is an unrelated,
purely concrete test file elsewhere in the project (`test/FixedPointMath.t.sol`, 150 known-answer
vectors for a `mulDiv` helper). Remove that file, or filter it out of compilation with `--mt`/`--mc`,
and both proofs pass in milliseconds.

## Properties

- `VaultSpecTest.prove_setCap_revertUnauthorized`: `Vault` keeps its owner in an ERC-7201 namespace,
  like OpenZeppelin's upgradeable contracts do. The vault's storage is arbitrary. The test reads the
  owner with `vm.load(vault, VAULT_STORAGE_LOCATION)`, assumes `caller != owner`, and expects
  `setCap` to revert with `Unauthorized(caller)`.
- `TokenSpecTest.prove_transfer_revertPaused`: `Token` is a Solmate-style ERC20 (with the usual
  `allowance` mapping of mappings) whose pause flag sits at a fixed namespaced slot read with
  `sload`. With arbitrary storage and `token.paused()` assumed, `transfer` must revert with `Paused()`.

Both hold by inspection, and the engine proves both when the vector file is not compiled (see below).

## Command

```sh
forge test --symbolic
```

(No extra settings; `foundry.toml` pins solc 0.8.30 with the optimizer on. No dependencies.)

## Observed on nightly 906c77020 (`forge 1.10.2-nightly`)

```
[PASS] test_mulDivDown_knownAnswers() (gas: 133915)
[FAIL: incomplete symbolic execution (Stuck): unsupported symbolic execution feature: folded mapping slot search incomplete] prove_transfer_revertPaused(address,address,uint256) (paths: 18, queries: 36, smt: 0, sat: 78 (84 cached), models: 0 (0 cached), hard-arith: 0, solver: 0ms)
[FAIL: incomplete symbolic execution (Stuck): unsupported symbolic execution feature: folded mapping slot search incomplete] prove_setCap_revertUnauthorized(address,uint256) (paths: 8, queries: 19, smt: 1, sat: 49 (30 cached), models: 0 (0 cached), hard-arith: 0, solver: 7ms)
```

Control runs on the same binary and project:

```
$ forge test --symbolic --mt prove_          # FixedPointMath.t.sol is not compiled
[PASS] prove_transfer_revertPaused(address,address,uint256) (paths: 18, queries: 36, smt: 0, sat: 78 (84 cached), ...)
[PASS] prove_setCap_revertUnauthorized(address,uint256) (paths: 8, queries: 19, smt: 1, sat: 49 (30 cached), ...)

$ forge test --symbolic --mc 'VaultSpec|FixedPointMath'   # vector file compiled again
[FAIL: ... folded mapping slot search incomplete] prove_setCap_revertUnauthorized(address,uint256) ...
```

So the verdict of a proof depends on which unrelated files the current invocation compiles.

The build with open PRs #18936 (storage-read consistency) and #18970 (merge pure branch diamonds)
gives exactly the same output; neither PR touches this path.

## Necessary ingredients (each removal was tried on its own)

| Change | Result |
| --- | --- |
| baseline | both FAIL |
| fewer vectors: 80 rows (~470 distinct numbers) instead of 100+ rows | PASS (threshold lies between 80 and 100 rows) |
| delete `test/FixedPointMath.t.sol` | PASS |
| `VaultSpec`: drop `ghostAllowance` from `TestBase`, or make it a single-level mapping | PASS |
| `VaultSpec`: read the owner through `vault.owner()` instead of `vm.load` | PASS |
| `Token`: no two-level mapping in its layout | PASS (same mechanism, see below) |
| drop `vm.setArbitraryStorage` | still FAIL |
| drop the `@custom:storage-location` annotation on `Vault` | still FAIL |
| optimizer off | still FAIL |

So the failure needs: (1) an access with a constant slot above `2^128` that is not a known hash
(an ERC-7201 / namespaced location), (2) a contract whose bytecode PUSHes that constant and whose
storage layout contains a mapping nested two levels deep, and (3) more than roughly 512 distinct
candidate keys, which come mostly from numeric literals anywhere in the compiled `src/` and `test/`
files. In `VaultSpec` the contract in (2) is the *test contract*: it pushes
`VAULT_STORAGE_LOCATION` for `vm.load`, and its layout has `ghostAllowance`. In real projects that
use forge-std, `Test` already carries such a mapping (`StdStorage.finds` is
`address => bytes4 => bytes32 => FindData`, twice), so any spec test that `vm.load`s a namespaced
slot is exposed once the project is large enough. In `TokenSpec` the contract in (2) is the token
itself (`allowance`), and the constant is its own pause slot.

## Engine code path

- `crates/evm/symbolic/src/executor/opcodes.rs`, `resolve_folded_slot`: called for SLOAD/SSTORE
  keys and for `vm.load`/`vm.store` slots (`executor/cheatcodes.rs`). For a constant key it calls
  `FoldedSlots::resolve_nested` and, when that returns `false`, records
  `defer_incomplete("folded mapping slot search incomplete")`.
- `crates/evm/symbolic/src/runtime/folded_slots.rs`, `FoldedSlots::resolve_nested`: tries to prove
  the constant slot is (or is not) a constant-folded entry `m[k1][k2]` of a two-level mapping. It
  walks every storage entry of **every registered contract whose code PUSHes the slot** (not just
  the contract whose storage is being accessed) and hashes every pair of candidate keys
  (`walk_mapping_slots` with `levels = 2`), i.e. about K + K² Keccaks per two-level mapping. The
  candidate keys K are the contract's PUSH immediates plus **all source literals of the whole
  compilation** (`executor.literals`, the fuzz `LiteralsDictionary` built in
  `crates/forge/src/multi_runner.rs`). The walk is capped at `MAX_NESTED_MAPPING_HASHES = 1 << 18`;
  reaching the cap returns `false`, so K ≳ 512 is enough. Here K ≈ 600 literals from the vector
  table (four numbers per row plus the row indices) + ~70 PUSH immediates.

The check exists for soundness: if a folded constant really were `m[a][b]`, a write through a
symbolic key `m[x][y]` could alias it. But in both properties nothing can alias: the vault's
storage is never accessed through a mapping at all, and the test contract's layout says nothing
about the vault's storage.

## Correct behaviour

Both properties should be reported `[PASS]` regardless of what else the project contains, as they
are when the vector file is not compiled.

## Ideas for a fix

- Only consult layouts of code that can run against the accessed storage account (the account's
  own code, and code that executes in its context via DELEGATECALL, e.g. a proxy implementation).
  For `vm.load(vault, slot)` the test contract's layout is irrelevant. This alone fixes
  `VaultSpec`.
- Draw candidate keys per contract from the literals of that contract's own sources (plus its
  immediates) instead of from every compiled file, so a proof cannot flip because a test file was
  added or filtered out.
- Make the search lazy/targeted: it only matters if the constant slot is compared with a symbolic
  key into a two-level mapping of the same account; with no such access (both properties here) the
  slot can stay a fixed slot without searching. Alternatively, when the budget runs out, fall back
  to a sound "may alias" treatment for that slot instead of stopping the whole proof.
