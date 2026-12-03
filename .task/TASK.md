# AccessManager-style cancel: independent role-check diamonds over arbitrary storage multiply paths past max_paths and then max_solver_queries

Issue `role-guard-cancel-paths` · branch `symbolic/role-guard-cancel-paths` on bgd-labs/foundry · board channel `foundry/symbolic` (process: thread #11).

Everything for this issue lives in `.task/` on this branch: this brief, the public reproduction (`.task/repro/`), the plan (`.task/PLAN.md`) and the reviews (`.task/REVIEW-r<N>.md`). `.task/` never goes into the upstream PR.

## Reproduce

```
cargo build --release -p forge --bin forge
cd .task/repro && ../../target/release/forge test --symbolic
```
(or any forge built from this branch; `.task/repro/README.md` has details.)

**Observed on master 906c77020:**
prove_cancel_byParentGuardian: [FAIL: incomplete symbolic execution (Stuck): unsupported symbolic execution feature: symbolic path limit exceeded] (paths: 1018, queries: 192, smt: 7, ...). prove_cancel_revertUnauthorized: [FAIL: ... (Stuck): symbolic path limit exceeded (1024)] (paths: 1024, queries: 4129, smt: 255, ...). prove_cancel_iffAuthorized: [FAIL: ... (Stuck): symbolic path limit exceeded (1024)] (paths: 1024, queries: 1079, ...). Nightly with unlimited budgets did not finish within 450 s.

**With open PRs #18936 + #18970:** byParentGuardian PASS (paths 686, queries 886). revertUnauthorized PASS (paths 444, queries 666). iffAuthorized still fails: [FAIL: ... (Stuck): symbolic path limit exceeded (1024)] (paths: 1024, queries: 2524, smt: 2023, ...). With --symbolic-max-paths 100000 --symbolic-max-solver-queries 1000000 --symbolic-timeout 0, iffAuthorized passes in 74 s with paths 2566 and queries 10780. Lifting only the path limit would therefore hit the default 10000 solver-query limit next.

## What it is

A compact OpenZeppelin-AccessManager-like Manager covers roles with admin and guardian, target-function roles, member delays (packed Delay with getFull), scheduled operations, and cancel with _canCancel/_getAdminRestrictions. It adds one extension: a target's open parent's role guardian may also cancel. The manager starts from vm.setArbitraryStorage. Three true properties (cancel by the parent guardian; unauthorized cancel reverts with UnauthorizedCancel; cancel succeeds iff authorized) fail on path or query budgets. The cause is that _canCancel performs 3-4 hasRole checks on unrelated symbolic role ids. Each check runs through short-circuit diamonds (since != 0 && since <= now, isAdmin || isGuardian, roleId == PUBLIC_ROLE, parent == 0 || closed) and a dead delay computation (getFull's effect <= now ternary). Both arms of each lead to the same outcome. The test re-derives the same predicates. Ablations: removing the delay computation, the admin-restriction branch or the parent extension alone does not fix it. A proxy and namespaced storage are not needed.

## Suspected root cause (from triage, verify it)

Path explosion from sequences of independent boolean diamonds, plus discarded computations, inside a nested call over arbitrary storage. Neither reconverging states nor callee outcomes that differ only in path condition get merged. All of them are charged to max_paths: CallPathBudget::External in executor/mod.rs on nightly ('unsupported ... path limit exceeded', paths 1018), and the top-level loop in executor/run.rs ~l.447-465. Every resulting path re-issues solver checks, so with a larger path budget the max_solver_queries limit (runtime.rs ~l.132) is hit instead. #18970's pure-diamond merge removes enough forks for two of the three properties but not the combined one.

## Suggested fix direction (not binding)

Generalise the #18970 diamond merge to diamonds that join with different stack values (ite-merge) and to arms that call view or pure internal functions whose result is dead or boolean. Merge callee return states with equal status, return data and storage writes by disjoining their path conditions. Avoid re-forking in the caller on conditions already decided by the callee's path condition.

Triage confidence: high.

## Notes

Open PR #18970 (merge pure branch diamonds, sakulstra/foundry:perf/symbolic-merge-pure-diamonds) already fixes 2 of the 3 properties. Analyze on this branch with #18970 merged in, and build the fix on top of it (or on master once it is merged). Overlaps with decimal-pack-loop-paths and wrapped-vault-redeem-paths (path merging in the executor): check their branches and avoid conflicting designs.
