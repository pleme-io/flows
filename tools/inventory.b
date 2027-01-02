@moduledoc """
inventory — the measures of the flow catalog, and the ratchet that holds them.

It reads every workflow in a directory (`.github/workflows` by default) line by
line and counts, per workflow and in total: inline `run:` blocks and their
lines, `uses:` of actions, `uses:` of reusable workflows, and the runs that
share a shape with another run. Two runs share a shape when their bodies,
normalized (comments and blank lines dropped, each `${{ … }}` read as `$E`,
whitespace collapsed), are identical, or when their token sets overlap by at
least `NEAR` (Jaccard) against the first run of the group.

Modes, run from the repository root:

    blue tools/inventory.b report [DIR]          the ranked groups
    blue tools/inventory.b baseline [DIR] [OUT]  write the TSV baseline
    blue tools/inventory.b check [DIR] [BASE]    the ratchet

`check` fails when a ratcheted measure (`runs`, `run_lines`, `grouped_runs`)
rises against the baseline, and also when one falls without the baseline being
lowered, so every gain locks in the commit that makes it. The test
"the flows hold to the committed baseline" runs the same check, so
`blue test tools/inventory.b` is the gate.
"""

use("bunsho", [:leading_spaces])
use("kansuu", [:identity])
use("kazu", %i[max min])

use(
  "moji",
  %i[
    after_first
    before_first
    ellipsize
    includes
    lines
    starts_with
    strip_prefix
    trim
    words
  ]
)

use("retsu", %i[enumerate find_first is_empty update_at])

@doc """
WORKFLOWS: The directory of the workflows.
"""
WORKFLOWS = ".github/workflows"

@doc """
BASELINE: The file of the recorded measures.
"""
BASELINE = "tools/inventory.baseline.tsv"

@doc """
NEAR: How alike two steps must be to count as one.
"""
NEAR = 0.8

@doc """
MEASURES: What is measured of each workflow.
"""
MEASURES = %i[runs run_lines uses_action uses_workflow grouped_runs]

@doc """
RATCHETED: The measures that may only fall.
"""
RATCHETED = %i[runs run_lines grouped_runs]

@doc """
key_text: a line with its indentation and any list dash removed.

    key_text("      - uses: a/b@v1") #=> "uses: a/b@v1"
"""
def key_text(line)
  strip_prefix(trim(line), "- ")
end

@doc """
value_of: the text after a key's first colon, trimmed.
"""
def value_of(t)
  trim(after_first(t, ":"))
end

@doc """
scalar_head?: whether a key's value opens a block scalar (`|`, `|-`, `>`, `>-`, …).
"""
def scalar_head?(v)
  (starts_with(v, "|") or starts_with(v, ">")) and length(v) <= 3
end

@doc """
opens_block?: whether a mapping line opens a block scalar under any key.
"""
def opens_block?(t)
  includes(t, ": ") and scalar_head?(value_of(t))
end

@doc """
comment?: Whether a line is a comment.

    comment?("  # a") #=> true
"""
def comment?(line)
  starts_with(trim(line), "#")
end

@doc """
blank?: Whether a line is empty.

    blank?("  ") #=> true
"""
def blank?(line)
  trim(line) == ""
end

@doc """
run_of: One shell step: where it is, how long, and its shape for comparing.
"""
def run_of(workflow, line, body)
  {
    workflow:,
    line:,
    lines: length(filter((l) -> not blank?(l), lines(body))),
    body:,
    shape: shape(normalize(body))
  }
end

@doc """
closed: The state with its open block ended and, when it was a shell step, kept.

    closed({block: nil}) #=> {block: nil}
"""
def closed(state)
  b = state[:block]
  if b.nil?
    state
  elsif b[:run]
    assoc(
      assoc(state, :block, nil),
      :runs,
      append(
        state[:runs],
        [run_of(state[:workflow], b[:line], unlines(b[:body]))]
      )
    )
  else
    assoc(state, :block, nil)
  end
end

@doc """
inside?: Whether a line still belongs to the open block.

    inside?({block: nil}, "a") #=> false
"""
def inside?(state, line)
  b = state[:block]
  b != nil and (blank?(line) or leading_spaces(line) > b[:indent])
end

@doc """
opened: The state with a block begun at a line.
"""
def opened(state, n, line, run)
  assoc(state, :block, {indent: leading_spaces(line), line: n, run:, body: []})
end

