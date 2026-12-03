# folded-mapping-search-budget: analysis and plan

Analyzed on foundry-rs/foundry master `5a8bec26a` (2026-12-03), release build, z3 5.3.3, macOS arm64.

## Reproduction

`forge test --symbolic` in the public repro reproduces on master, with the same counters as the brief:

```
[FAIL: incomplete symbolic execution (Stuck): unsupported symbolic execution feature: folded mapping slot search incomplete] prove_transfer_revertPaused(address,address,uint256) (paths: 18, queries: 36, ...)
[FAIL: incomplete symbolic execution (Stuck): unsupported symbolic execution feature: folded mapping slot search incomplete] prove_setCap_revertUnauthorized(address,uint256) (paths: 8, queries: 19, ...)
```

`--mt prove_` gives two PASS. `--mc 'VaultSpec|FixedPointMath'` fails `prove_setCap_revertUnauthorized` again.
The fuzz literal dictionary holds `words=3172` with the vector file and `words=20` without it
(`RUST_LOG=foundry_evm_fuzz=debug`, "collected source code literals").

I measured the search with a temporary `eprintln!` in `FoldedSlots::resolve_nested`, which I have since reverted:

| Run | Slot searched | Contract layout entry | Candidate keys K | Hashes used |
|---|---|---|---|---|
| baseline, VaultSpec | `0x63a5…a300` (vault namespace) | test contract, `ghostAllowance` | 810 | 262144 = cap |
| baseline, TokenSpec | `0xa3e3…d600` (pause slot) | Token, `allowance` (after `balanceOf`, 789) | 797 | 262144 = cap |
| `--mt prove_`, VaultSpec | same | test contract, `ghostAllowance` | 75 | 4830 |
| `--mt prove_`, TokenSpec | same | Token, `allowance` | 59 | 2915 |

So the triage is right. K + K² for one two-level mapping is about 657k at K = 810, above
`MAX_NESTED_MAPPING_HASHES = 1 << 18`. The break-even is about K = 511.

## Root cause

- `crates/evm/symbolic/src/runtime/folded_slots.rs`, `FoldedSlots::register` (lines 75–98): each
  registered contract's `keys` are **all** words of the run's `LiteralsDictionary` plus the
  contract's own PUSH immediates. The dictionary comes from `crates/forge/src/multi_runner.rs`
  (lines 944–958, `LiteralsDictionary::new(analysis, project_paths, max)`). It is built from every
  `src/` and `test/` source of the current compilation (`LiteralsCollector::process`,
  `crates/evm/fuzz/src/strategies/literals.rs:186`).
- `FoldedSlots::resolve_nested` (lines 154–222) searches every contract whose code pushes the
  constant slot and that does not declare it as an ERC-7201 member. For each layout entry it runs
  `walk_mapping_slots(.., levels = 2)`, which costs K hashes per one-level mapping and K + K² per
  two-level mapping, from one per-run budget. Reaching the budget returns `false`, and
  `SymbolicExecutor::resolve_folded_slot` (`executor/opcodes.rs:1719`, called for SLOAD/SSTORE at
  1032/1067 and for `vm.load`/`vm.store` at `executor/cheatcodes.rs:1935/1952`) records
  `defer_incomplete("folded mapping slot search incomplete")`.
- VaultSpec: the vault declares its namespace, so `namespace_slots` excludes `Vault`. The **test
  contract** also pushes the constant (for `vm.load`), and its layout has `ghostAllowance`, so the
  test contract's layout is searched with the project-wide K.
- TokenSpec: `Token` pushes its own pause slot. The slot is not an annotated namespace, so Token's
  `allowance` is searched with the project-wide K.

The proof verdict therefore depends on how many literals unrelated files contribute: the search
draws its keys from the whole compilation, and a filter such as `--mt`/`--mc` changes that
compilation.

Two side observations, for information only, not part of the fix:
- A search that fails is not recorded in `searched`, so every later access to the same slot
  re-enters it. It ends at once because the budget is spent, so this costs nothing. I saw 19
  repeats for the pause slot.
