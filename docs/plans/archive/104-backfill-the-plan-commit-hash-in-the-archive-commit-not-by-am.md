---
id: 104
title: backfill the plan commit hash in the archive commit, not by amending
status: done
blocked-by: []
priority:
goal: backfill-the-plan-commit-hash-in-the-archive-commit-not-by-am
allows-migrations: false
needs-review: none
review-required: eng
created: 2026-12-12
reviews:
  - type=eng verdict=approved date=2026-12-13 by=plan-eng-review
---

## Plain-English Summary

When mstack-run finishes a plan, it writes the work commit's hash into the
plan's notes and then amends that same commit to include the note. Amending
gives the commit a new hash, so the recorded hash always points at the
discarded pre-amend commit. 35 of the 69 archived plans carry such a dead
hash today; 046 and 058 were corrected by hand, and 047 is correct only
because its hash was written in the later archive commit instead. The outcome:
the hash in every completed plan, past and future, names a commit that is
actually on the branch.

**What changes in the code:** Step 7a stops amending the work commit. The hash
of the finished work commit is written into the plan's Implementation Notes as
part of the archive commit that already follows it, and the guardrail that
sanctions the one amend goes away. A separate commit corrects the 35 dead
hashes.

## Requirements

Anyone reading a completed plan (Matthew, `mstack-wrap-up`, a later
`/mstack-run` worker tracing a regression per
`references/final-validation.md`) follows its `**Commit:**` line to the work
it shipped, and today that hash names a commit that is not on the branch.
Measured 2026-12-13 over the 69 archived plans: 35 carry a `**Commit:**`
hash that `git merge-base --is-ancestor <hash> HEAD` rejects, 4 carry a live
hash (025; 046 and 058, corrected by hand; 047, written in its archive
commit), and 30 predate the line [measured]. The cause is Step 7a step 6
(`skills/mstack-run/SKILL.md:1130-1140`): it writes `git rev-parse --short
HEAD` into the plan, then `git commit --amend --no-edit`, which replaces that
commit with a new one. Every `**Commit:**` hash, past and future, must be an
ancestor of `HEAD`.

Acceptance criteria:

- [ ] Step 7a never amends. The work commit (step 5) is final when made;
      neither `--amend` nor "after the amend" remains in
      `skills/mstack-run/SKILL.md` (lines 77, 915, 920, 1139, 1142) or
      `docs/rules/completion-requires-work-committed.md` (line 37), and
      `rev-parse --short HEAD` is gone from SKILL.md.
- [ ] The guardrail at SKILL.md:75-78 reads exactly: "**Never rebase or
      amend any commit.** Each iteration makes forward commits only."
