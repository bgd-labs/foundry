# ERC4626-style redeem through a 1:1 wrapper into an ERC20 (arbitrary storage): aliasing and branch forks exceed max_paths; nightly instead reports a spurious model

Issue `wrapped-vault-redeem-paths` · branch `symbolic/wrapped-vault-redeem-paths` on bgd-labs/foundry · board channel `foundry/symbolic` (process: thread #11).

Everything for this issue lives in `.task/` on this branch: this brief, the public reproduction (`.task/repro/`), the plan (`.task/PLAN.md`) and the reviews (`.task/REVIEW-r<N>.md`). `.task/` never goes into the upstream PR.

## Reproduce

```
cargo build --release -p forge --bin forge
cd .task/repro && ../../target/release/forge test --symbolic
```
(or any forge built from this branch; `.task/repro/README.md` has details.)

**Observed on master 906c77020:**
[FAIL: incomplete symbolic execution (Error): symbolic counterexample did not replay] prove_redeemInterest(address,uint256,address,address,address,uint32) (paths: 52, queries: 345, smt: 67, sat: 6841 (11663 cached), models: 1 (0 cached), hard-arith: 0, solver: 355ms)

**With open PRs #18936 + #18970:** [FAIL: incomplete symbolic execution (Stuck): symbolic path limit exceeded (1024)] prove_redeemInterest(address,uint256,address,address,address,uint32) (paths: 1024, queries: 5466, smt: 2904, sat: 21052 (41099 cached), models: 0 (0 cached), hard-arith: 0, solver: 13422ms). With --symbolic-max-paths 100000 --symbolic-max-solver-queries 1000000 --symbolic-timeout 0 it passes (paths 1406, queries 6566) in 19 s. With a ray rate in the wrapper it is still path limit 1024, with queries 6151 and hard-arith 2951.

## What it is

There are three OZ-style ERC20s (InterestToken, StaticWrapper 1:1, Vault), each on arbitrary storage. Vault.redeemInterest checks the withdrawal window and max, spends the allowance, burns the owner's shares, then calls wrapper.redeemInterest, which burns the vault's wrapper shares and transfers interest tokens to the receiver. The ERC4626 accounting property (holder balance, supply, backing, receiver balance, window, allowance) is true and passes on the PR build with a raised budget. Without the receiver-balance assertion it passes on both binaries at 956 paths, just under 1024. Adding it pushes the PR build to the path limit and makes nightly emit a spurious model (a storage-read consistency issue fixed by #18936). Paths come from key-equality forks on symbolic mapping reads after symbolic writes (holder/owner, receiver/wrapper, allowance), multiplied by the branches of three nested frames and the checked arithmetic in the test.

## Suspected root cause (from triage, verify it)

Mapping reads after symbolic-key writes fork on key equality instead of producing ite terms. Together with unmerged branch diamonds across three nested ERC20 frames, the path count grows multiplicatively. Every completed path, including test-level checked-arithmetic reverts, counts toward max_paths (executor/run.rs top-level loop), and each path re-issues its branch queries, which drives max_solver_queries. On nightly a separate storage-read inconsistency (#18936) produces an unreplayable model first.

## Suggested fix direction (not binding)

Model reads of m[k] after writes m[k1..kn] as an ite chain over key equalities rather than forking per equality. Merge sibling paths after diamonds that differ only in stored values. Consider not charging reverted or assume-rejected callee outcomes to max_paths. Any of these cuts the path count from ~1400 to tens.

Triage confidence: medium.

## Notes

On plain master this reports a spurious 'counterexample did not replay', which open PR #18936 (storage-read consistency, sakulstra/foundry:fix/symbolic-storage-consistency) fixes. The path-limit problem only shows with #18936 applied: analyze with #18936 (+ #18970) merged in and build on top of #18936 until it is merged. Overlaps with role-guard-cancel-paths and decimal-pack-loop-paths.
