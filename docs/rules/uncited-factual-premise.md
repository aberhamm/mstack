<!-- Moved verbatim from AGENTS.md (progressive disclosure). AGENTS.md keeps the must-know rules and links here. -->

# An Uncited Factual Premise Is a Finding (Rule 1, plan 088)

**The pipeline verified what a plan CITED and exempted what it ASSERTED, and
that asymmetry is backwards.** In the cctrl 051-053 batch, three plans cleared
an eng review plus a cross-model pass — 18 findings folded in, verdict "ENG
CLEARED" — while carrying two P1 defects fatal to the first real run. Both were
the batch's only uncited premises about existing code ("the picker is a modal,
so `_session_rich_state` should report `blocked-dialog`" cited nothing), and
every *cited* claim in the same plans (line refs, JSON key counts, measured
timings) had been checked. Decorating a claim with a citation ATTRACTED
verification; omitting one BOUGHT EXEMPTION.

The mechanism is `skills/mstack-run/scripts/premise-lint.sh lint <plan>`, run
per plan by `mstack-plan-doctor` Step 3.9. It classifies each acceptance
criterion in `## Requirements` into exactly one of four classes:

- **CITED-UNRESOLVED** — cites a `snake_case`/`camelCase` symbol or a
  repo-relative path that resolves nowhere in the working tree and that no plan
  declares it will create. Exit `EXIT_PREMISE_UNCITED` (37).
- **UNCITED** — carries a premise signal about existing code and cites nothing.
- **CITED-OK** — every citation resolves, or is a declared forward reference.
- **NO-PREMISE** — asserts nothing about existing code.

**The calibration is the design, and it splits on PROVABILITY.** This repo has
already shipped an over-blocking lint once — `verify-lint.sh` conflated PENDING
with BROKEN and flagged six well-formed plans as dead. So CITED-UNRESOLVED
blocks *in the script* (it is provable from the repo), while UNCITED never sets
the exit code: the script reports it and **plan-doctor's Step 4b** makes it
blocking only after its own auto-fix round fails, the same discipline Step 3.5
applies to a GENUINE adversarial-audit finding. Resolving an UNCITED means
adding the real citation or rewriting the AC to assert nothing about existing
code — deleting the signal word is not a resolution.

Two things the search surface must keep, because dropping either kills the
check silently:

