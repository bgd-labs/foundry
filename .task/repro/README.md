# Overflow branch of `repay * fee` after `repay = debt * BPS / (BPS + fee)` is not refuted

## Property

```solidity
repay = grossAmount * BPS / (BPS + feeBps);   // uint16 fee
if (repay >= repayCap) repay = repayCap;               // only in check_split
fee = repay * feeBps / BPS;                    // checked multiplication
```

Arithmetic panics are reverts, not failures, under `forge test --symbolic` (a plain
`check_` returning `a * 3` passes), so these `check_` tests have no failing path. The engine still
has to decide whether the `repay * feeBps` overflow branch is reachable. It is not: once
`grossAmount * BPS` fits, `repay <= grossAmount * BPS / (BPS + fee)`, so
`repay * fee <= repay * (BPS + fee) <= grossAmount * BPS < 2**256`. Expected: both tests PASS.

## Command

```sh
forge test --symbolic
```

(solc 0.8.30, legacy codegen, optimizer on.)

## Observed on nightly 906c77020

```
[FAIL: incomplete symbolic execution (Timeout): solver returned unknown] check_splitUncapped(uint256,uint16) (paths: 2, queries: 7, smt: 1, sat: 11 (5 cached), models: 0 (0 cached), hard-arith: 0, solver: 30050ms)
[FAIL: incomplete symbolic execution (Timeout): symbolic execution timeout exceeded (30s)] check_split(uint256,uint256,uint16) (paths: 3, queries: 11, smt: 1, sat: 15 (5 cached), models: 0 (0 cached), hard-arith: 2, solver: 30051ms)
```

## With open PRs #18936 + #18970

Unchanged.

## The queries that time out

`check_split` (debt = calldata_0, repayCap = calldata_1, fee = calldata_2), on the capped branch:

```
(assert (not (bvult (bvudiv (bvmul calldata_0 10000) (bvadd calldata_2 10000)) calldata_1)))  ; repay >= repayCap
(assert (bvult calldata_2 65536))
(assert (= (bvor (ite (= calldata_1 0) 1 0)
                 (ite (= calldata_2 (ite (= calldata_1 0) 0 (bvudiv (bvmul calldata_2 calldata_1) calldata_1))) 1 0)) 0))
                                                                     ; repayCap * fee overflows
(assert (bvule calldata_0 (MAX / 10000)))                            ; debt * BPS did not overflow
```

`check_splitUncapped` has the same overflow guard on `q * fee` with `q = (debt * 10000) / (fee + 10000)`,
and the zero test `q == 0` is already rewritten to `debt * 10000 < fee + 10000`:

```
(define-fun __sym_bool_3 () Bool (not (and (not (= d 0)) (not (= d 0)) (not (bvult n d)))))   ; "q == 0"
(assert (= (bvor (ite (= (ite __sym_bool_3 0 (bvudiv (bvmul fee q) q)) fee) 1 0) (ite __sym_bool_3 1 0)) 0))
```

Both are UNSAT, but Z3 cannot decide them in 30s.

## Necessary ingredients

- A symbolic divisor `BPS + fee` and a symbolic multiplier `fee`, with `fee` wide enough that
  interval bounds do not settle it: a `uint16` fee times out, a `uint8` fee passes (`MAX/10000 * 255`
  fits), a constant fee passes.
- A full-width `grossAmount`.
- For `check_split`: the multiplied value is only bounded by the quotient through an order fact
  (`repayCap <= repay`), not syntactically equal to it.

## Suspected engine path

`ConstraintContext::mul_cannot_overflow_256` (`crates/evm/symbolic/src/runtime/solver/normalize/mod.rs`)
proves `a * k` cannot wrap from (1) a recorded checked-mul guard, (2) `factor_within_divisor`: `a`
is literally `n / d` and `k <= d`, or (3) interval bounds. For `check_split` the multiplier is
`repayCap`, which is only `<= n / d` through the path constraint, so (2) does not apply, and (3) fails
for a 16-bit fee. Nothing chains the order fact `a <= n / d` with `k <= d` and `n` not wrapping. For
`check_splitUncapped`, (2) should apply, but the overflow guard is not recognised as a checked-mul
guard: its zero test for `q` has been normalised to `n < d`, which
`checked_quotient_factors`/`zero_check_for_operand` do not accept as a zero check of `q = n / d`, so
the branch reaches Z3 without the specialist rule seeing it.

## Suggested fix direction

Teach the overflow / monotonic reasoning a quotient-bound rule: if the path implies
`a <= n / d` (directly or through an order fact), `k <= d` (here `fee <= fee + 10000` without
wrapping) and `n` is a non-wrapping word, then `a * k <= n` cannot wrap. Use it both in
`mul_cannot_overflow_256` and when refuting the `x == 0 || x*k/x == k` overflow branch. Also accept
`n < d` as an equivalent zero test for `n / d` in the checked-mul guard matcher.