- `walk_mapping_slots(.., levels = 2)` also hashes one-level mappings (`balanceOf`: 789 hashes).
  Their entries were already registered by `register`, so this is wasted budget but not the cause.

## What the search must cover (soundness argument)

The nested search looks for a preimage of a constant that solc folded, `keccak(b . keccak(a . root)) + off`.
solc folds only compile-time constants, so `a` and `b` are literals or constants visible in the
**import closure of the source that compiled the pushing contract**. The same holds for the
compared-root search (`mapping_root = true`).

One case is wider: a hand-precomputed slot constant whose keys appear only in another file. Today
the engine finds it only by chance, when those keys happen to be literals somewhere in the
project. The test that runs is the most likely place for such keys, so I include its closure too.

The first mapping level is different, and I leave it unchanged. `register` (lines 100–125) builds
`first_level_keys` from the global keys plus the deployed addresses and records preimages for
storage that `setUp` wrote, such as `token.balanceOf[KEY]` with `KEY` a literal of the test harness
or of a helper file. Those keys need not appear in the token's own closure. The first level costs
only K hashes, so it keeps the project-wide set.

## Proposed fix (smallest general one)

Draw the candidate keys of the **nested and compared-root searches** from the related sources only.
Keep the first-level registration as it is.

1. `crates/evm/fuzz/src/strategies/literals.rs`:
   - Keep the words also per source (`LiteralMaps::source_words: HashMap<PathBuf, B256IndexSet>`),
     with the same `src/`/`test/` filter and `max_values` accounting as today.
   - Keep the import edges of all parsed sources (`LiteralMaps::imports: HashMap<PathBuf, Vec<PathBuf>>`).
     Solar's `source.imports` already provides them; `crates/common/src/preprocessor/data.rs:196`
     walks the same closure.
   - Add `LiteralsDictionary::closure_words(&Path) -> impl Iterator<Item = B256>`.
   - The fuzzer keeps using `words` unchanged.
2. `crates/evm/symbolic/src/runtime/folded_slots.rs`, `register`:
   - Look up each deployed contract's `ArtifactId` through
     `known_contracts.find_by_deployed_code_exact`, which already happens; its `source` is the path.
   - Set `FoldedContract::keys` = closure words of that source ∪ closure words of the **test
     contract's** source ∪ the contract's PUSH immediates. The test contract is `input.target`; take
     its artifact the same way. This needs one extra argument to `register` from `run.rs:404/720`
     and `invariant.rs:112`.
   - Keep `first_level_keys` = global words ∪ immediates ∪ account addresses, exactly as today, as a
     separate vector.
   - A contract without a resolvable source path (no artifact match) falls back to the global words,
     which is today's behaviour.
3. No change to `resolve_nested`, the budgets, the ERC-7201/EIP-1967 skips or `opcodes.rs`.

With this, VaultSpec searches the test contract with K ≈ 75 + closure(VaultSpec.t.sol, Vault.sol,
TestBase.sol). TokenSpec searches Token with K ≈ 59 + closure(TokenSpec.t.sol, Token.sol,
TestBase.sol). Neither includes `FixedPointMath.t.sol`, so both stay far below the cap and the
verdict no longer depends on unrelated files.

### Directions considered and not recommended

- **Search only layouts of code that runs against the accessed account** (suggestion (1) of the
  triage). A registered preimage is a fact about the constant, not about an account. If the test
  contract folded `ghostAllowance[a][b]` and the vault had a two-level mapping at the same root, a
  symbolic `m[x][y]` in the vault could hit `vm.load(vault, C)`. The engine needs the preimage to see
  that. Dropping the pusher's layout for `vm.load` can therefore lose an alias, which is a false PASS
  risk for a case the engine handles today. Not needed once the keys are scoped.
- **Raise the cap.** This only moves the threshold, and a large enough project fails again.
- **Lazy search, or "may alias" on exhaustion** (suggestion (3)). Sound in principle, but it needs new
  aliasing state through `SymbolicWorld` and the solver encoding, which is a much larger change.
  Worth a separate issue if per-closure K still hits the cap in real projects, e.g. a test file that
  imports a large vector table.

