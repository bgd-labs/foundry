# symbolic: mulDiv wide-product branch with `q == 0` sends an unsat 512-bit query to z3 that times out

Issue `muldiv-wide-product-share-value-timeout` · branch `symbolic/muldiv-wide-product-share-value-timeout` on bgd-labs/foundry · board channel `foundry/symbolic` (process: thread #11).

Everything for this issue lives in `.task/` on this branch: this brief, the public reproduction (`.task/repro/`), the plan (`.task/PLAN.md`) and the reviews (`.task/REVIEW-r<N>.md`). `.task/` never goes into the upstream PR.

## Reproduce

```
cargo build --release -p forge --bin forge
cd .task/repro && ../../target/release/forge test --symbolic
```
(or any forge built from this branch; `.task/repro/README.md` has details.)

**Observed on master 906c77020:**
[FAIL: incomplete symbolic execution (Timeout): solver returned unknown] prove_convertToAssets_zeroBranch(uint256,uint256,uint256) (paths: 6, queries: 15, smt: 1, sat: 15 (2 cached), models: 0 (0 cached), hard-arith: 5, solver: 30097ms); [FAIL: incomplete symbolic execution (Timeout): symbolic execution timeout exceeded (30s)] prove_release_aboveMinimum(address,uint256) (paths: 36, queries: 53, smt: 1, sat: 747 (846 cached), models: 0 (0 cached), hard-arith: 13, solver: 30091ms)

**With open PRs #18936 + #18970:** Same as nightly with the same counters: zeroBranch is 'solver returned unknown' (solver 30091ms) and release_aboveMinimum hits 'symbolic execution timeout exceeded (30s)' (solver 30086ms). #18936 and #18970 do not change it.

## What it is

An OpenZeppelin-style 512-bit mulDiv used for ERC4626 convertToAssets, followed by a branch on the quotient being zero (the `a == 0` line of tryMul, checked mul, or `if (assets == 0)`). On the wide path (mul_high != 0, which mulDiv's guard keeps below d), the engine asks z3 whether mul_div(a,b,d) == 0 is feasible. The query is unsat, because mul_high != 0 means a*b >= 2^256 > d and so q >= 1. It is encoded as a 512-bit zero_extend bvmul/bvudiv, and z3 cannot decide it: standalone it still times out after 120s. The 3-variable pure test reproduces it with no storage and no calls. The realistic collateral-release flow (vault plus oracle, tryMul-guarded value check) hits the same query. All the time is one z3 call; Rust time is negligible. Ablations in the realistic test (external call, oracle, tryMul vs checked mul, arbitrary storage) still time out. The hard query is in hard-query.smt2.

## Suspected root cause (from triage, verify it)

Branch feasibility in runtime/solver/mod.rs has no syntactic rule linking SymBinOp::MulHigh and SymTernOp::MulDiv. The mulDiv lifting is in normalize/mul_div.rs (full_mul_div_operands / full_mul_div). So `mul_high(a,b) != 0 ∧ mul_high(a,b) < d ∧ mul_div(a,b,d) == 0` is not refuted. The hard-arith witness search finds no model (none exists), and the query falls through to z3. smt/mod.rs writes it as 512-bit (_ extract 511 256)(bvmul (zero_extend ..)) plus bvudiv, which bit-blasts too expensively, so z3 returns unknown or the 30s deadline expires.

## Suggested fix direction (not binding)

Add interval or monotonic facts for the wide operators before calling z3. (1) mul_high(a,b) != 0 ∧ mul_high(a,b) < d ⇒ mul_div(a,b,d) >= 1 (more precisely, mul_div >= floor(2^256 / d)). (2) For d != 0, mul_div(a,b,d) == 0 ⇔ mul_high(a,b) == 0 ∧ a*b < d. Optionally use a cheaper SMT encoding of the 512-bit quotient: assert q*d <= a*b < (q+1)*d in 512 bits instead of bvudiv.

Triage confidence: high.

## Notes

Overlaps with the other arithmetic-reasoning issues (runtime/solver).