- The surface is git's view of the working tree (`ls-files` ∪ `ls-files
  --others --exclude-standard`), tracked AND untracked — plan 043's rule, same
  reason: a plan authored in the session that created a file must see it.
- **Symbol content search EXCLUDES `docs/plans/` (and its `archive/`).** The
  symbol is being read out of a plan file, so a repo-wide content search finds
  it in the very plan under lint and *every* citation self-resolves —
  CITED-UNRESOLVED becomes unreachable by construction, which is the plan-045
  failure mode where a check that cannot fail looks exactly like one that
  passes. Path citations keep the full surface, plan files included: a path
  that exists is evidence regardless of directory. `premise-lint-smoke.sh` case
  2 fails if the exclusion is dropped.

**NOT EVERY BACKTICKED TOKEN IS A CITATION, and the evidence for that was
measured after shipping, not designed in.** A sweep of all 14 pending plans on
this repo's live backlog fired the blocking class 4 times, and **all four were
false positives — a 100% false-positive rate**, the same profile the Rule 3
tiering was built to remove. Nothing was cited wrong in any of them; the tokens
had never been citations:

- plan 068 AC3 flagged `if/fi` — a shell keyword pair named in prose.
- plan 068 AC4 flagged `tests/test_x.py` and `other/tests/test_x.py` —
  illustrative paths invented to EXPLAIN a substring-matching bug. Neither
  `tests/` nor `other/` exists at this repo's root.
- plan 068 AC5 flagged `${var#"$root"/}` — a shell expression being PROPOSED as
  the fix.
- plan 055 AC2 flagged `$d/marker` — part of an injection-test payload in a
  temp-repo fixture.

The live consequence was that plans 055 and 068 (11 ACs) would have been blocked
by Step 3.9 for citing nothing wrong. Three exclusions now run before a token is
eligible to be a citation at all:

- **SHELL SYNTAX** — a token carrying `${`, `$(`, `#`, `|`, `&`, `;`, a quote, or
  a bracket. That is code being PROPOSED or DEMONSTRATED, not a repo identifier
  being CITED, and it cannot resolve against a working tree by construction.
- **SHELL KEYWORDS** — `if`, `fi`, `then`, `else`, `elif`, `do`, `done`, `case`,
  `esac`, `while`, `until`, `for`, `in`, and the slash-joined pairs prose writes
  them in. A token qualifies only when EVERY `/`-segment is a keyword, so a real
  path under a directory named `case` stays citable.
- **IMPLAUSIBLE PATHS** — a *multi-segment* path whose FIRST segment is not a
  real top-level entry of this repo. The allowed set is derived at runtime in
  `_build_surfaces` (working-tree first segments ∪ `ls -A` of the root); a
  hardcoded list would rot the moment a directory is added, and rot silently,
  since its failure mode is a new false positive.

**Two calibration details that are load-bearing, not incidental.** Plausibility
is asked ONLY of a path that already failed to resolve — plans here routinely
cite a real file by its tail (`scripts/lib.sh`, `mstack-wrap-up/SKILL.md`) and
filtering before resolution would demote every one from CITED-OK for no gain.
And a token with NO slash is always plausible, because its only segment is the
filename: testing it against the top-level set would demand that every bare
filename citation (`checkpoint.sh`, `health-reach.sh`) sit at the repo root.

**The measured effect, both directions.** Across the same 14 plans / 92 ACs:
cited-unresolved 4 → 0, cited-ok 38 → 42, and **UNCITED unchanged at 6,
NO-PREMISE unchanged at 44** — the fix moved exactly the four false positives
and nothing else. The blocking class is NOT dead: a nonexistent file under a
real top-level entry (`skills/mstack-run/scripts/nope.sh`) and a snake_case
symbol that exists nowhere both still exit 37, asserted as a positive control in
`premise-lint-smoke.sh` case 8b. Case 8 pins all four real false positives using
their VERBATIM strings, so a reworded approximation cannot let the regression
back in.

Forward references are not defects, and the two exemptions are NOT one rule:
the **self** exemption (this plan's own `**Files expected to change:**`) is new
to this lint, and the **ancestor** exemption (a not-yet-`done` `blocked-by`
ancestor's declared output) is the rule Step 3.5's classifier already states.
Both yield CITED-OK.

**Honest residual — state it, do not oversell it.** The UNCITED detector is a
WORD LIST (`should`, `presumably`, `by construction`, `assumes`, `already`,
`existing`, `current`, `currently`, `since`, `because`, `so that it reports`,
`will report`) matched against the AC with code spans blanked out. It **both
over- and under-matches**: it flags narrative prose that asserts nothing, and it
misses any premise phrased without one of those words ("the picker returns the
pane title" is a load-bearing assertion with no signal at all). That is exactly
why UNCITED reports instead of blocking, and why the reviewer checklist in Step
5 exists — the lint aims attention, it does not replace judgment. Tune the list
in place; do not add a second detection mechanism beside it.

## The `rules.*` toggle namespace

Plan-stage lints are individually disableable through a two-level key in
`.mstack/config.json`, read by `rule_enabled <key>` in `lib.sh`:

```bash
bash skills/mstack-run/scripts/config.sh set rules.citation_or_finding false
```

Known keys: `citation_or_finding` (Rule 1, plan 088), `tui_fixture` (089),
`premise_brief` (090), `amendment_repass` (091). `config.sh set` rejects an
unknown key and a non-boolean value, because a typo would otherwise be a rule
the user believes they configured and did not.

Two properties, both load-bearing:

- **Two levels, not three.** `rules.<key>`, never `review.rules.<key>`.
  `json_get`'s awk fallback handles at most 2 levels, so a 3-level key would be
  unreadable wherever `jq` is missing — and since a degraded read must resolve
  to ENABLED, a 3-level key would make the disable silently inoperable on those
  machines.
- **Fails OPEN, and every consumer prints its mode.** Absence, an empty `rules`
  object, an unreadable or garbled config, and a degraded `json_get` fallback
  ALL mean ENABLED; only a value of exactly `false` disables. This is plan 045's
  rule applied to configuration — a lint that silently turns itself off is
  indistinguishable from one that ran and found nothing, so "no findings" would
  become evidence of nothing. Consumers announce
  `[mstack] rule <key>: enabled | disabled (config)` via `rule_mode_line`, so a
  disabled run is legible as disabled rather than merely correct-looking.

Flipping one key disables exactly one rule; reverting one rule touches one
script, one doctor step, and one smoke suite. `rule-toggle-smoke.sh` asserts
both the polarity and the independence.
