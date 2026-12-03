# symbolic: ceilDiv(n, d) > x with x*d >= n (no wrap) is not refuted; z3 times out on the unsat query

Issue `ceildiv-scaled-balance-withdraw-timeout` · branch `symbolic/ceildiv-scaled-balance-withdraw-timeout` on bgd-labs/foundry · board channel `foundry/symbolic` (process: thread #11).

Everything for this issue lives in `.task/` on this branch: this brief, the public reproduction (`.task/repro/`), the plan (`.task/PLAN.md`) and the reviews (`.task/REVIEW-r<N>.md`). `.task/` never goes into the upstream PR.

## Reproduce

```
cargo build --release -p forge --bin forge
cd .task/repro && ../../target/release/forge test --symbolic
```
(or any forge built from this branch; `.task/repro/README.md` has details.)

**Observed on master 906c77020:**
[FAIL: incomplete symbolic execution (Timeout): symbolic execution timeout exceeded (30s)] prove_withdraw_affordable(address,uint256) (paths: 29, queries: 40, smt: 1, sat: 275 (364 cached), models: 0 (0 cached), hard-arith: 5, solver: 30035ms)

**With open PRs #18936 + #18970:** Identical: [FAIL: incomplete symbolic execution (Timeout): symbolic execution timeout exceeded (30s)] ... (paths: 29, queries: 40, smt: 1, ... solver: 30043ms). #18936 and #18970 do not change it.

## What it is

An Aave-style scaled-balance vault burns ceilDiv(assets * RAY, index) on withdraw and reverts with InsufficientBalance if that exceeds the balance. The test assumes balance * index >= assets * RAY, with the product guarded by tryMul, and proves the withdraw succeeds. Proving the revert branch infeasible needs `x*d >= n ∧ no wrap ⇒ x >= (n-1)/d + 1`. The engine sends the 3-variable query to z3, which still times out after 120s standalone; the query is in hard-query.smt2. Rounding down (floor division) makes the test pass in 0ms through the existing monotonic rules. The RAY scaling and the form of the overflow guard are not necessary to reproduce it.

## Suspected root cause (from triage, verify it)

reasoning/monotonic_product.rs (product_monotonic_unsat_normalized) has no rule relating an OpenZeppelin-style ceiling quotient to a non-wrapping product lower bound. normalize/rounding.rs (ceil_div_operands) recognises `(n - 1) / d + 1` but uses it only for other rounding rules. The hard-arith witness search finds no model (the branch is unsat), so branch feasibility in runtime/solver/mod.rs falls through to z3, and z3 does not finish the nonlinear 256-bit unsat proof within the deadline.

## Suggested fix direction (not binding)

Add to the monotonic product reasoning: x*d >= n ∧ x*d does not wrap (e.g. d == (x*d)/x, or x <= max/d) ∧ d != 0 ⇒ x >= ceilDiv(n, d). Equivalently, x < ceilDiv(n, d) ⇒ x*d < n. Accept the (n-1)/d+1, (n+d-1)/d and `n == 0 ? 0 : ...` forms, and min/ite-wrapped operands.

Triage confidence: medium.

## Notes

Overlaps with checked-mul-monotone-uint256 (monotonic_product.rs).