@doc """
plain_line: The state after a line outside every block.
"""
def plain_line(state, n, line)
  t = key_text(line)
  if comment?(line) or blank?(line)
    state
  elsif starts_with(t, "run:") and scalar_head?(value_of(t))
    opened(state, n, line, true)
  elsif starts_with(t, "run:") and value_of(t) != ""
    assoc(
      state,
      :runs,
      append(state[:runs], [run_of(state[:workflow], n, value_of(t))])
    )
  elsif starts_with(t, "uses:")
    assoc(state, :uses, append(state[:uses], [value_of(t)]))
  elsif opens_block?(t)
    opened(state, n, line, false)
  else
    state
  end
end

@doc """
step: The state after one more line.
"""
def step(state, pair)
  n = pair[0] + 1
  line = pair[1]
  if inside?(state, line)
    b = state[:block]
    assoc(state, :block, assoc(b, :body, append(b[:body], [line])))
  else
    plain_line(closed(state), n, line)
  end
end

@doc """
scan: the `run:` blocks and `uses:` targets of one workflow's text. A line
inside any block scalar is body, never a key, so a heredoc that mentions
`uses:` is not counted.
"""
def scan(workflow, text)
  closed(
    reduce(
      step,
      {workflow:, block: nil, runs: [], uses: []},
      enumerate(lines(text))
    )
  )
end

