# Nested ERC20 redeem through a wrapper: aliasing forks exceed the path budget (spurious model on nightly)

## Property

There are three plain ERC20s modelled on OpenZeppelin's `_update`:

- `InterestToken`;
- `StaticWrapper`, which wraps it 1:1;
- `Vault`, an ERC4626-style deposit vault that holds wrapper shares.

`Vault.redeemInterest(shares, receiver, owner)` does the following:

1. checks that withdrawals are enabled and that `shares <= balanceOf[owner]`;
2. spends the allowance;
3. burns the owner's shares;
4. redeems the same number of wrapper shares, which transfers the interest tokens to `receiver`.

All three tokens start from arbitrary storage. `prove_redeemInterest` checks the usual ERC4626 accounting after a
successful redeem:

- the holder's balance;
- total supply;
- the vault's wrapper backing;
- the receiver's interest-token balance;
- the withdrawal window;
- the allowance.

## Command

```sh
forge test --symbolic
```

## Observed

On nightly `906c77020`:

```
[FAIL: incomplete symbolic execution (Error): symbolic counterexample did not replay] prove_redeemInterest(address,uint256,address,address,address,uint32) (paths: 52, queries: 345, smt: 67, sat: 6841 (11663 cached), models: 1 (0 cached), hard-arith: 0, solver: 355ms)
```

With PR #18936 (storage-read consistency) and PR #18970 applied, the spurious model is gone and the run hits the
path budget instead:

```
[FAIL: incomplete symbolic execution (Stuck): symbolic path limit exceeded (1024)] prove_redeemInterest(address,uint256,address,address,address,uint32) (paths: 1024, queries: 5466, smt: 2904, sat: 21052 (41099 cached), models: 0 (0 cached), hard-arith: 0, solver: 13422ms)
```

With the PRs and `--symbolic-max-paths 100000 --symbolic-max-solver-queries 1000000 --symbolic-timeout 0`, the
property passes: `[PASS] ... (paths: 1406, queries: 6566, ...)` in 19 s.

With a ray exchange rate in the wrapper (`shares * rate / 1e27`), the PR build still reports
`path limit exceeded (1024)`, with `queries: 6151, hard-arith: 2951`.

## Why it should be provable

The property holds: it passes once the budget is raised. The issue is the number of paths, not the arithmetic.

The few real behaviours are spread over about 1,400 paths. Each symbolic-key storage read that follows a
symbolic-key write forks on key equality:

- `balanceOf[holder]` vs `balanceOf[owner]`;
- `balanceOf[receiver]` vs `balanceOf[wrapper]` in the interest token;
- `allowance[owner][caller]`.

These forks multiply with the branches in each nested call:

- `withdrawalsEnabled ?`;
- `msg.sender != owner`;
- `allowance != max`;
- the balance checks in each `_update`;
- the checked subtractions in the test.

## Necessary ingredients (ablation)

- **The receiver's interest-token balance read twice** (the `actual.receiver == ...` assertion). Without it the test
  passes on both binaries with `paths: 956`, just under the limit. Adding it pushes the PR build over 1024 and
  triggers the spurious model on nightly.
- **Arbitrary storage on the innermost token.** With `InterestToken` concrete, both binaries fail with
  `counterexample did not replay` after 1 path instead.
- **Allowance and holder assertions.** Removing either one alone still fails.
- **Not needed:** an exchange rate or other non-linear arithmetic, proxies, or namespaced storage.

## Suspected engine cause

The same family as the other path-budget repros. Aliasing forks over symbolic mapping keys, and conditional
branches in three nested ERC20 frames, are never merged. Every completed path, including paths that end in
checked-arithmetic reverts in the test, counts toward `max_paths`. Every path re-checks its branches, which drives
the solver query count.

The nightly `did not replay` is a separate bug: an inconsistent storage read model, fixed by #18936. It hides the
budget problem on nightly.

Engine paths (line numbers from upstream/master 906c77020 plus the two PRs; they may drift):

- `crates/evm/symbolic/src/executor/mod.rs`, `CallPathBudget` (≈l.55-90) and the nested-call path loop (≈l.455-505): every
  state that comes back out of an external call counts against `max_paths`
  (`used_paths = caller's completed paths + outcomes.len()`). Going over the limit raises
  `SymbolicError::Unsupported("symbolic path limit exceeded")`, which shows up as
  `unsupported symbolic execution feature: symbolic path limit exceeded`.
- `crates/evm/symbolic/src/executor/run.rs` (≈l.447-465): the top-level loop stops with
  `symbolic path limit exceeded (1024)` once `completed_paths >= max_paths`.
- `crates/evm/symbolic/src/runtime.rs` (≈l.132): `symbolic solver query limit exceeded (N)`. Every path re-checks its
  branch conditions, so queries grow with the number of paths.
- Defaults: `max_paths = 1024`, `max_solver_queries = 10000` (`crates/config/src/symbolic.rs`).

## Possible fix directions

- Represent "read of `m[k]` after writes `m[k1] := v1`" as an ite chain over key equalities instead of forking on
  each equality.
- Merge sibling paths after a diamond whose arms only differ in stored values. Both cut the path count to a handful.
- Do not count paths killed by `vm.assume` or reverted in a callee against the budget twice.
