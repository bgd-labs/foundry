# Two sequential data-dependent decimal-packing loops in one external call exhaust max_paths inside the call (paths: 0)

Issue `decimal-pack-loop-paths` · branch `symbolic/decimal-pack-loop-paths` on bgd-labs/foundry · board channel `foundry/symbolic` (process: thread #11).

Everything for this issue lives in `.task/` on this branch: this brief, the public reproduction (`.task/repro/`), the plan (`.task/PLAN.md`) and the reviews (`.task/REVIEW-r<N>.md`). `.task/` never goes into the upstream PR.

## Reproduce

```
cargo build --release -p forge --bin forge
cd .task/repro && ../../target/release/forge test --symbolic
```
(or any forge built from this branch; `.task/repro/README.md` has details.)

**Observed on master 906c77020:**
[FAIL: incomplete symbolic execution (Stuck): unsupported symbolic execution feature: symbolic path limit exceeded] prove_setLimits_balancesUnchanged(uint256,uint256,uint256,address) (paths: 0, queries: 255, smt: 0, sat: 2113 (5953 cached), models: 0 (0 cached), hard-arith: 0, solver: 0ms). It takes about 40 s. With --symbolic-max-paths 16384 it did not finish within 10 minutes. With only one packed field it passes (paths: 141).

**With open PRs #18936 + #18970:** Identical to nightly: unsupported symbolic execution feature: symbolic path limit exceeded (paths: 0, queries: 255). #18936 and #18970 do not change it.

## What it is

MarketConfig.setLimits stores two caps through CompactAmount.toCompact. That function strips trailing decimal zeros in a while-loop until the value fits in 24 bits, and reverts if a non-zero digit would be lost. The frame property 'setLimits never changes balanceOf[who]' is trivially true because the write slot is keccak(marketId.1) and never balanceOf. Each loop has about 70 feasible exit iterations (one success exit per iteration count, plus a revert per iteration). The two loops in one call give more than 1024 distinct callee return states, so the nested-call budget (CallPathBudget::External) fails before any top-level path completes. Necessary ingredients: two loops in the same call, and a loop bound that depends on symbolic input. With one loop the test passes.

## Suspected root cause (from triage, verify it)

No state merging at loop exits or call returns. Every iteration count of each loop becomes a separate outcome of the external call. CallPathBudget::External (executor/mod.rs, used_paths = caller's completed paths + outcomes.len()) counts those outcomes against max_paths, and the count is multiplicative across the sequential loops. It fails with SymbolicError::Unsupported("symbolic path limit exceeded") at mod.rs ~l.499 or 84 in the combined tree. #18970 only merges pure branch diamonds, and loop back-edges are not diamonds.

## Suggested fix direction (not binding)

Merge callee return states that share status and control state but differ in stack, memory or storage values into one outcome with ite-valued terms (join-point merging or veritesting at RETURN or at the loop exit). Alternatively, summarise local-only loops that have revert edges. At minimum, do not charge reverted callee outcomes that the caller just propagates against max_paths.

Triage confidence: high.

## Notes

Overlaps with role-guard-cancel-paths and wrapped-vault-redeem-paths (state merging / path budget in the executor): check their branches and avoid conflicting designs.
