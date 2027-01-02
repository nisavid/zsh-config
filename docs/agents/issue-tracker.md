# Issue tracker: GitHub

Issues and specs for this repository live as GitHub issues in `nisavid/zsh-config` on github.com. Use the `gh` CLI for all operations.

## Target

Set `GH_REPO=nisavid/zsh-config` for every `gh` command in this document. It also fills the `{owner}/{repo}` placeholders of `gh api`. If your shell does not keep exported variables between calls, set it again in each call. Never infer the target from a Git remote.

Before the first change in a session, check that `GH_REPO=nisavid/zsh-config gh api 'repos/{owner}/{repo}' --jq .full_name` prints `nisavid/zsh-config`. File this repository's issues nowhere else.

## Conventions

- **Create an issue**: `gh issue create --title '...' --body "..."`. Single-quote a title, here and in `gh issue edit`, and write an apostrophe inside it as `'\''`. For a body with several lines, backticks, or `$`, use `--body-file -` with a quoted heredoc (`<<'EOF'`), here and in comments. Otherwise the shell runs or changes parts of the text.
- **Read an issue**: `gh issue view <number> --json number,title,body,labels,comments`.
- **List issues**: `gh issue list --state open --limit 1000 --json number,title,body,labels,comments --jq '[.[] | {number, title, body, labels: [.labels[].name], comments: [.comments[].body]}]'` with appropriate `--label` and `--state` filters. Without `--limit`, it stops at 30 issues and says nothing.
- **Make an issue a sub-issue of a parent**: `gh issue create --parent <parent> ...`, or `gh issue edit <parent> --add-sub-issue <child>` afterwards.
- **Blocking**: use GitHub's native issue dependencies. Add one with `gh issue create --blocked-by <n>,<n> ...` or `gh issue edit <child> --add-blocked-by <blocker>`. A ticket is unblocked when every blocker is closed. Where native dependencies are not available, put a `Blocked by: #n` line at the top of the dependent issue's body.
- **A failed create with `--parent` or `--blocked-by`** may already have made the issue, and prints no URL. Before a retry, look for it with `gh issue list --state all --limit 1000`, and add the missing link with `gh issue edit`.
- **Count open blockers**: `gh api 'repos/{owner}/{repo}/issues/<n>' --jq .issue_dependencies_summary.blocked_by` (open blockers only; 0 means that work can start). `gh issue view <n> --json blockedBy` also lists closed blockers.
- **Comment on an issue**: `gh issue comment <number> --body "..."`.
- **Apply or remove labels**: `gh issue edit <number> --add-label "..."` or `--remove-label "..."`.
- **Close**: post the explanation with `gh issue comment <number> --body "..."`, then run `gh issue close <number>`. On an issue that is already closed, `gh issue close --comment` drops the comment and still exits 0.

The sub-issue and blocking options need `gh` 2.94 or later.

## Issue labels

- **Kind**: apply exactly one of `bug` (something is broken) or `enhancement` (new feature or improvement) to every issue. `documentation` is an optional extra label beside the kind, not a third kind.
- **State**: apply exactly one triage state label to every open issue. See `docs/agents/triage-labels.md` for the label strings and meanings.
- **Wayfinder issues**: the one exception to both rules above. A map and its child tickets carry their `wayfinder:` label and no kind or state label. Triage does not apply to them, so `/triage` leaves them out; the frontier query under **Wayfinding operations** finds the open ones.
- **Initial state**: an issue the maintainers file themselves starts at the state its intake reached. A report from outside starts at `needs-triage`.
- **Design before code**: an issue that needs a design before code carries `needs-triage` and says so in its body. Move it to `ready-for-agent` when the design is recorded on the issue.

## Pull requests as a triage surface

**PRs as a request surface: no.** _(Set to `yes` if this repository treats external pull requests as feature requests; `/triage` reads this flag. Before you set it, add the pull request commands from the setup skill's GitHub template, which also define who counts as external.)_

This flag controls discovery only. Naming a pull request does not authorize checking out or running its code. Follow the installed `triage` skill's verification boundary first.

Issues and pull requests share one number space, so a bare `#42` may be either. Resolve it with `gh pr view 42`, and fall back to `gh issue view 42`.

## States and the claim

- **Open and unassigned**: nobody has the issue.
- **Claim**: the assignee is the claim; assign the issue with `gh issue edit <n> --add-assignee @me`. The claim is advisory: one account does the writing, so the assignee says that an issue is taken, not by whom. Do not post a claim comment.
- **Work in progress**: open, assigned, and linked to a pull request once one exists.
- **Closed**: closed by a merged pull request that says `Closes #n`, or closed after posting a comment that explains why.

## When a skill says "publish to the issue tracker"

Create a GitHub issue.

## When a skill says "fetch the relevant ticket"

Read it as in **Read an issue** above.

## Wayfinding operations

Used by `/wayfinder`. The **map** is a single issue, and its tickets are **child** issues.

- **Map**: an issue labelled `wayfinder:map` that holds the map body `/wayfinder` defines. A map here is planning only.
- **Child ticket**: a sub-issue of the map, labelled `wayfinder:<type>` (`research`, `prototype`, `grilling`, or `task`). Once claimed, it is assigned (see **States and the claim**).
- **Labels**: create a `wayfinder:` label with `gh label create` when the first issue needs it. No `destination:*` labels are used.
- **Blocking**: see **Blocking** under Conventions.
- **Frontier query**: list open issues with `gh issue list --state open --limit 1000 --json number,title,assignees,parent,blockedBy`. Keep the map's children, and drop any with an open blocker or an assignee. This list is newest first, so take the map's order from `gh issue view <map> --json subIssues`. The first remaining ticket in that order is next.
- **Claim**: `gh issue edit <n> --add-assignee @me`, as the session's first write.
- **Resolve**: comment with the answer, close the issue, then append one line to the map's Decisions so far: a short summary that links to the closed ticket.

## Public text

Issues and pull requests are public. This section applies when writing on the maintainers' behalf; outside reporters may paste their own output. Include no path outside the repository, no account, host, or computer name, no network address, and no captured terminal output from a maintainer's computer. Describe a defect by what the configuration does.
