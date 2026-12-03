# symbolic: folded mapping slot search hits its hash cap when the whole project has many literals, so unrelated test files flip proofs to Stuck

Issue `folded-mapping-search-budget` · branch `symbolic/folded-mapping-search-budget` on bgd-labs/foundry · board channel `foundry/symbolic` (process: thread #11).

Everything for this issue lives in `.task/` on this branch: this brief, the public reproduction (`.task/repro/`), the plan (`.task/PLAN.md`) and the reviews (`.task/REVIEW-r<N>.md`). `.task/` never goes into the upstream PR.

## Reproduce

```
cargo build --release -p forge --bin forge
cd .task/repro && ../../target/release/forge test --symbolic
```
(or any forge built from this branch; `.task/repro/README.md` has details.)

**Observed on master 906c77020:**
[FAIL: incomplete symbolic execution (Stuck): unsupported symbolic execution feature: folded mapping slot search incomplete] prove_setCap_revertUnauthorized(address,uint256) (paths: 8, queries: 19, smt: 1, sat: 49 (30 cached), models: 0 (0 cached), hard-arith: 0, solver: 7ms); same for prove_transfer_revertPaused (paths: 18, queries: 36). With `--mt prove_`, which leaves the unrelated vector test file out of compilation, both PASS with the same counters.

**With open PRs #18936 + #18970:** Same output. #18936 and #18970 do not change this path: both properties still fail with 'folded mapping slot search incomplete' and identical counters.

## What it is

Two trivially true properties fail as Stuck. One is an owner check on an ERC-7201 namespaced Vault, read with vm.load. The other is a pause check on a Solmate-style ERC20 whose pause flag sits at a namespaced slot. Neither property involves a mapping. They fail only because an unrelated concrete test file is compiled with them: 150 known-answer mulDiv vectors, about 600 numeric literals. At 80 vectors both pass; at 100 or more both fail. Filtering that file out with --mt makes both pass. The other ingredients: a constant slot above 2^128 that is not a known keccak, and a contract that PUSHes that constant and whose storage layout has a two-level mapping. That contract can be the test contract itself (a ghost mapping, or forge-std's StdStorage) or the token's allowance mapping. Optimizer, the ERC-7201 annotation and setArbitraryStorage are not needed.

## Suspected root cause (from triage, verify it)

executor/opcodes.rs resolve_folded_slot runs for SLOAD/SSTORE and for vm.load/vm.store with a constant slot. It calls runtime/folded_slots.rs FoldedSlots::resolve_nested and records defer_incomplete("folded mapping slot search incomplete") when that returns false. resolve_nested walks every storage entry of every registered contract whose bytecode PUSHes the slot, not only code that runs against the accessed account. For each two-level mapping it hashes all K + K^2 key pairs (walk_mapping_slots, levels = 2). K is the contract's PUSH immediates plus executor.literals: the fuzz LiteralsDictionary built in forge multi_runner from every source compiled in this invocation. The walk stops at MAX_NESTED_MAPPING_HASHES = 1<<18, so once K reaches about 512 it hits the cap and returns false. As a result the verdict depends on project size and on --mt/--mc filtering.

## Suggested fix direction (not binding)

(1) Search only layouts of code that runs against the accessed account: its own code plus DELEGATECALL implementations. Never use the test contract's layout for vm.load(target, slot); this alone fixes the Vault case. (2) Take candidate keys from each contract's own literals and immediates, not the global compilation-wide dictionary, so a proof cannot flip when an unrelated file is compiled. (3) Make the check lazy: only search when a symbolic two-level mapping access on the same account could alias the constant slot. Or, when the budget runs out, treat that slot soundly as may-alias instead of stopping the path. Add a regression test showing that adding a literal-heavy unrelated file does not change a symbolic verdict.

Triage confidence: high.
