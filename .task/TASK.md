# Monotonicity of checked uint256 products (x<=y => x*p<=y*p) times out in Z3

Issue `checked-mul-monotone-uint256` · branch `symbolic/checked-mul-monotone-uint256` on bgd-labs/foundry · board channel `foundry/symbolic` (process: thread #11).

Everything for this issue lives in `.task/` on this branch: this brief, the public reproduction (`.task/repro/`), the plan (`.task/PLAN.md`) and the reviews (`.task/REVIEW-r<N>.md`). `.task/` never goes into the upstream PR.

## Reproduce

```
cargo build --release -p forge --bin forge
cd .task/repro && ../../target/release/forge test --symbolic
```
(or any forge built from this branch; `.task/repro/README.md` has details.)

**Observed on master 906c77020:**
All 3 FAIL: [FAIL: incomplete symbolic execution (Timeout): solver returned unknown] prove_checkedProduct_monotone(uint256,uint256,uint256) (paths: 3, queries: 8, smt: 1, sat: 8 (0 cached), models: 0 (0 cached), hard-arith: 1, solver: 30115ms); prove_positionValue_monotone (paths: 2, queries: 16, smt: 1, hard-arith: 1, solver: 30145ms); prove_riskAdjustedValue_monotone (paths: 2, queries: 16, smt: 1, hard-arith: 2, solver: 30152ms)

**With open PRs #18936 + #18970:** Not fixed. prove_checkedProduct_monotone is unchanged (solver returned unknown). The two vault tests now report 'symbolic execution timeout exceeded (30s)' (queries: 19) instead of 'solver returned unknown'. The same single SMT query runs into the 30s budget.

## What it is

`vm.assume(x <= y); uint256 a = x * p; uint256 b = y * p; assert(a <= b);` with full-width uint256 checked (0.8) products, and the vault form `balanceOf[o] * feed.price() / 1e18 [* collateralFactorBps / BPS]` compared for two owners. The negated assertion `y*p < x*p` plus the two checked-mul guards `x==0 || (x*p)/x == p` is UNSAT, but it goes to Z3 as a 256-bit nonlinear query and times out after 30s. Necessary ingredients: full-width factors (uint128 inputs pass, a uint64 p still fails), two products sharing a factor, and non-overflow known only through checked-mul guards (or a Solmate-style require guard). Storage, oracle calls and the scaling are not needed.

## Suspected root cause (from triage, verify it)

The solver pre-check product_monotonic_unsat_normalized (runtime/solver/reasoning/monotonic_product.rs, called from is_sat_normalized in runtime/solver/mod.rs) has the rule for this case: reversed_strict_comparison -> chained_less_or_equal -> expr_less_or_equal on products, which needs bounds.mul_cannot_overflow_256(x,p) && (y,p). But its ConstraintContext is built with ::new/from_constraints, which never calls record_non_wrapping_product. Only ConstraintContext::for_rewrite (normalize/mod.rs) does. So the checked-mul guards still present in the query are not used, mul_cannot_overflow_256 falls back to interval bounds (which fail for full-width words), the rule does not fire, and Z3 gets the query.

## Suggested fix direction (not binding)

Record non-wrapping-product facts from the retained checked-mul guards (and from require(p==0 || y <= MAX/p) guards) in the ConstraintContext used by product_monotonic_unsat_normalized, as for_rewrite does. Also derive 'x<=y and y*p does not wrap => x*p does not wrap'. This is sound for UNSAT-only reasoning because the guards stay in the conjunction. Use prove_checkedProduct_monotone as the regression test.

Triage confidence: high.

## Notes

Overlaps with the other arithmetic-reasoning issues (bps-quotient-bounds-checked-mul, ceildiv-scaled-balance-withdraw-timeout, muldiv-wide-product-share-value-timeout), which touch runtime/solver/reasoning and normalize; keep each fix narrow so the PRs rebase cleanly.