## Risks

- **Soundness:** the nested search now misses a preimage only when its keys are absent from both the
  pushing contract's closure and the test's closure, and the constant was hand-written rather than
  folded. Master only finds that case when the keys happen to be literals elsewhere in the project.
  `--mt`/`--mc` can already hide it on master, so there is no guarantee to lose. The risk is still
  real and must be stated in the PR. The first level is unchanged. Folded constants from libraries
  under `lib/` stay unsearched as before, because the collector skips libs; this is pre-existing and
  out of scope.
- **Performance:** per-source sets and import edges are built once per `forge test`. Memory is about
  the size of the current word set again, plus the edges. Closures are computed once per contract
  per run, or memoized per source. The nested search gets cheaper.
- **Behaviour:** tests that relied on project-wide literals for the nested search would now be
  incomplete or PASS. Today's e2e suite holds such cases (see below), so they need adjusting, not
  deleting.
- **Determinism:** after the fix, the nested keys depend only on the sources reachable from the
  pushing contract and the test, not on filters.

## Tests (`crates/forge/tests/cli/test_cmd/symbolic_storage.rs`)

1. **Regression, from the repro:** `Vault` and `Token` specs as in the repro, plus an unrelated test
   file with 150 generated `mulDiv` vectors (built with `format!`, as the existing tests build
   `Literals.sol`). Expect both `prove_*` as `[PASS]`. Without the fix it fails with
   `folded mapping slot search incomplete`.
2. **Soundness, nested key from the test file:** contract `X` hard-codes the slot of `m[a][b]` as a
   constant and reads it. `a` and `b` are literals only in the test file, which writes `m[x][y]`
   symbolically. Expect a counterexample with `args=[a, b]`. This guards the test-closure part.
3. **Soundness, nested key from an imported file:** same, with `a` and `b` in a constants file that
   `X` imports. Expect a counterexample.
4. **Cross-file `setUp` regression, first level:** `setUp` in the test harness writes `token.balances[KEY]`,
   with `KEY` a literal in a helper file that only the harness imports and not a deployed address.
   A `check*` then reads `balances[who]` with symbolic `who`. Expect a counterexample at `KEY`,
   or PASS for the property that holds. This guards the unchanged first-level registration.
5. **Existing tests that must keep exercising their skip rules:**
   `symbolic_erc7201_member_slot_skips_folded_mapping_search`,
   `symbolic_eip1967_slot_skips_folded_mapping_search` and
   `symbolic_non_hash_constant_slot_skips_folded_mapping_search` put 600 literals into an unrelated
   `Literals.sol`. After the fix they would pass even without their skip rule. Move the literals into
   a file the tested contract imports, so that removing the skip rule still makes them fail.
   `symbolic_keccak_known_preimage_bases_do_not_alias` (`checkFoldedNestedConstantKeySlotAliases`) must stay
   unchanged and keep its counterexample.

## Acceptance criteria

- The repro: `forge test --symbolic` prints `[PASS]` for `prove_setCap_revertUnauthorized` and
  `prove_transfer_revertPaused`, with the same paths and queries as the `--mt prove_` run today.
  Adding or filtering `FixedPointMath.t.sol` does not change either verdict.
- New tests 1–4 pass. Test 1 fails without the fix.
- The adjusted tests in 5 fail when their skip rule is removed.
- `cargo nextest run -p forge --test cli test_cmd::symbolic` is green. The fix step also runs the
  fmt/clippy checks from thread #11.
- No fuzzer behaviour change: `LiteralMaps::words` stays as it is.

## Note on the repro archive

The tarball contains AppleDouble entries (`._*`). macOS `bsdtar` turns them back into extended
attributes. GNU tar and other extractors write them as files, and forge then aborts with
`src/._FixedPointMath.sol: stream did not contain valid UTF-8`. Delete `._*` after unpacking, or
pack with `COPYFILE_DISABLE=1`.
