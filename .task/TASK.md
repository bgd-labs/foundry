# Overflow branch of `repay * feeBps` after `repay = gross * BPS / (BPS + feeBps)` is not refuted (uint16 fee)

Issue `bps-quotient-bounds-checked-mul` · branch `symbolic/bps-quotient-bounds-checked-mul` on bgd-labs/foundry · board channel `foundry/symbolic` (process: thread #11).

Everything for this issue lives in `.task/` on this branch: this brief, the public reproduction (`.task/repro/`), the plan (`.task/PLAN.md`) and the reviews (`.task/REVIEW-r<N>.md`). `.task/` never goes into the upstream PR.

## Reproduce

```
cargo build --release -p forge --bin forge
cd .task/repro && ../../target/release/forge test --symbolic
```
(or any forge built from this branch; `.task/repro/README.md` has details.)

**Observed on master 906c77020:**
Both FAIL: [FAIL: incomplete symbolic execution (Timeout): solver returned unknown] check_splitUncapped(uint256,uint16) (paths: 2, queries: 7, smt: 1, sat: 11 (5 cached), models: 0 (0 cached), hard-arith: 0, solver: 30052ms); [FAIL: incomplete symbolic execution (Timeout): symbolic execution timeout exceeded (30s)] check_split(uint256,uint256,uint16) (paths: 3, queries: 11, smt: 1, sat: 15 (5 cached), models: 0 (0 cached), hard-arith: 2, solver: 30050ms)

**With open PRs #18936 + #18970:** Unchanged: same failure reasons and counters on both tests.

## What it is

Basis-point fee split: `repay = grossAmount * BPS / (BPS + feeBps); if (repay >= repayCap) repay = repayCap; fee = repay * feeBps / BPS;` with a uint16 fee. Arithmetic panics are reverts under --symbolic, so the tests have no failing path. The engine still has to decide whether the checked `repay * feeBps` overflow branch is reachable. It is not: repay <= gross*BPS/(BPS+fee) implies repay*fee <= gross*BPS < 2^256. Z3 cannot refute it in 30s. Necessary ingredients: a symbolic divisor BPS+fee and a multiplier fee wide enough that intervals do not settle it (a uint8 fee or a constant fee passes), and a full-width gross amount. For the capped variant, the multiplied value is bounded by the quotient only through the order fact repayCap <= quotient.

## Suspected root cause (from triage, verify it)

ConstraintContext::mul_cannot_overflow_256 (runtime/solver/normalize/mod.rs) proves a*k does not wrap only from (1) a recorded checked-mul guard, (2) factor_within_divisor, when a is literally n/d and k <= d, or (3) interval bounds. In the capped case the multiplier is repayCap, which is bounded by n/d only through a path constraint, so (2) does not apply and (3) fails for a 16-bit fee. Nothing chains a <= n/d with k <= d and non-wrapping n. In the uncapped case (2) should apply, but the overflow guard is not recognised: the zero test of q = n/d has been normalised to `n < d`, which checked_quotient_factors / zero_check_for_operand do not accept. So the branch reaches Z3 without the specialist rule seeing it.

## Suggested fix direction (not binding)

Add a quotient-bound rule to the overflow reasoning: if the path implies a <= n/d (directly or through an order fact), k <= d (here fee <= fee+10000 without wrap), and n does not wrap, then a*k <= n cannot wrap. Use it in mul_cannot_overflow_256 and when refuting the `x==0 || x*k/x==k` overflow branch. Also accept `n < d` as an equivalent zero test for n/d in the checked-mul guard matcher.

Triage confidence: medium.

## Notes

Overlaps with checked-mul-monotone-uint256 (both need non-wrapping product facts in ConstraintContext); check its branch first and reuse its helper if it lands first.
