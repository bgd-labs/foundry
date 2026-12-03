# Checked-product monotonicity with full-width factors is not proved

## Property

`CollateralVault.positionValue(owner) = balanceOf[owner] * price / 1e18` (and the collateral-factor
`riskAdjustedValue`) must be monotone in the balance: if `balanceOf[less] <= balanceOf[more]` and
both calls succeed, `positionValue(less) <= positionValue(more)`.

The smallest form is `prove_checkedProduct_monotone`:

```solidity
vm.assume(x <= y);
uint256 a = x * p; // checked
uint256 b = y * p; // checked
assert(a <= b);
```

On every path that reaches the assertion both Solidity 0.8 checked multiplications succeeded, so
`x * p` and `y * p` are exact, and `x <= y` implies `x * p <= y * p`. The property is true;
all three tests should PASS.

## Command

```sh
forge test --symbolic
```

(solc 0.8.30, legacy codegen, optimizer on; settings in `foundry.toml`. Default symbolic timeout,
30s per query.)

## Observed on nightly 906c77020

```
[FAIL: incomplete symbolic execution (Timeout): solver returned unknown] prove_checkedProduct_monotone(uint256,uint256,uint256) (paths: 3, queries: 8, smt: 1, sat: 8 (0 cached), models: 0 (0 cached), hard-arith: 1, solver: 30121ms)
[FAIL: incomplete symbolic execution (Timeout): solver returned unknown] prove_riskAdjustedValue_monotone(address,address) (paths: 2, queries: 16, smt: 1, sat: 34 (41 cached), models: 0 (0 cached), hard-arith: 2, solver: 30153ms)
[FAIL: incomplete symbolic execution (Timeout): solver returned unknown] prove_positionValue_monotone(address,address) (paths: 2, queries: 16, smt: 1, sat: 26 (36 cached), models: 0 (0 cached), hard-arith: 1, solver: 30148ms)
```

## With open PRs #18936 (storage-read consistency) + #18970 (merge pure branch diamonds)

No fix. `prove_checkedProduct_monotone` is unchanged; the two vault tests now stop with
`symbolic execution timeout exceeded (30s)` instead of `solver returned unknown` (same single
SMT query running into the 30s budget).

## The query that times out

`--symbolic-dump-smt` for `prove_checkedProduct_monotone` (x = calldata_0, y = calldata_1,
p = calldata_2):

```
(define-fun __sym_expr_0 () (_ BitVec 256) (bvmul calldata_2 calldata_1))   ; y * p
(define-fun __sym_expr_1 () (_ BitVec 256) (bvmul calldata_0 calldata_2))   ; x * p
(assert (not (bvult calldata_1 calldata_0)))                                 ; x <= y
(assert (bvult __sym_expr_0 __sym_expr_1))                                   ; y*p < x*p (negated assertion)
(assert (not (= (bvor (ite (= calldata_2 (ite (= calldata_0 0) 0 (bvudiv __sym_expr_1 calldata_0))) 1 0)
                      (ite (= calldata_0 0) 1 0)) 0)))                       ; x*p did not overflow
(assert (not (= (bvor (ite (= calldata_1 0) 1 0)
                      (ite (= calldata_2 (ite (= calldata_1 0) 0 (bvudiv __sym_expr_0 calldata_1))) 1 0)) 0)))
                                                                             ; y*p did not overflow
(check-sat)
```

This is UNSAT, but a 256-bit nonlinear bit-vector query that Z3 cannot decide in 30s.

## Necessary ingredients (each removal makes the test PASS or changes the failure)

- Full-width factors. With `uint128` inputs widened to `uint256` the test passes instantly:
  interval analysis alone proves neither product wraps. A `uint64` `p` with full-width `x, y` still
  times out.
- Two products sharing a factor and ordered by the other factor (`x <= y`).
- The non-overflow knowledge must come from the checked-mul guards (`x == 0 || (x*p)/x == p`). A
  Solmate-style `require(p == 0 || y <= type(uint256).max / p)` guard plus `unchecked` products
  also times out.
- Storage, external calls and the `/ 1e18` and `* collateralFactorBps / BPS` scaling are not needed; they only
  make the realistic tests.

## Suspected engine path

The solver pre-check `product_monotonic_unsat_normalized`
(`crates/evm/symbolic/src/runtime/solver/reasoning/monotonic_product.rs`, called from
`is_sat_normalized` in `runtime/solver/mod.rs` right after `constraints_are_directly_unsat`)
already has the rule for this: `reversed_strict_comparison(y*p < x*p)` → `chained_less_or_equal(x*p,
y*p)` → `expr_less_or_equal` on two products, which requires
`bounds.mul_cannot_overflow_256(x, p) && bounds.mul_cannot_overflow_256(y, p)` and then
`product_less_or_equal_known` (`x <= y`, `p <= p`).

`bounds` is built with `ConstraintContext::new(constraints)` → `from_constraints`, which never calls
`record_non_wrapping_product`; the only caller of that method is `ConstraintContext::for_rewrite`
(`runtime/solver/normalize/mod.rs`). So the checked-mul guards that are still present in the query
are never turned into `non_wrapping_products` facts for the monotonic check, `mul_cannot_overflow_256`
falls back to interval bounds (which fail for full-width words), the rule does not fire, and the
query goes to Z3.

## Suggested fix direction

In `product_monotonic_unsat_normalized` (or a dedicated `ConstraintContext` constructor for
unsat-only reasoning) record the non-wrapping products of every retained guard, like `for_rewrite`
does, including the derived case "`x <= y` and `y * p` does not wrap ⇒ `x * p` does not wrap".
This is sound for an UNSAT proof because the guards stay in the conjunction and are not removed.
A focused regression test is `prove_checkedProduct_monotone` above.