- [ ] The `**Commit:**` line is written once, in the archive commit (step
      8), naming the work commit read from git at that point, not from shell
      state, because Step 7a's steps run as separate processes
      (`docs/rules/completion-requires-work-committed.md`, "shell state does
      not survive to Step 7a"). A re-run of step 8 never writes a second line.
- [ ] The work commit's plan file carries no placeholder: step 4's template
      drops the `**Commit:**` line and its "write a placeholder" paragraph
      (SKILL.md:1094-1101).
- [ ] SKILL.md:995 says "do not run the Step 5 commit" (step 6 no longer
      commits).
- [ ] `test_paperclip_lifecycle_characterization.py` stops pinning the amend
      (lines 91-95): `complete_before_archive` makes the work commit only,
      the success test appends the `**Commit:**` line as part of the
      `fixture archive` commit (line 110), and asserts that the hash in the
      archived file is an ancestor of `HEAD`.
- [ ] The pre-commit hook accepts an archive commit that renames the plan
      into `archive/` and appends the `**Commit:**` line: a new case in
      `waiver-smoke.sh` section 7 (lines 331-345), and the existing reject
      case for a waiver edit during the rename still fails.
- [ ] The 35 dead hashes in `docs/plans/archive/` are replaced with the real
      ones from the table in Design, in one commit that changes only the
      hash token on each `**Commit:**` line. Afterwards every archived
      `**Commit:**` hash is an ancestor of `HEAD`.
- [ ] `CHANGELOG.md` records the change under Unreleased.

## Design

**One write, in the commit that already follows.** Step 8 already commits a
change to the plan file (the `git mv` into `archive/`), and plan 047's archive
commit `7c8f852` already did this by hand: it replaced `**Commit:** PENDING`
with `a648967` during the rename [measured, `git show 7c8f852`]. The hook
treats the renamed path as a done transition with no `HEAD` blob, the same
branch a plain `git mv` takes (review-gate.sh:1052-1071), and one appended
line keeps the rename far above git's `-M` threshold. No new commit, no new
script.

**Which commit the line names.** In step 8, before `git mv`:

```bash
WORK_LINE="$(git log -1 --format='`%h` - `%s`' -- "$NEXT")"
```

That is the step 5 work commit: the plan claim (SKILL.md:582-590) is the only
earlier commit touching the plan, step 5 stages it (if it forgot, 6b halts on
the dirty plan file), and steps 6b and 7 commit nothing. Reading by path,
not `HEAD`, survives a new shell and any unrelated commit landing between
steps 5 and 8. `%h` is git's unique abbreviation, matching today's `--short`.
A 6b recovery commit must not touch `$NEXT`, or the line would name it; step
6b's halt text says so.

**Where and how the line goes.** Implementation Notes is the plan's last
section (step 4 appends it after the last existing section), so step 8
appends after `git mv`:

```bash
ARCHIVED="$(dirname "$NEXT")/archive/$(basename "$NEXT")"
grep -q '^\*\*Commit:\*\*' "$ARCHIVED" \
  || printf '\n**Commit:** %s\n' "$WORK_LINE" >> "$ARCHIVED"
git add "$ARCHIVED"
```

The leading newline keeps the line out of the last bullet; `%s` keeps a `%`
in the subject literal; the `grep` guard makes a re-run after a rejected
archive commit idempotent. Step 6b's halt text says recovery re-runs all of
step 8, append included.

**Step numbering.** Step 6 becomes a one-line note that the work commit is
final and its hash is recorded in step 8; 6b keeps its number because the
rule doc and the ordering summary cite it.

**Completing this plan itself.** The orchestrator that runs plan 104 loaded
the old Step 7a. For this plan's own completion it follows the new step 6
and step 8 above (no amend), or 104 ships with a dead hash too.

**Historical repair.** An amend with `--no-edit` keeps the subject, so each
dead hash's real commit is the one commit on `HEAD` with the subject the
archived line records. Matched exactly for all 35, each unique, and each
mapped commit changes that plan's file under `docs/plans/` [measured
2026-12-13]:

| Plan | Dead | Real |
|---|---|---|
| 021 | `4608031` | `05a70c0` |
| 022 | `52e2ec3` | `32b684b` |
| 023 | `56a4202` | `1d283c3` |
| 024 | `32d65e5` | `9823b88` |
| 026 | `93d3f78` | `a066361` |
| 027 | `fe8d2b6` | `b7ef5fc` |
| 028 | `5b96654` | `32c08d8` |
| 029 | `b0b0513` | `663789e` |
| 031 | `83c3201` | `0347850` |
| 032 | `b225b89` | `7db6a7e` |
| 033 | `aed2449` | `ff8da16` |
| 034 | `ad99a33` | `eeb702b` |
| 035 | `80bb785` | `c47bc5a` |
| 036 | `8b780f4` | `2e0515a` |
| 037 | `fbb3216` | `1fe39c9` |
| 038 | `8780c98` | `18466c6` |
| 039 | `59c4ea9` | `763e4fc` |
| 040 | `70bede9` | `66901e8` |
| 041 | `0957d41` | `6ddc1db` |
| 042 | `4fb3e8d` | `5133de9` |
| 043 | `23726b5` | `8dfcb53` |
| 088 | `1a15e31` | `f3056f5` |
| 089 | `91653e2` | `53b1904` |
| 090 | `da53ac8` | `2cf5305` |
| 091 | `9d1ba65` | `4c5d378` |
| 093 | `f0d841a` | `af8678b` |
| 094 | `a150763` | `d42e8e8` |
| 095 | `c6ad174` | `db5b7db` |
| 096 | `f3988ff` | `711adf8` |
| 097 | `267518e` | `36987dc` |
| 098 | `4f41f13` | `d055070` |
| 101 | `09b194f` | `6d6b0d8` |
| 102 | `a229b3d` | `50ad3d9` |
| 105 | `4f14761` | `58b5510` |
| 106 | `c741f81` | `8e8b08e` |

