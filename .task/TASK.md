# Branchless Math.max over a value divided by 10**decimals (symbolic uint8) is not folded; Z3 times out

Issue `branchless-max-over-pow10-decimals` · branch `symbolic/branchless-max-over-pow10-decimals` on bgd-labs/foundry · board channel `foundry/symbolic` (process: thread #11).

Everything for this issue lives in `.task/` on this branch: this brief, the public reproduction (`.task/repro/`), the plan (`.task/PLAN.md`) and the reviews (`.task/REVIEW-r<N>.md`). `.task/` never goes into the upstream PR.

## Reproduce

```
cargo build --release -p forge --bin forge
cd .task/repro && ../../target/release/forge test --symbolic
```
(or any forge built from this branch; `.task/repro/README.md` has details.)

**Observed on master 906c77020:**
Both FAIL: [FAIL: incomplete symbolic execution (Timeout): solver returned unknown] prove_maxOfScaledValue(uint256,uint256,uint8) (paths: 3, queries: 10, smt: 1, sat: 11 (3 cached), models: 0 (0 cached), hard-arith: 0, solver: 30084ms); prove_claimable_coversValue(address) (paths: 3, queries: 10, smt: 1, sat: 17 (12 cached), hard-arith: 0, solver: 30082ms)

**With open PRs #18936 + #18970:** Unchanged: same failure reason and counters on both tests.

## What it is

`v = amount * price / 10 ** decimals; assert(Math.max(v, 2) >= v)` where Math.max is the OpenZeppelin-5-style branchless ternary `b ^ ((a ^ b) * toUint(a > b))`. The property holds for every v. Under via-IR, checked `10 ** decimals` becomes a `gt(decimals,77)` panic plus EXP, and exp_word lowers it to a 78-arm ITE of powers of ten. The XOR select is then not folded to ite(c,a,b), so Z3 gets `ite(2<v, v^2, 0) ^ 2 < v` with v = (amount*price) / <78-arm ITE> and times out. Necessary ingredients: a symbolic exponent with a wide range (decimals<=18 passes), a branchless select (`v > 2 ? v : 2` passes), and a nonlinear numerator (amount / 10**dec passes, after 5s of Z3). A fixed unit 1e18 or a plain symbolic divisor passes. Legacy codegen emits a loop for 10**dec; then the pure test passes and the storage test still fails.

## Suspected root cause (from triage, verify it)

In runtime/expr/expr.rs (SymBinOp::Xor simplification), `(a^b)*bool_word(c)` becomes ite(c, a^b, 0), and xor_with_zero_ite should rewrite `b ^ ite(c, a^b, 0)` to ite(c, a, b). That rewrite is gated by duplicating_branchless_rewrite_fits, whose UnfoldedNodeCounter caps at MAX_BRANCHLESS_REWRITE_NODES = 256 distinct nodes. v contains the 78-arm power-of-ten ITE chain built by exp_word (runtime/state.rs), which alone exceeds that cap, so the rewrite is refused. Nothing later recovers the select, and the whole term goes to Z3.

## Suggested fix direction (not binding)

(a) Allow the select rewrite when its result does not grow the term. Here `2 ^ (v ^ 2)` collapses to v and nothing is duplicated after unfolding. Or count shared subterms such as the exp ITE chain once. (b) Alternatively, before calling Z3, try the query with large defined subterms abstracted to fresh variables. If that over-approximation is UNSAT, the original query is UNSAT too, and here it is UNSAT for any v. The exp_word ITE-chain size (CONCRETE_BASE_SYMBOLIC_EXPONENT_LIMIT) is the other lever.

Triage confidence: medium.