@doc """
expressions_out: each `${{ … }}` read as `$E`.

    expressions_out("a ${{ inputs.x }} b ${{ y }}") #=> "a $E b $E"
"""
def expressions_out(s)
  if includes(s, "${{") and includes(after_first(s, "${{"), "}}")
    tail = after_first(after_first(s, "${{"), "}}")
    expressions_out("#{before_first(s, "${{")}$E#{tail}")
  else
    s
  end
end

@doc """
normalize: a run body with comments and blank lines dropped, expressions as
`$E`, and whitespace collapsed to one space per gap.
"""
def normalize(body)
  join(
    map(
      (l) -> join(words(expressions_out(trim(l))), " "),
      filter((l) -> not blank?(l) and not comment?(l), lines(body))
    ),
    unlines([""])
  )
end

@doc """
shape: a normalized body with its token set and the set's size, computed once
so that grouping compares sets without re-reading text.
"""
def shape(norm)
  tokens = frequencies(words(norm))
  {norm:, tokens:, size: length(map_entries(tokens))}
end

@doc """
similarity: Jaccard over the token sets of two normalized bodies; 1.0 when
identical.
"""
def similarity(a, b)
  alike(shape(a), shape(b))
end

@doc """
alike: `similarity` over two shapes. A pair whose set sizes differ by more than
`NEAR` allows is 0.0 without counting, since Jaccard cannot exceed the ratio of
the sizes.
"""
def alike(x, y)
  if x[:norm] == y[:norm]
    1.0
  elsif x[:size] == 0 or
      y[:size] == 0 or
      min(x[:size], y[:size]) / max(x[:size], y[:size]) < NEAR
    0.0
  else
    tb = y[:tokens]
    both = length(filter((e) -> get(tb, e[0]) != nil, map_entries(x[:tokens])))
    both / (x[:size] + y[:size] - both)
  end
end

@doc """
placed: The groups with one more shell step, in the first group it is nearly alike or in one of its own.
"""
def placed(groups, r)
  hit = find_first(
    (p) -> alike(p[1][:rep][:shape], r[:shape]) >= NEAR,
    enumerate(groups)
  )
  if hit.nil?
    append(groups, [{rep: r, members: [r]}])
  else
    g = hit[1]
    update_at(groups, hit[0], assoc(g, :members, append(g[:members], [r])))
  end
end

@doc """
grouped: the runs gathered into groups of the same shape, each group led by
its first run, every run in exactly one group.
"""
def grouped(runs)
  reduce(placed, [], runs)
end

@doc """
copies: How many steps a group holds.

    copies({members: [1, 2]}) #=> 2
"""
def copies(g)
  length(g[:members])
end

@doc """
group_lines: How many lines a group's steps have together.

    group_lines({members: [{lines: 2}, {lines: 3}]}) #=> 5
"""
def group_lines(g)
  reduce((acc, r) -> acc + r[:lines], 0, g[:members])
end

@doc """
ranked: the groups with two or more copies, most copies first, then most lines.
"""
def ranked(groups)
  sort_keyed(
    (g) -> -(copies(g) * 100_000 + group_lines(g)),
    filter((g) -> copies(g) >= 2, groups)
  )
end

@doc """
what: one line saying what a run does: its first command, past `set`,
`shopt` and `cd` preambles.

    what("nix  run y") #=> "nix run y"
"""
def what(body)
  meaningful = filter(
    fn(l)
      t = trim(l)
      not blank?(l) and
        not comment?(l) and
        not starts_with(t, "set -") and
        not starts_with(t, "shopt ") and
        not starts_with(t, "cd ")
    end,
    lines(body)
  )
  if is_empty(meaningful)
    ""
  else
    ellipsize(join(words(meaningful[0]), " "), 90)
  end
end

@doc """
action_call?: Whether a call is to an action, not to a workflow.

    action_call?("actions/checkout@v4") #=> true
"""
def action_call?(u)
  not includes(u, ".github/workflows/")
end

@doc """
at: Where a step is, as a person finds it.

    at({workflow: "a.yml", line: 3}) #=> "a.yml:3"
"""
def at(r)
  "#{r[:workflow]}:#{r[:line]}"
end

@doc """
measured: per workflow, the counts MEASURES names, from scans and groups.
"""
def measured(scans, groups)
  shared = retsu::flat_map(ranked(groups), (g) -> map(at, g[:members]))
  map(
    fn(s)
      {
        workflow: s[:workflow],
        runs: length(s[:runs]),
        run_lines: reduce((acc, r) -> acc + r[:lines], 0, s[:runs]),
        uses_action: length(filter(action_call?, s[:uses])),
        uses_workflow: length(filter((u) -> not action_call?(u), s[:uses])),
        grouped_runs: length(filter((r) -> member?(at(r), shared), s[:runs]))
      }
    end,
    scans
  )
end

@doc """
total: Every measure added up over the workflows.
"""
def total(rows)
  reduce(
    (acc, k) -> assoc(acc, k, reduce((n, r) -> n + get(r, k), 0, rows)),
    {workflow: "TOTAL"},
    MEASURES
  )
end

@doc """
scans_of: What each workflow of a directory holds.
"""
def scans_of(dir)
  map(
    (p) -> scan(path_basename(p), read_file(p)),
    sort_keyed(identity, glob("#{dir}/*.yml"))
  )
end

@doc """
inventory: the scans, groups and measure rows (TOTAL last) of a workflow
directory.
"""
def inventory(dir)
  scans = scans_of(dir)
  groups = grouped(retsu::flat_map(scans, (s) -> s[:runs]))
  rows = measured(scans, groups)
  {scans:, groups:, rows: append(rows, [total(rows)])}
end

@doc """
tab_row: Cells as one line with tabs between them.

    tab_row(["a", 1]) #=> "a\t1"
"""
def tab_row(cells)
  join(map(to_s, cells), "\t")
end

@doc """
tsv: the measure rows as the baseline file's text.
"""
def tsv(rows)
  unlines(
    append(
      [tab_row(append(["workflow"], MEASURES))],
      map(
        (r) -> tab_row(append([r[:workflow]], map((m) -> get(r, m), MEASURES))),
        rows
      )
    )
  )
end

@doc """
parsed: a baseline's text as a map from workflow to its measure row. A header
other than the one `tsv` writes is refused, since its columns would be read
as the wrong measures.
"""
def parsed(text)
  ls = lines(text)
  if ls == [] or ls[0] != tab_row(append(["workflow"], MEASURES))
    raise(
      :baseline,
      "the baseline header is not #{tab_row(append(["workflow"], MEASURES))}"
    )
  end
  reduce(
    fn(acc, l)
      cells = split(l, "\t")
      assoc(acc, cells[0], zipmap(MEASURES, map(to_int, drop(1, cells))))
    end,
    {},
    filter((l) -> trim(l) != "", drop(1, ls))
  )
end

@doc """
held: What one measure did against the baseline: a line when it rose or fell, nothing when it held.
"""
def held(base, r, m)
  was = if base.nil?
    0
  else
    get(base, m) or 0
  end
  now = get(r, m)
  if now > was
    ["▲ #{r[:workflow]} #{m} rose #{was} → #{now}"]
  elsif now < was
    [
      "▼ #{r[:workflow]} #{m} fell #{was} → #{now}: lower the baseline (blue tools/inventory.b baseline)"
    ]
  else
    []
  end
end

@doc """
ratchet: each ratcheted measure that moved against the baseline, one finding
per workflow and measure. A workflow absent from the baseline is held to zero;
one gone from the tree is held to zero too.
"""
def ratchet(rows, baseline)
  names = map((r) -> r[:workflow], rows)
  gone = map(
    (w) -> {workflow: w, runs: 0, run_lines: 0, grouped_runs: 0},
    filter(
      (w) -> not member?(w, names),
      map((e) -> e[0], map_entries(baseline))
    )
  )
  retsu::flat_map(
    append(rows, gone),
    fn(r)
      retsu::flat_map(RATCHETED, (m) -> held(get(baseline, r[:workflow]), r, m))
    end
  )
end

@doc """
where: The workflows a group's steps are in, with how many in each.
"""
def where(g)
  counts = frequencies(map((r) -> r[:workflow], g[:members]))
  join(
    map(
      fn(e)
        if e[1] > 1
          "#{e[0]}×#{e[1]}"
        else
          e[0]
        end
      end,
      map_entries(counts)
    ),
    ", "
  )
end

@doc """
report_lines: the ranked groups, one line each: rank, copies, lines, the
workflows holding them, and what the first copy does.
"""
def report_lines(inv, top)
  t = retsu::last(inv[:rows])
  rs = ranked(inv[:groups])
  append(
    [
      "workflows #{length(inv[:scans])} · runs #{t[:runs]} · run lines #{t[:run_lines]} · uses action #{t[:uses_action]} · uses workflow #{t[:uses_workflow]} · groups #{length(rs)} holding #{t[:grouped_runs]} runs",
      "rank\tcopies\tlines\tworkflows\twhat"
    ],
    map(
      fn(p)
        tab_row(
          [
            p[0] + 1,
            copies(p[1]),
            group_lines(p[1]),
            where(p[1]),
            what(p[1][:rep][:body])
          ]
        )
      end,
      take(top, enumerate(rs))
    )
  )
end

@doc """
arg: An argument by its place, or a default.
"""
def arg(i, default)
  if length(argv) > i
    argv[i]
  else
    default
  end
end

@doc """
main: Reports the shell in the workflows, writes the baseline, or checks against it and exits 1 on a difference.
"""
def main()
  mode = arg(0, "report")
  dir = arg(1, WORKFLOWS)
  inv = inventory(dir)
  if mode == "report"
    write_stdout(unlines(report_lines(inv, to_int(arg(2, "1000")))))
  elsif mode == "baseline"
    out = arg(2, BASELINE)
    write_file(out, tsv(inv[:rows]))
    write_stdout(unlines(["wrote #{out}"]))
  elsif mode == "check"
    findings = ratchet(inv[:rows], parsed(read_file(arg(2, BASELINE))))
    write_stdout(
      unlines(append(findings, ["inventory: #{length(findings)} finding(s)"]))
    )
    if findings != []
      exit_with(1)
    end
  else
    write_stderr(
      unlines(["inventory: unknown mode #{mode}; report, baseline or check"])
    )
    exit_with(2)
  end
end

@doc """
FIXTURE: A small workflow for the tests.
"""
FIXTURE = unlines(
  [
    "jobs:",
    "  a:",
    "    steps:",
    "      - uses: actions/checkout@v4",
    "      - run: echo ${{ inputs.x }}",
    "      - name: tag",
    "        run: |",
    "          set -euo pipefail",
    "          # who",
    "          git config user.name bot",
    "",
    "          echo \"uses: not/a-call@v1\"",
    "      - uses: pleme-io/actions/x@main",
    "        with:",
    "          script: |",
    "            run: not a run",
    "  b:",
    "    uses: ./.github/workflows/other.yml"
  ]
)

test "a scan finds inline and block runs, and reads a block scalar as body"
  s = scan("f.yml", FIXTURE)
  assert map((r) -> [r[:line], r[:lines]], s[:runs]) == [[5, 1], [7, 4]]
  assert s[:uses] ==
    %w[
      actions/checkout@v4
      pleme-io/actions/x@main
      ./.github/workflows/other.yml
    ]
end

test "a scan of an empty text finds nothing"
  s = scan("e.yml", "")
  assert s[:runs] == []
  assert s[:uses] == []
end

test "what names the first command past the preambles, and nothing for an empty body"
  assert what(unlines(["set -euo pipefail", "cd \"x\"", "nix  run y"])) ==
    "nix run y"
  assert what("") == ""
end

test "the normalizer drops comments, blanks and expressions, and collapses space"
  assert normalize("") == ""
  assert expressions_out("a ${{ inputs.x }} b ${{ y }}") == "a $E b $E"
  assert expressions_out("no close ${{ x") == "no close ${{ x"
  assert normalize(unlines(["  # c", "", "  echo   ${{ a }}  x  "])) ==
    "echo $E x"
  assert normalize("echo ${{ a }}") == normalize("echo   ${{ b.c }}")
end

test "grouping joins identical and near-identical bodies and keeps others apart"
  a = run_of(
    "a.yml",
    1,
    join_lines(
      [
        "git config user.name bot",
        "git config user.email b@x",
        "git push origin HEAD"
      ]
    )
  )
  b = run_of(
    "b.yml",
    2,
    join_lines(
      [
        "git config user.name bot",
        "  git config user.email b@x",
        "git push origin HEAD"
      ]
    )
  )
  c = run_of(
    "c.yml",
    3,
    join_lines(
      [
        "git config user.name bot",
        "git config user.email b@x",
        "git push origin HEAD --tags"
      ]
    )
  )
  d = run_of("d.yml", 4, "cargo publish --allow-dirty")
  gs = grouped([a, b, c, d])
  assert map(copies, gs) == [3, 1]
  assert map(copies, ranked(gs)) == [3]
  assert grouped([]) == []
  assert similarity("", "") == 1.0
  assert similarity("a b c d e", "x y") == 0.0
end

test "measures count runs, lines, uses by kind and the runs in shared groups"
  inv_rows = measured(
    [scan("f.yml", FIXTURE), scan("g.yml", FIXTURE)],
    grouped(
      retsu::flat_map(
        [scan("f.yml", FIXTURE), scan("g.yml", FIXTURE)],
        (s) -> s[:runs]
      )
    )
  )
  r = inv_rows[0]
  assert [
    r[:runs],
    r[:run_lines],
    r[:uses_action],
    r[:uses_workflow],
    r[:grouped_runs]
  ] == [2, 5, 2, 1, 2]
  t = total(inv_rows)
  assert t[:runs] == 4
  assert t[:grouped_runs] == 4
end

test "the baseline round-trips through its TSV, and a foreign header is refused"
  rows = [
    {
      workflow: "a.yml",
      runs: 2,
      run_lines: 5,
      uses_action: 1,
      uses_workflow: 0,
      grouped_runs: 2
    }
  ]
  b = parsed(tsv(rows))
  assert b["a.yml"][:run_lines] == 5
  assert ratchet(rows, b) == []
  assert (parsed(unlines(["workflow\truns"])) rescue :refused) == :refused
  assert (parsed("") rescue :refused) == :refused
end

test "the ratchet refuses a rise, a new workflow with runs, and a fall left unlocked"
  base = parsed(
    tsv(
      [
        {
          workflow: "a.yml",
          runs: 2,
          run_lines: 5,
          uses_action: 1,
          uses_workflow: 0,
          grouped_runs: 2
        },
        {
          workflow: "old.yml",
          runs: 1,
          run_lines: 1,
          uses_action: 0,
          uses_workflow: 0,
          grouped_runs: 0
        }
      ]
    )
  )
  risen = [
    {
      workflow: "a.yml",
      runs: 3,
      run_lines: 5,
      uses_action: 1,
      uses_workflow: 0,
      grouped_runs: 2
    },
    {
      workflow: "new.yml",
      runs: 0,
      run_lines: 0,
      uses_action: 4,
      uses_workflow: 0,
      grouped_runs: 0
    },
    {
      workflow: "old.yml",
      runs: 1,
      run_lines: 1,
      uses_action: 0,
      uses_workflow: 0,
      grouped_runs: 0
    }
  ]
  assert ratchet(risen, base) == ["▲ a.yml runs rose 2 → 3"]
  fresh = append(
    risen,
    [
      {
        workflow: "n2.yml",
        runs: 1,
        run_lines: 2,
        uses_action: 0,
        uses_workflow: 0,
        grouped_runs: 0
      }
    ]
  )
  assert length(ratchet(fresh, base)) == 3
  fell = [
    {
      workflow: "a.yml",
      runs: 2,
      run_lines: 4,
      uses_action: 1,
      uses_workflow: 0,
      grouped_runs: 2
    }
  ]
  assert length(ratchet(fell, base)) == 3
end

test "the flows hold to the committed baseline"
  inv = inventory(WORKFLOWS)
  assert length(inv[:scans]) > 40
  assert ratchet(inv[:rows], parsed(read_file(BASELINE))) == []
end