The repair commit rewrites only the hash token on each plan's `**Commit:**`
line and leaves the line's format as is (some lack backticks or use an em
dash). The hook allows it: no waiver or front-matter change.

**Plan 103.** Pending plan 103 also edits Step 7a and the characterization
test. Neither blocks the other; whichever runs second edits the text as the
first left it.

**Files expected to change:**

- `skills/mstack-run/SKILL.md`: guardrail (75-78), ordering summary
  (913-922), 995, step 4 template (1094-1101), step 6 (1130-1140), step 6b
  halt text (1142-1160), step 8 (1164-1167).
- `docs/rules/completion-requires-work-committed.md`: line 37.
- `skills/mstack-run/scripts/test_paperclip_lifecycle_characterization.py`:
  drop the amend, append in the archive commit, ancestor assertion.
- `skills/mstack-run/scripts/waiver-smoke.sh`: archive case with the line.
- `docs/plans/archive/*.md`: the 35 hash corrections (separate commit).
- `CHANGELOG.md`: Unreleased entry.

**Out of scope:**

- The completion tag still points at the archive commit; its parent is the
  work commit.
- Extracting Step 7a into a script (plan 084, skipped) or a doctor check for
  dead hashes (considered in review, declined).
- Normalizing the format of old `**Commit:**` lines.
- `plan-template.md:133-141` (inside an HTML comment; describes the line
  without saying when it is written).

## Tasks

1. SKILL.md guardrail (75-78): the exact text from Requirements.
2. Step 4: drop the `**Commit:**` line from the template; one sentence saying
   step 8 appends it.
3. Step 6: replace the backfill and amend with the note that the work commit
   is final. Step 6b's halt text: recovery commits leave `$NEXT` alone, and
   recovery re-runs all of step 8.
4. Step 8: the `WORK_LINE` read, `git mv`, guarded append and `git add` from
   Design, then the archive commit with the existing message.
5. Ordering summary (913-922), SKILL.md:995, and
   `docs/rules/completion-requires-work-committed.md:37`: drop the amend.
6. `test_paperclip_lifecycle_characterization.py`: remove the amend from
   `complete_before_archive`; in `test_watched_success_archive_and_tag_order`
   append the `**Commit:**` line (via `git log -1 --format` on the plan path)
   to the archived file before the `fixture archive` commit, and assert
   `git merge-base --is-ancestor <hash> HEAD` exits 0.
7. `waiver-smoke.sh` section 7: add the accept case for a rename plus an
   appended `**Commit:**` line, run while `$PLAN` is still unarchived (after
   the existing `git reset -q --hard` at line 341 and before the plain
   `git mv` case), then `git reset -q --hard` again.
8. Commit tasks 1-7 as the work commit.
9. Historical repair, its own commit
   (`docs(plans): correct 35 dead Commit hashes in archived plans`): for
   each table row, replace the dead hash with the real one on that file's
   `**Commit:**` line only.
10. `CHANGELOG.md`: one Unreleased line in the repo's existing style (with
    the work commit).

## Verification

Checks:

- [cmd] `bash -n skills/mstack-run/scripts/waiver-smoke.sh`
- [cmd] `bash skills/mstack-run/scripts/waiver-smoke.sh`
- [cmd] `python3 -m unittest discover -s skills/mstack-run/scripts -p 'test_paperclip_lifecycle_characterization.py'`
- [cmd] `test "$(cat skills/mstack-run/SKILL.md docs/rules/completion-requires-work-committed.md skills/mstack-run/scripts/test_paperclip_lifecycle_characterization.py | grep -c -e '--amend' -e 'after the amend' -e 'rev-parse --short HEAD')" = 0`
- [cmd] `for f in docs/plans/archive/*.md; do h=$(grep -m1 '^\*\*Commit:\*\*' "$f" | grep -o '[0-9a-f]\{7,40\}' | head -1); [ -z "$h" ] || git merge-base --is-ancestor "$h" HEAD || { echo "dead: $f"; exit 1; }; done`
- [manual] The archived copy of this plan, and of the next plan completed
  after it, has a `**Commit:**` hash that `git merge-base --is-ancestor
  <hash> HEAD` accepts.

