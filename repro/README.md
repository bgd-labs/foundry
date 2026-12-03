# Two sequential data-dependent loops in one call exceed the path budget

## Property

`MarketConfig.setLimits` stores two per-market limits in a compact decimal form. `CompactAmount.toCompact` removes
trailing decimal zeros in a `while` loop until the coefficient fits in 24 bits, and reverts when a non-zero digit
would be lost. This is a common gas-saving pattern for caps and limits. The test checks a trivial frame property:
setting limits does not change any `balanceOf` entry.

```solidity
function prove_setLimits_balancesUnchanged(uint256 marketId, uint256 supplyCap, uint256 borrowCap, address who) external {
    uint256 before = config.balanceOf(who);
    config.setLimits(marketId, supplyCap, borrowCap);
    assert(config.balanceOf(who) == before);
}
```

## Command

```sh
forge test --symbolic
```

(solc 0.8.30 is pinned in `foundry.toml`; the run takes about 40 s.)

## Observed

On nightly `906c77020`:

```
[FAIL: incomplete symbolic execution (Stuck): unsupported symbolic execution feature: symbolic path limit exceeded] prove_setLimits_balancesUnchanged(uint256,uint256,uint256,address) (paths: 0, queries: 255, smt: 0, sat: 2113 (5953 cached), models: 0 (0 cached), hard-arith: 0, solver: 0ms)
```

With PR #18936 (storage-read consistency) and PR #18970 (merging pure branch diamonds) applied on top, the result
is identical.

`paths: 0` is the important part: the budget runs out inside the `setLimits` call, before any top-level path
finishes.

With `--symbolic-max-paths 16384`, the run did not finish within 10 minutes.

## Why it should be provable

`setLimits` writes only `_caps[marketId]`, which is slot `keccak(marketId . 1)`. `balanceOf[who]` is slot
`keccak(who . 2)`, so the two can never overlap. The loop changes only the value that is written, not where it is
written.

A correct engine should report `PASS`. It could get there in two ways:

- keep the loop exits for one call as a few states, with merged or ite-valued stack and storage contents;
- notice that the property does not depend on the stored value.

## Necessary ingredients (ablation)

- **Two loops in the same external call.** With only one encoded field
  (`Caps(CompactAmount.toCompact(supplyCap), uint32(borrowCap))`), the test passes:
  `[PASS] ... (paths: 141, queries: 282, ...)`.
  Each loop has about 70 feasible exit iterations: the success exit after k divisions, plus a revert at each
  iteration. Two loops in sequence give about 70 × 70 > 1024 distinct return states, all from one call.
- **A loop bound that depends on the symbolic input.** The loop condition is `coefficient >= 2**24`, and
  `coefficient % 10 != 0` adds a revert edge at every iteration.
- **Not needed:** arbitrary storage, proxies, access control (the `owner` check is concrete), or events.

## Suspected engine cause

There is no state merging at loop exits or call returns. Each iteration count of each loop becomes a separate
outcome of the external call. `CallPathBudget::External` counts those outcomes against `max_paths`, and the count
is multiplicative across the two loops. PR #18970 merges only pure branch diamonds, and a loop back-edge is not a
diamond, so it does not help.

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

- Merge outcomes of an external call whose post-states differ only in stack, memory or storage *values*, not in
  control state, into one outcome with ite terms. This is "veritesting" or join-point merging at RETURN.
- Alternatively, summarise a loop that writes only locals and has a revert edge into "exit after k iterations"
  terms.
- At minimum, do not count reverted callee outcomes against `max_paths` when the caller is about to propagate the
  revert.
