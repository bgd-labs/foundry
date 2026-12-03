# Role checks in an AccessManager-style `cancel` multiply paths past the path and query budgets

## Property

`Manager` is a compact re-implementation of the public OpenZeppelin AccessManager surface for scheduled operations:
roles, role admins and guardians, target-function roles, member delays, and `cancel`.

It adds one extension: a target can have a *parent* target. The guardian of the role that the parent wires for the
same selector may also cancel, unless the parent is closed. The manager starts from arbitrary storage
(`vm.setArbitraryStorage`).

The tests are:

- `prove_cancel_byParentGuardian`: a guardian of the parent's role can cancel a scheduled operation.
- `prove_cancel_revertUnauthorized`: any other sender reverts with `UnauthorizedCancel(sender, caller, target, selector)`.
- `prove_cancel_iffAuthorized`: the two combined. `cancel` succeeds exactly when the sender is authorized.

All three properties hold.

## Command

```sh
forge test --symbolic
```

(The run takes about 25 s.)

## Observed

On nightly `906c77020`:

```
[FAIL: incomplete symbolic execution (Stuck): unsupported symbolic execution feature: symbolic path limit exceeded] prove_cancel_byParentGuardian(address,address,address,bytes4,uint256) (paths: 1018, queries: 192, smt: 7, sat: 12577 (40857 cached), models: 0 (0 cached), hard-arith: 0, solver: 29ms)
[FAIL: incomplete symbolic execution (Stuck): symbolic path limit exceeded (1024)] prove_cancel_revertUnauthorized(address,address,address,bytes4,uint256) (paths: 1024, queries: 4129, smt: 255, sat: 56359 (258142 cached), models: 0 (0 cached), hard-arith: 0, solver: 918ms)
[FAIL: incomplete symbolic execution (Stuck): symbolic path limit exceeded (1024)] prove_cancel_iffAuthorized(address,address,address,bytes4,uint256) (paths: 1024, queries: 1079, smt: 7, sat: 25899 (131845 cached), models: 0 (0 cached), hard-arith: 0, solver: 29ms)
```

With PR #18936 and PR #18970 applied:

```
[PASS] prove_cancel_byParentGuardian(...) (paths: 686, queries: 886, smt: 730, ...)
[PASS] prove_cancel_revertUnauthorized(...) (paths: 444, queries: 666, smt: 499, ...)
[FAIL: incomplete symbolic execution (Stuck): symbolic path limit exceeded (1024)] prove_cancel_iffAuthorized(address,address,address,bytes4,uint256) (paths: 1024, queries: 2524, smt: 2023, sat: 12655 (47233 cached), models: 0 (0 cached), hard-arith: 0, solver: 12906ms)
```

With the PRs and the limits removed
(`--symbolic-max-paths 100000 --symbolic-max-solver-queries 1000000 --symbolic-timeout 0`), `iffAuthorized`
passes in 74 s with `paths: 2566, queries: 10780`. Raising only the path limit therefore moves the failure to
the 10,000 query limit.

Nightly with the same unlimited budget did not finish within 450 s.

## Why it should be provable

The properties are true; the PR build proves all of them when given enough budget. Almost all of the extra paths
come from branches whose two sides lead to the *same* outcome:

- `hasRole` computes the member's execution delay through `DelayLib.getFull`
  (`eff <= now ? (after, 0, 0) : (before, after, eff)`). `_canCancel` throws that delay away.
- `since != 0 && since <= now`, `isAdmin || isGuardian`, `roleId == PUBLIC_ROLE` and
  `parent == 0 || closed` are short-circuit diamonds. Each sets a bool that ends in `return true` or continues
  to the next check.
- `_canCancel` calls `hasRole` 3-4 times on unrelated symbolic role IDs from arbitrary storage. The test then
  re-derives the same predicates, which forks again in the test frame.

Each `cancel` call therefore returns hundreds of states that differ only in path conditions. On nightly that is
enough to exhaust the budget inside the call (`unsupported ... path limit exceeded` with `paths: 1018`).

## Necessary ingredients (ablation)

These are the results on nightly.

- **Arbitrary storage for the manager.** It makes every role, guardian, admin, parent and delay symbolic.
- **Several independent `hasRole` checks in one `_canCancel`.** Removing any one of the following still fails:
  the delay computation (replacing `getAccess` with a plain `since` read), the admin-restricted-selector branch
  (`_getAdminRestrictions`), or the parent-guardian extension (`byParentGuardian` still fails with
  `paths: 1018`). The explosion is the product of all of them.
- **Not needed:** an ERC-1967 proxy in front of the manager, or ERC-7201 namespaced storage. Both were tested and
  give the same result.

## Suspected engine cause

Path explosion from sequences of independent boolean diamonds inside a nested call. Neither of these is merged:

- states that reconverge after a diamond writing only stack or memory values (PR #18970 merges some of these,
  which is why two of the three tests pass with it);
- callee outcomes that differ only in path condition.

Every outcome is charged to `max_paths` (`CallPathBudget::External`), and every resulting top-level path re-issues
the same solver checks, which drives the query count.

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

- Extend the diamond merge from #18970 to diamonds in which:
  - one arm calls a pure or view internal function and the result is dead or is a bool;
  - both arms join with different stack values (merge them into an ite term).
- Merge callee return states that have the same status, return data shape and storage writes, by disjoining
  their path conditions.
- Deduplicate a fork in the caller when its condition is already decided by the callee's path condition.
