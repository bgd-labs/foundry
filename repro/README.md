# mulDiv wide-product branch: `q == 0` feasibility query times out

## Property

`src/FullMath.sol` is the usual 512-bit "phantom overflow" `mulDiv(x, y, d)` (same algorithm as
OpenZeppelin `Math.mulDiv` / Uniswap `FullMath`). `src/Vault.sol` uses it for an ERC4626-style
`convertToAssets(shares) = mulDiv(shares, totalAssets + 1, totalSupply + 1)`.

Two tests, both should be proved:

- `test/MulDivZeroBranch.t.sol::prove_convertToAssets_zeroBranch`: no storage, no calls. It only
  branches on `assets == 0` (the first line of OpenZeppelin `tryMul`). The assertion is trivially
  true; the test exists to make the engine decide the feasibility of that branch.
- `test/CollateralPool.t.sol::prove_release_aboveMinimum`: a realistic collateral flow. Shares are
  valued as `convertToAssets(shares) * price / 1e18`; the test guards the price product with a
  `tryMul` and proves that releasing shares from a position that stays above the minimum value
  succeeds and updates the locked balance.

## Command

```sh
forge test --symbolic
# smallest case only:
forge test --symbolic --mt prove_convertToAssets_zeroBranch
```

## Observed (nightly 906c77020, `forge 1.10.2-nightly`)

```
[FAIL: incomplete symbolic execution (Timeout): solver returned unknown] prove_convertToAssets_zeroBranch(uint256,uint256,uint256) (paths: 6, queries: 15, smt: 1, sat: 15 (2 cached), models: 0 (0 cached), hard-arith: 5, solver: 30097ms)
[FAIL: incomplete symbolic execution (Timeout): symbolic execution timeout exceeded (30s)] prove_release_aboveMinimum(address,uint256) (paths: 36, queries: 53, smt: 1, sat: 747 (846 cached), models: 0 (0 cached), hard-arith: 13, solver: 30091ms)
```

With open PRs #18936 (storage-read consistency) and #18970 (merge pure branch diamonds) applied on
top: identical output, same counters (solver 30091ms / 30086ms). Neither PR touches this.

## Where the time goes

All of it is one z3 call (`smt: 1`, `solver: ~30000ms`), the 30 s per-query timeout. Rust time is
negligible. `hard-query.smt2` is that query, dumped with `--symbolic-dump-smt` from the small test:

```
mul_high(shares, ta + 1) != 0          ; the mulDiv "prod1 != 0" (wide) branch
mul_high(shares, ta + 1) <  ts + 1     ; mulDiv's own overflow guard
ta, ts <= 2**256 - 2                   ; from checked "+ 1"
mul_div(shares, ta + 1, ts + 1) == 0   ; the branch being tested
```

It is **unsat**, for a one-line reason: `mul_high(a, b) != 0` means `a * b >= 2**256 > d` for
every 256-bit `d`, so `floor(a * b / d) >= 1`. Plain z3 4.x cannot show it: the query is encoded
as a 512-bit `bvmul` plus 512-bit `bvudiv` over zero-extended operands, and bit-blasting that does
not finish (standalone `z3 hard-query.smt2` without the timeout: still `timeout` after 120 s). In
the bigger test the same shape shows up under the realistic flow (`totalSupply`/`totalAssets`
from arbitrary storage, `locked - shares` as the first operand), where z3 needs ~75 s to return
unsat on its own.

## Ingredients

Necessary: the OpenZeppelin-style `mulDiv` (lifted by the engine into `mul_div`/`mul_high`), and
a branch on the quotient being zero that is explored while the wide (`mul_high != 0`) path is
live. In real code this branch comes from `tryMul(assets, price)` (`if (a == 0)`), from
Solidity's checked `assets * price`, or from `if (assets == 0) revert ...`.

Not necessary (each removed separately in `prove_release_aboveMinimum`, still times out): the
external call to the pool, the price oracle (constant price), `tryMul` in the test (checked
multiplication instead; reports "solver returned unknown"), arbitrary storage. Replacing `mulDiv` by
plain `shares * (ta + 1) / (ts + 1)` also times out, but through different (non-512-bit) queries.

## Engine code path

- `crates/evm/symbolic/src/runtime/solver/normalize/mul_div.rs` (`full_mul_div_operands`,
  `ConstraintContext::full_mul_div`) recognises the library and rewrites the quotient into
  `SymTernOp::MulDiv`, with `SymBinOp::MulHigh` for the high word.
- `crates/evm/symbolic/src/runtime/solver/smt/mod.rs` (`write_wide_modular_arithmetic` and the
  512-bit `MulHigh` writer) emits these as `(_ extract 511 256) (bvmul (zero_extend ..))` and
  `(bvudiv (bvmul (zero_extend ..)) (zero_extend ..))`.
- `crates/evm/symbolic/src/runtime/solver/mod.rs` branch feasibility: the hard-arithmetic witness
  search (`hard_arith_fallback_witness`) cannot find a model (there is none), the
  `reasoning/monotonic_product.rs` facts have no rule relating `mul_high != 0` to `mul_div >= 1`,
  so the query goes to z3 and returns unknown / hits the deadline.

## Suggested fix

Add the interval facts that hold for `mul_div`/`mul_high` before calling the solver, e.g.

- `mul_high(a, b) != 0  ∧  mul_high(a, b) < d   =>   mul_div(a, b, d) >= 1` (indeed `>= 2**256 / d`),
- `mul_div(a, b, d) == 0  <=>  mul_high(a, b) == 0 ∧ a * b < d` (for `d != 0`),

so that `q == 0` on the wide path is refuted syntactically, as `monotonic_product` already does for
256-bit products. More generally, a cheaper encoding of the 512-bit quotient for z3 (e.g. asserting
`q * d <= a * b < (q + 1) * d` in 512 bits instead of `bvudiv`) would help every query of this shape.
