# ceilDiv vs. product: "affordable withdraw" proof times out

## Property

`src/ScaledVault.sol` stores balances scaled down by a liquidity index (Aave aToken style). A
withdrawal of `assets` burns `ceilDiv(assets * RAY, liquidityIndex)` scaled units (OpenZeppelin v5
`Math.ceilDiv` shape: `a == 0 ? 0 : (a - 1) / b + 1`) and reverts with `InsufficientBalance` if
that exceeds the balance.

`test/ScaledVault.t.sol::prove_withdraw_affordable` assumes the balance is worth enough,
`balance * index >= assets * RAY` (product guarded by an OpenZeppelin-style `tryMul`), and proves
`withdraw` succeeds with `scaled <= balance`.

It is true: with `A = assets * RAY > 0` and `balance * index >= A` (no overflow),
`balance >= A / index` as a real number, so `balance >= ceil(A / index) = (A - 1) / index + 1`.

## Command

```sh
forge test --symbolic
```

## Observed (nightly 906c77020, `forge 1.10.2-nightly`)

```
[FAIL: incomplete symbolic execution (Timeout): symbolic execution timeout exceeded (30s)] prove_withdraw_affordable(address,uint256) (paths: 29, queries: 40, smt: 1, sat: 275 (364 cached), models: 0 (0 cached), hard-arith: 5, solver: 30035ms)
```

With open PRs #18936 and #18970 applied: identical (`solver: 30043ms`).

## Where the time goes

One z3 call (`smt: 1`) uses the whole 30 s budget. `hard-query.smt2` is that query (dumped with
`--symbolic-dump-smt`), the feasibility of the `InsufficientBalance` revert branch:

```
A := assets * 1e27,  P := balance * index
A != 0, index != 0, balance != 0, assets <= max / 1e27
index == P / balance                       ; tryMul no-overflow guard
!(P < A)                                   ; balance is worth enough
balance < (A - 1) / index + 1              ; ceilDiv(A, index) > balance  (the revert branch)
```

It is unsat (see above), but z3 does not finish: standalone, without the timeout, still `timeout`
after 120 s. Three 256-bit variables suffice.

## Ingredients

Necessary: rounding **up** (`ceilDiv`). With floor division (`assets * RAY / liquidityIndex`) the
test passes in 0 ms (no SMT query) because the existing monotonic/rounding rules close it. Not
necessary: the `RAY` scaling (`ceilDiv(assets, index)` with `balance * index >= assets` also times
out), the shape of the overflow guard (`balance <= max / index` instead of `tryMul` also times out).

## Engine code path

`crates/evm/symbolic/src/runtime/solver/mod.rs` branch feasibility → `reasoning/monotonic_product.rs`
(`product_monotonic_unsat_normalized`) does not derive the contradiction; the ceil-div helpers
in `normalize/rounding.rs` (`ceil_div_operands`) recognise `(n - 1) / d + 1` but no rule relates a
ceiling quotient to a non-wrapping product `x * d >= n`. The hard-arith witness search finds no
model (there is none) and the query falls through to z3, which hits the deadline.

## Suggested fix

Add the rule `x * d >= n  ∧  x * d does not wrap  ∧  d != 0   =>   x >= ceilDiv(n, d)` (equivalently,
`x < ceilDiv(n, d) => x * d < n`) to the monotonic product reasoning, recognising both the
`(n - 1) / d + 1` and `(n + d - 1) / d` forms and the `n == 0 ? 0 : ...` selector, so the revert
branch is refuted without z3.