## Eng Review (2026-12-13)

### Decision ledger

| ID | Finding | Answer | Accepted scope |
|---|---|---|---|
| D1 | 35 archived plans carry a dead `**Commit:**` hash; the fix alone covers only future plans | A: repair them in this plan | Task 9 and the table in Design; all 35 matched by subject and plan path [measured] |

Corrections applied without a decision (outside voice, native reviewer; no
High findings): add the characterization test, which pins the amend (Medium);
assert the ancestor property in that test instead of grepping SKILL.md for a
string (Medium); append with `printf '\n**Commit:** %s\n'` (Low); guard the
append so a re-run of step 8 writes one line (Low); recovery commits leave
`$NEXT` alone (Low); exact guardrail text, so the negative grep cannot trip
on it (Low); SKILL.md:995 (Low); the summary's promise now holds for past
plans (Low, via D1); the new smoke case runs before the plan is archived
(Low).

Approval readiness: PASS (D1 answered by Matthew in this review).

### What already exists

- Step 8's archive commit already changes the plan file, and plan 047's
  archive commit `7c8f852` already wrote the hash there by hand.
- The pre-commit hook's done-transition branch accepts a `git mv` archive
  commit (`waiver-smoke.sh:343`); appending one line keeps the rename.
- `test_paperclip_lifecycle_characterization.py` already runs Step 7a's
  order in a disposable repo; it gains the ancestor assertion.

### NOT in scope (considered and dropped)

- A doctor check for dead hashes: after the repair and the fix, no path
  writes one.
- Moving Step 7a into a script: plan 084, skipped.

### Flow

```
step 5  git commit (work, includes Implementation Notes, no Commit line)
step 6b assert-work-committed
step 8  WORK_LINE = git log -1 --format='`%h` - `%s`' -- "$NEXT"
        git mv "$NEXT" archive/
        append "**Commit:** $WORK_LINE" unless present; git add
        git commit "chore: archive plan N (done)"   <- hook: done-transition, rename
step 9  git tag -a mstack/plan-N-done
```

## Implementation Notes

Step 7a no longer amends. The work commit is final; step 8 reads its hash by
plan path (`git log -1 -- "$NEXT"`), moves the plan into `archive/`, appends
the `**Commit:**` line if absent, and commits both in the archive commit, so
a fresh shell or a later unrelated commit cannot change the recorded hash.
The hard rule now forbids every amend. Step 6b's recovery text says what to
do when the plan file itself is stray: re-run step 5 with every missing
declared path, never commit the plan alone. `waiver-smoke.sh` and the
lifecycle characterization test cover the new flow. A separate commit
repairs the 36 archived plans whose recorded hash was the pre-amend commit
(including plan 108); every archived hash now resolves to an ancestor of
HEAD. Health gate PASS 7.0; 5/5 verification checks passed (full waiver
smoke 69/69 in the hook's WSL snapshot, section 7 natively in Git Bash,
lifecycle tests 7/7 in both). The independent reviewer found one low issue
(the 6b recovery contradiction above), fixed before commit.

- `CHANGELOG.md` (modified)
- `docs/rules/completion-requires-work-committed.md` (modified)
- `skills/mstack-run/SKILL.md` (modified)
- `skills/mstack-run/references/review-spec.md` (modified)
- `skills/mstack-run/scripts/test_paperclip_lifecycle_characterization.py` (modified)
- `skills/mstack-run/scripts/waiver-smoke.sh` (modified)

**Commit:** `5dd7028` - `fix(mstack-run): record the plan commit hash in the archive commit, not by amending`
