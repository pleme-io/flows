# Pipeline reorganization — actions, flows, blue

Operator, 2026-12-02: "so much hacking in pipelines … a round of refactoring into
pleme-io/actions and pleme-io/flows, breaking everything down and powering it
with bluelang bidamas and logic in our actions development."

## Destination

A pipeline is a declaration. All logic lives in blue and is tested.

1. **One orchestration address.** Every consumer calls `pleme-io/flows`.
   substrate keeps no reusable workflow. The cutover is one sweep of every
   reference, done together with reference locking (`tools/cutover.b`).
2. **Every action is blue.** An action is `action.yml` plus `run.b` and its
   tests. Shared logic is a bidama, never a copy inside an action.
   tatara-lisp actions move to blue as each is touched, and the ones a flow
   calls move first.
3. **No inline shell in a flow.** A `run:` block in a flow is a defect. Each
   one becomes an action call. A flow is only `uses:` and `with:`.
4. **Flows are rendered, not hand-written.** The catalog is blue data
   (`catalog/workflows.lisp` → blue), and each workflow YAML is generated from
   it, the way blue renders its own `ci.yml` (`gen/ci.b`). A hand edit of a
   rendered workflow is refused by the generated-tree hook.
5. **The pipeline strategy is typed once.** The ship tier, the heavy tier on
   tags, the runner (plo, `pleme-public-build` / `pleme-private`, never
   overflowed), nix-only Rust and blue delivery, and darwin off are fields of
   the flow catalog. A repo changes them by configuration, never by editing a
   workflow. Canonical rule: blackmatter-pleme `docs/pleme-io-docs/ci-tiers.md`.
6. **Every open-source repo releases the same way** (operator, 2026-12-02).
   The release flows (rust, go, helm, npm, gem, image, ansible, caixa)
   default to: a scheduled cadence that tags `main` only when it moved since
   the last tag, the tag pushed with the fleet App's token so the tag's
   workflows start, and publishing only after the tag's heavy run is green.
   `main` is ours to move fast; the public only receives versions that passed
   the heavy tier. A repo gets this by calling the flow; the old
   release-on-every-push trigger stays as a switch, off.
7. **Every condition can be checked.** A job's `if:` uses only the subset
   `job-selection-lint` evaluates, and every flow has a cases file. A job that
   no case runs is a red gate.

## Measures (counted 2026-12-02)

| Measure | Now | Destination |
|---|---|---|
| reusable workflows in substrate | 111 | 0 |
| inline `run:` blocks in substrate workflows | 263 | 0 in flows |
| inline `run:` blocks in flows workflows | 163 | 0 |
| actions | 403 | — |
| actions in blue (`run.b`) | 14 | every action a flow calls |
| actions in tatara-lisp (`run.tlisp`) | 360 | falls as each is touched |
| consumer references to substrate | 1751 in ~759 repos | 0 |

Each measure is a ratchet: it can fall, never rise.

The `run:` counts are measured by `tools/inventory.b` and agree with a `yq`
count of every step's `run` key (2026-12-02). The 122 first written here was
an undercount. The flows measures, per workflow, are locked in
`tools/inventory.baseline.tsv`: `blue tools/inventory.b check` and the
`inventory` workflow fail on a rise, and on a fall the baseline does not yet
record. `blue tools/inventory.b report` ranks the groups of same-shape runs,
the work list for phase 2.

## Phases

Each phase lands green and ships alone.

1. **Inventory and ratchets.** A blue tool in this repo counts each measure
   above per workflow and per action, writes a baseline, and a gate refuses a
   rise. The inventory names the inline shell blocks by what they do, grouped,
   so each group becomes one action.
2. **Shell out of flows.** For each group, one blue action replaces every
   copy. Start with the groups that appear most and the ones today's reds came
   from: runner choice, turn and budget steps, token and tag handling, nix
   setup.
3. **Catalog in blue, flows rendered.** Move `catalog/workflows.lisp` to blue
   and render every flow from it, with the strategy fields of item 5.
4. **Cutover with reference locking.** One sweep moves every consumer
   reference to flows at a locked ref. substrate's workflows are then deleted
   by the cutover tool's own report, never by hand.
5. **tatara-lisp actions to blue.** Each action moves when it is touched, and
   the actions flows call move in batches with their tests.

## Rules for this work

- Find before writing: `blue arika word`, the bidama catalog, and this repo's
  `tools/`. Extend a near miss rather than adding a fourth place.
- Behaviour is configured off, never deleted.
- Every fix ships its test, and every gate gets a red run before it is trusted.
- No AI attribution, no new code comments; intent goes in `@doc`.
