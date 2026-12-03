# `max(v, MIN)` over a value scaled by `10 ** decimals` is not proved

## Property

`Pool.maxClaimable(owner) = Math.max(positionValue(owner), MIN_CLAIM_VALUE)` with
`positionValue(owner) = balanceOf[owner] * price / 10 ** decimals` (`decimals` is a `uint8` in storage)
and an OpenZeppelin-5-style branchless `max`:

```solidity
function ternary(bool c, uint256 a, uint256 b) internal pure returns (uint256) {
    unchecked { return b ^ ((a ^ b) * toUint(c)); }   // toUint(c) = iszero(iszero(c))
}
function max(uint256 a, uint256 b) internal pure returns (uint256) { return ternary(a > b, a, b); }
```

The tests assert `max(v, 2) >= v`, which holds for every `v` independent of how `v` is computed.
Both tests should PASS.

## Command

```sh
forge test --symbolic
```

(solc 0.8.30, `via_ir = true`, optimizer on; settings in `foundry.toml`.)

## Observed on nightly 906c77020

```
[FAIL: incomplete symbolic execution (Timeout): solver returned unknown] prove_maxOfScaledValue(uint256,uint256,uint8) (paths: 3, queries: 10, smt: 1, sat: 11 (3 cached), models: 0 (0 cached), hard-arith: 0, solver: 30056ms)
[FAIL: incomplete symbolic execution (Timeout): solver returned unknown] prove_claimable_coversValue(address) (paths: 3, queries: 10, smt: 1, sat: 17 (12 cached), models: 0 (0 cached), hard-arith: 0, solver: 30060ms)
```

## With open PRs #18936 + #18970

Unchanged (same failure, same counters).

## The query that times out

```
(define-fun __sym_expr_0 () (_ BitVec 256) (bvmul calldata_0 calldata_1))
(define-fun __sym_expr_1 () (_ BitVec 256) (bvudiv __sym_expr_0
    (ite (= calldata_2 0) 1 (ite (= calldata_2 1) 10 (ite (= calldata_2 2) 100 ... 10**77)))))   ; v
(assert (bvult (bvxor (ite (bvult 2 __sym_expr_1) (bvxor __sym_expr_1 2) 0) 2) __sym_expr_1))  ; max(v,2) < v
(assert <checked-mul guard for amount * price>)
(assert (not (bvult 77 calldata_2)))
(check-sat)
```

The first assertion is `ite(2 < v, v, 2) < v`, false for every `v`, but it is left in XOR form, and
Z3 has to bit-blast `v` (a 256-bit product divided by a 78-arm ITE of powers of ten) together with it.

## Necessary ingredients

- A symbolic exponent with a large range. Checked `10 ** decimals` under via-IR compiles to
  `if gt(decimals, 77) panic` + `EXP`, and `exp_word` lowers it to a 78-arm ITE chain. With
  `decimals <= 18` it passes instantly. With legacy codegen solc emits a loop instead (118 paths);
  the pure test then passes, the storage test still fails.
- The branchless (XOR/multiply) select. The same property with `v > 2 ? v : 2` passes instantly.
- A nonlinear numerator. `amount / 10 ** decimals` (no multiplication) passes, after a 5s Z3 call.
- A fixed unit (`/ 1e18`) or a plain symbolic divisor (`/ unit`) passes instantly.

## Suspected engine path

`SymExpr` XOR simplification (`crates/evm/symbolic/src/runtime/expr/expr.rs`, `SymBinOp::Xor` arm)
normally folds this select: `(a ^ b) * bool_word(c)` becomes `ite(c, a ^ b, 0)`, and `xor_with_zero_ite`
turns `b ^ ite(c, a ^ b, 0)` into `ite(c, a, b)`. `xor_with_zero_ite` is gated by
`duplicating_branchless_rewrite_fits`, whose `UnfoldedNodeCounter` stops after
`MAX_BRANCHLESS_REWRITE_NODES = 256` distinct nodes. `v` contains the 78-arm power-of-ten chain built
by `exp_word` (`runtime/state.rs`), which alone has more than 256 distinct nodes, so the rewrite is
refused. Nothing later (normalization, `checked_xor_result`) recovers the select, and Z3 gets the
whole term.

## Suggested fix direction

Either (a) allow the select rewrite when the duplicated operand is the shared `base` and the
result `ite(c, a, b)` is no larger than the input (here `2 ^ (v ^ 2)` → `v`, nothing is duplicated
in the unfolded result), or count the ITE chain once as an opaque shared node; or (b) before calling
Z3, check the query with large defined subterms abstracted to fresh variables. If that
over-approximation is UNSAT, so is the original query, and this one is UNSAT for any `v`.
