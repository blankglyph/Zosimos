# Contributing to Zosimos

## Local checkpoints

Keep one change in progress per worktree, including its regressions and documentation. For a large run, identify independently testable changes up front. Checkpoint each as it passes review and test the combined result before closing the run.

1. **Start clean.** Inspect `git status --short --branch --untracked-files=all` and run `make check-worktree`. Record the base commit it prints. If the check fails, resume the current change or isolate independent work on a separate branch in another worktree from a verified commit. Preserve existing edits and staged work. Keep builds and test output separate.
2. **Freeze for review.** Inspect `git diff HEAD` and the full status, including new files. Save a copy of the exact source used for testing. Include every intended file with its executable mode, omit deleted paths and keep build output, private notes and Git metadata outside the copy. Pause edits during review. On HOLD, preserve the failed attempt, fix the same change and test a fresh candidate.
3. **Checkpoint a PASS.** For a review-only assignment, record the pending commit as the next action and stop before staging. Otherwise confirm the same base and a clean index with `git rev-parse HEAD` and `git diff --cached --exit-code`. Stage only the reviewed paths with `git add -- <paths>`. Run the following from the repository root against the unpacked source copy.

   ```sh
   make check-staged REVIEWED=/path/to/reviewed-source
   ```

   Inspect the path list. The check compares the entire staged snapshot with the review copy, including executable modes, and prints the verified Git tree ID. Stop on any unexpected difference and preserve both versions. If the base changed, test and review the combined result.

4. **Close the change.** Commit locally with `git commit`. Compare `git rev-parse HEAD^` with the recorded base and `git rev-parse 'HEAD^{tree}'` with the verified tree. Record the commit ID beside the test evidence. Run `make check-worktree` again and account for any leftovers before starting another change. A local checkpoint does not authorize a push, merge or release.

## Before design or implementation

Read the [project policy](docs/design/decisions.md#project-policy). **Look up the decisions before editing** for every affected subsystem, including new ones. Start from the [topic directory](docs/design/topics/README.md) and the paths that will change. For example, these queries cover the editor, storage and installation recovery.

```sh
python3 tools/decisions.py lookup user/files/saving.odin
python3 tools/decisions.py lookup topic:14 HW-16
python3 tools/decisions.py lookup Recovery
```

Selectors combine by union. A path lists direct matches in detail followed by related rules from the source area. Follow an ID with `python3 tools/decisions.py lookup 130`. Use the [index](docs/manual/17-design-decisions.md) to check the shared concerns of other callers, including older rules in other subsystems. Check unnumbered project policy and the sections within each record too. If a new area has no mapping yet, look up its dependencies and the concerns it shares before adding it.

Read applicable [architecture decisions](docs/design/decisions.md) and [hardware requirements](docs/design/hardware-profiles.md). Trace the normal caller and compare its behavior with the rule and the test. In the change description identify the IDs that constrain the work, the behavior at risk and any gap. Resolve conflicts with an accepted rule before changing that behavior. Keep tentative directions and recommendations distinct from approved choices.

Consider all [nine stakeholder groups](docs/design/decisions.md#stakeholders) for every design choice, including effects through other subsystems. For each affected group, compare options on the same task and failure. Record material differences in who can finish the work, diagnose a problem or recover. Keep predicted effects on future workflows separate from evidence for this release.

## Maintaining the map

1. Give a new rule the next stable number. Use a heading like `## 150 · Title` in the architecture records or a row like `HW-17` under hardware choices. Record the rule, reason, present scope and remaining work. Preserve superseded IDs and point to their successors.
2. Add or revise its [manual row](docs/manual/17-design-decisions.md) with status and **Touches**. Tag a concern when changing it could break the rule. Review the existing records when adding a concern to the manual and the checker's vocabulary.
3. Update [decision coverage](docs/design/coverage.md). List every material topic, including consumers, recovery and shared resources. Give concrete implementation and test file links and a specific remaining obligation or regression to protect. Use `-` in both file fields for design-only and tentative work. Keep partial or diagnostic work open until the normal journey passes.
4. For a new subsystem, add its numbered topic page and directory row using the [topic format](docs/design/topics/README.md#writing-a-topic-page). Map its source paths and assign existing rules that apply, even before it has a rule of its own. Include each new source package and any new source language in the check. Use space-separated topic numbers and paths. The generated section belongs at the end of each page.
5. Run `make index-decisions` to refresh the topic pages and inspect the diff. Run `make check-decisions`, then the [feature scenario and shared baseline](docs/manual/16-testing.md#whole-system-testing) on the same revision. Repeat lookup for any newly affected callers before review.

The checker compares the records, manual, coverage and topic directory, checks local references and package mappings, and detects stale generated sections. Tests exercise omissions and a new subsystem. These checks run with `make test` and `make test-system`. They cannot infer an unstated dependency, prove a test covers a rule or establish what someone read before editing.

## Periodic decision audits

Each week run `make audit-decisions` to review the next eight decisions across the entire project. Repeat at milestone reviews, including all decisions affected by the release. Use `python3 tools/decisions.py audit --count 16` for a larger batch. The queue selects unreviewed IDs first, then the least recently reviewed. A fresh checkout starts with all decisions due.

For each ID read the full rule and latest status. Inspect a real caller and a second subsystem sharing state or resources. Recheck [who is affected](docs/design/decisions.md#stakeholders) as callers change. Compare the normal path and a failure such as a late reply, refusal or restart against the test assertions and recorded results. For a design without a caller, check that existing contracts still permit it. Identify missing topic links, tests that miss the live path and conflicts with other decisions. Document the revision, scenario, evidence, limitations and next check. Escalate conflicts before changing an accepted rule.

Keep dated audit reports local in the ignored output directory. Use a `decision-audits/YYYY-MM-DD.md` report with one second-level heading per reviewed ID, for example `## 071 · supported`. Use `supported` for evidence within the stated scope, `gap` for missing proof, `conflict` for contradictory behavior and `deferred` for an intentionally future design. Record actual findings under each heading. Only record an ID after reviewing it. Listing the queue never grants a pass. Carry unresolved findings into the affected work and check them on the next relevant change.

## Licensing

By submitting a change you agree to license it under the terms that [LICENSING.md](LICENSING.md) gives for the files it touches. Submit only work you have the right to license. Identify any code, fonts or data that came from elsewhere, include its notice and add it to the map.

Applications build in the packages listed there under MIT or Apache-2.0. Those packages can import only one another and Odin's own libraries. Moving another package there changes its license, so it needs the agreement of everyone whose work it contains. Update the map in the same review. Samples in the manual and guides have the same terms, including any lines quoted from an MPL-2.0 file. Write new samples where you can. Quoting a file offers those lines under MIT or Apache-2.0, so it needs the same agreement. `make check-decisions` runs the [licensing check](tools/test_licensing.py).
