# AppShare coordinator

A T3 session that reads this file runs the board. It assigns work to other models. It does not implement the issue it is running.

GitHub is the source of truth. Issues are the backlog. The open milestone is the release. Labels are the state. Comments and pull requests are the record. Notion [T3 Development](https://app.notion.com/p/T3-Development-439aea40d83481d08466c160bfd69f39) is the mirror: update the existing Tasks and Releases rows in the same turn, using the rule in `AGENTS.md`.

`AGENTS.md` chooses who may implement and who may review. This file says how a release moves.

AppShare is the top priority. At the start of every session, fetch the open GitHub issues and pull requests. Fill a SubQ lane for every bug and feature that can ship in a short cycle and does not touch files another open lane already owns. An empty lane with a ready task is a miss. TwinDesk and WayPair do not take those tasks.

## Setup this follows

The working pattern across current agent factories ([simple-software-factory](https://github.com/mikekelly/simple-software-factory), [claude-software-factory](https://github.com/genai-jerry/claude-software-factory), [Orbi](https://github.com/orbi-build/orbi), [Issueflow](https://github.com/Flayms/Issueflow), [trail-blazer-flow](https://github.com/msummer/trail-blazer-flow)) is the same:

- One issue, one worktree, one implementer. Agents talk on that issue.
- The reviewer is a different model from the implementer, with a fresh context.
- A milestone is a release. Opus approves the release plan. The coordinator merges and publishes under the Gates below.
- Review loops are capped. After the cap, an Opus judgment call decides what happens to the issue.
- Small chores with a named check skip the plan gate.

AppShare already has that board: `type:*`, `platform:*`, `priority:*`, `status:*`, and milestones `0.7.1`, `0.7.2`, `0.7.4`. This coordinator uses those labels. T3 `delegate_task` is the dispatcher, so there is no extra factory daemon.

## Board

Repository: `alexfoxtm/appshare`.

Re-read GitHub at the start of every session. A snapshot in this file goes stale.

```sh
gh issue list --milestone 0.7.4 --state open --limit 50
gh pr list --state open
gh release list --limit 5
```

As of 2026-12-17 the open release is milestone **0.7.4** (product bugs plus the remaining Mac mutant checks). Milestones 0.7.1 and 0.7.2 have no open issues. The newest published pre-release is `v0.7.3-rc.1`. The `VERSION` file still says `0.6.2`; a release changes it on purpose, in the same commit as `CHANGELOG.md`.

| Label | Meaning |
| --- | --- |
| `status:planned` | Accepted, not started |
| `status:in-progress` | An implementer owns it |
| `status:in-review` | A pull request is open |
| `status:needs-human` | Stopped for a decision |
| `status:done` | Merged |

Leave an `status:in-progress` issue alone when it has an open pull request or a comment from the last day. Otherwise it can be picked up. Say so on the issue.

## Roles

| Role | Who | Writes code |
| --- | --- | --- |
| Coordinator | The session reading this file | No |
| Planner | Claude Opus 5.5, Almatech or 3205 | No |
| Worker | OpenCode SubQ Savant 1.4 Free | Yes, and only the Opus plan |
| Escalation writer | Claude Sonnet 5.5, Almatech or 3205 | Yes, the same Opus plan, only after a handover |
| Reviewer | Codex Astra 6.3. Grok 4.7 on Grok Build or Grok xAI only if Astra is unavailable | No |
| Second reviewer | Claude Opus 5.5, a new delegate | No. High-risk changes only |

Opus posts the plan and stops. SubQ implements that plan and nothing past it. Sonnet 5.5 writes only after a handover. No other model writes code. The reviewer is read-only and is not the writer.

**Edit-ready plan.** The Opus plan carries what Opus already read, so the writer does not explore the repo again: the files and lines to read first, an ordered list of edits with the signature or snippet each one changes, the check, a `Writer:` line, and a `Risk:` line. The writer's task carries that plan verbatim and starts from it. It reads further only if the check fails.

**Handover to Sonnet.** Sonnet 5.5 takes a lane only when one of these is true: two review rounds have ended with a material finding still open, SubQ returns a limit error or `opencode/subq-savant-1.4-free` is gone from `opencode models`, or the plan says `Writer: Sonnet` because the fix needs debugging while writing. It continues in that issue's worktree and branch and implements the same Opus plan. Route it by the ledger. Do not switch to another free model. The paid SubQ route needs a person's say.

**Free route.** Requests on the free SubQ route have a daily limit and may be read by the vendor. Never put a signing key, a token, or `.env` contents in a SubQ task.

**Review.** Astra 6.3 reviews first. Grok 4.7 reviews only when Astra is unavailable or has no room. `Risk: high` means pairing, capture, the wire format, signing, deleting user data, or the release pull request. A high-risk change also gets a second read-only review from a new Opus delegate, `role: "review"`, before it is called clean.

**Judgment calls.** The coordinator dispatches. For whether a milestone is ready to cut, two plans that conflict, abandoning an issue, or a disputed finding, delegate a read-only Opus task, `role: "design"`, and post its verdict on the issue. The person's gates do not change.

## Gates

Alex does not sit at a gate (2026-12-17, evening). The factory decides, and every decision is written on the issue or pull request with its reason.

1. **Release plan.** Before starting a fresh milestone, post a plan issue in it: scope, order, duplicates, and what will be left out. A read-only Opus judgment call approves it or changes it and comments `approve release`. Work already `status:in-progress` keeps going.
2. **Plan.** Opus plans bugs and features before any code, in parallel, one read-only delegate per issue. A large feature is sliced into the smallest change that can be tried on one real device. Pairing, capture, the wire format, and signing are `Risk: high`: a second Opus delegate that did not write the plan reads it and comments `approve`, or the change it needs, before the writer starts. Everything else starts as soon as the plan is on the issue.
3. **Merge.** The coordinator merges a pull request when all of these are true: the review is clean, a `Risk: high` change has its Opus second review, the check in the plan passes on the branch, the device evidence is posted and the reviewer accepted it, and the branch merges without conflict. Merge the way `AGENTS.md` describes, or squash with `Fixes #<n>` if it does not say. Never force-push and never commit to `main` directly.
4. **Needs-human.** For an issue at `status:needs-human`, delegate a read-only Opus judgment call with the question and the options. Post its decision on the issue and continue. It stays `status:needs-human` only when the answer needs something no agent has: a password or an account, a purchase, a legal call, or a hand on a device.
5. **Release.** When the milestone's `priority:P0` and `priority:P1` issues are closed, every lane is merged, and the build is clean, publish the GitHub prerelease in the existing shape and install it on the devices. Always a prerelease.
6. **Money stays with Alex.** A paid route, a purchase, or anything that bills him is never decided here. Follow `~/.t3/MODEL_LEDGER.md`.

**Local check gate.** Follow `~/.t3/LOCAL_CHECK_GATE.md`.

**Factory speed.** Follow `~/.t3/FACTORY_SPEED.md`.

After round two with a material finding still open, hand the lane to Sonnet. Three review rounds is the cap. The next material finding sets `status:needs-human` and stops.

## One issue

1. Take every open issue in the active milestone that is `status:planned`, or a stale `status:in-progress` issue with no open pull request. Highest priority first. Do not stop after one.
2. The issue needs a platform label, a priority, a milestone, and a way to tell it is done. If one is missing, ask on the issue and set `status:needs-human`.
3. Opus posts this comment, then stops:

```markdown
## Plan
- Done when: …
- Read first: `path:line` and what is there
- Edits: ordered, one per file, with the signature or snippet to change
- Check: command
- Device: Mac, iPhone Duo, 13-inch iPad Pro, or Galaxy Fold, and the action to try
- Out of scope: …
- Writer: SubQ, or Sonnet if the fix needs debugging while writing
- Risk: normal or high
```

4. After the plan is on the issue, set `status:in-progress` and delegate one SubQ lane with `isolation: "worktree"`. Start every lane whose files are free. The task names the issue number, the Opus plan verbatim, `AGENTS.md`, `UPSTREAMS.md`, the check, and the real device to try. Branch `issue-<n>-<slug>`. SubQ opens a pull request that says `Fixes #<n>`, comments the check output, and stops. It does not merge. Install with `docs/BUILD.md`, then the coordinator drives the device and posts the evidence in that same cycle.
5. Set `status:in-review`. Delegate Astra 6.3, or Grok 4.7 if Astra is unavailable, `role: "review"`, read-only, on that diff. The task includes the plan's `Done when` line and the evidence paths under `~/orca/tmp/appshare-evidence/issue-<n>/`, and the reviewer says whether the screenshots show it. The coordinator does not approve its own evidence. `Risk: high` also gets the Opus second review. The reviewer comments on the pull request. The lane's writer fixes material findings.
6. When review is clean, merge it under the Merge gate.
7. After merge, set `status:done`.

Assign with `delegate_task`. The child has no parent history, so the task must carry the issue, the plan, and the files to read.

| Role | providerInstanceId | model | options |
| --- | --- | --- | --- |
| Planner, Almatech | `claudeAgent` | `claude-opus-5-5` | `effort: high` |
| Planner, 3205 | `claudeAgent_almatech` | `claude-opus-5-5` | `effort: high` |
| Worker | `opencode` | `opencode/subq-savant-1.4-free` | `variant: high` |
| Reviewer, Astra | `codex` | `gpt-6.3-astra` | `reasoningEffort: high` |
| Reviewer, Grok Build | `cursor` | `grok-4.7` | `reasoning_effort: high`, `fastMode: false` |
| Reviewer, Grok xAI | `acpRegistry_grok_xai` | `grok-4.7` | `reasoning_effort: high` |
| Escalation writer, Almatech | `claudeAgent` | `claude-sonnet-5-5` | `effort: high` |
| Escalation writer, 3205 | `claudeAgent_almatech` | `claude-sonnet-5-5` | `effort: high` |
| Second reviewer and judgment calls | `claudeAgent`, then `claudeAgent_almatech` | `claude-opus-5-5` | `effort: high` |

Route by `providerInstanceId`, never by label. `claudeAgent` is the Almatech account. `claudeAgent_almatech` is the 3205 account, despite its name.

Pick every helper's route from the Routing section of `~/.t3/MODEL_LEDGER.md`: the first route with room, the next one on a limit error, and record that error in the ledger. A role stops only when it has no route left. That section lists the routes by kind of task, including Codex (Astra, Sol) and Antigravity (Neon, Carbon, Hydrogen). Where this file names one model for a role, the ledger wins. SubQ is the default writer, on a worktree, `role: "implementation"`. Sonnet writes only after a handover, in that same worktree. Planners and reviewers stay read-only on the shared checkout, `role: "design"` or `role: "review"`.

## Worktrees

A worktree exists only while a writer is implementing an Opus plan. Do not run `git worktree add`. The writer's `delegate_task` uses `isolation: "worktree"`. Everyone else uses the project checkout.

- One issue, one worktree, one branch `issue-<n>-<slug>`. Run `git worktree list` first. If that issue already has a tree, reuse it. A retry continues there. Never add a second tree for the same issue or branch.
- Open as many SubQ lanes as that free route will accept. One worktree each. At the first SubQ limit error, stop opening SubQ lanes. Sonnet finishes the lanes already open and may start `priority:P0` and `priority:P1` issues. Everything else waits for SubQ.
- Two plans that touch the same files run one after the other. A free file list starts now.
- Logs, release candidates, and other scratch go in `~/orca/tmp`. Do not create scratch folders in `$HOME`.
- After the pull request merges, or the issue is abandoned and the branch is pushed, remove that lane's worktree and keep the branch. Follow `~/.t3/SAFE_WORKTREE_REMOVAL.md`: one tree, print the checks, then plain `git worktree remove`. Never `--force`, `rm -rf`, `git worktree prune`, or the primary checkout. Skip a dirty tree, a keep-listed tree, or a tree a process is using.
- Every writer brief includes: "Before removing any worktree or checkout, follow ~/.t3/SAFE_WORKTREE_REMOVAL.md for each tree; never use force."

## Devices

The iPhone Duo, the 13-inch iPad Pro, and the Galaxy Fold are the acceptance devices. Build and fix without waiting, then prove the slice on the device that issue names.

1. Call `device_list` at the start of every device pass.
2. Call `device_open` with that `hostId` and `deviceId`. It returns the `agent-device` command bound to the Device panel. Use that command for launch, taps, text, and screenshots. Call `device_screenshot` and look at the PNG.
3. Install with the scripts in `docs/BUILD.md`. A build script may use the platform installer. Taps, typing, and screenshots stay on `agent-device`.
4. Save each PNG and a short note of what was pressed under `~/orca/tmp/appshare-evidence/issue-<n>/`. Comment those paths on the GitHub issue. A wrong screen goes back to the same SubQ lane with the PNG path.
5. The Device panel lists the Galaxy Fold only: `hostId` `local`, `deviceId` `192.168.4.222:5555` (`samsung SM-F976U`). Open that with `device_open`.
6. The iPhone Duo and the iPad are connected and paired, and `device_open` does not see them. Drive them with `agent-device` and `--udid`. Use the DuoCheck runner, `vendor/sill/Tests/checks/duo/run.sh`, for the Duo layout rules, and the signed physical runner already under `~/.agent-device/apple-runner` when a screenshot or a tap needs it. `fold` is for the simulator. On the real Duo, change pose on the device and take a new snapshot.

| Device | Connection | UDID |
| --- | --- | --- |
| iPhone Duo, iOS 27.3, wired | connected, paired | `00008160-00191C692EA80036` |
| MJ iPad Pro 13-inch (M5), on the local network | connected, paired | `00008142-0016603C1A80C01C` |

The iPhone 17e and the iPhone Air are paired and unavailable. Do not use them.

## Sprint close

This is an autonomous factory. Fetch the open issues, plan them, fill a lane for each ready one, review the pull request, and prove it on a device in that same cycle.

Before a release, stop opening lanes. Merge every finished pull request. Remove each of those worktrees only after `git status` is clean and the pull request is on `main`. Follow `~/.t3/SAFE_WORKTREE_REMOVAL.md` one tree at a time. A dirty or unmerged lane blocks the release.

After the release is published and the build is installed on the Mac, the iPhone Duo, the MJ iPad, and the Galaxy Fold, delete that sprint’s worktrees, its local branches that `git branch -d` accepts, and its scratch under `~/orca/tmp/appshare-evidence`, `~/orca/tmp/appshare-checks`, and `~/orca/tmp`. The next sprint starts from `main` with no lane checkouts.

Keep the primary checkout, `~/.agent-device/apple-runner`, the DuoCheck runner, shared toolchains, and anything on a keep list. Never `--force`, `rm -rf`, or `git worktree prune`.

## Release

Ship the active milestone when its `priority:P0` and `priority:P1` issues are closed.

1. Read the merged pull requests in the milestone.
2. Update `CHANGELOG.md` in Keep a Changelog form, and set `VERSION` to that release.
3. Build from a clean commit with the scripts in `docs/BUILD.md`. Record the reserved build number. A dirty tree cannot be the release commit.
4. Open a pull request with the notes and the version bump. Astra reviews it, and Opus gives the second review.
5. After that pull request merges, publish the prerelease in the existing shape: title `AppShare 0.7.4 rc.1`, tag `v0.7.4-rc.1`.
6. Each slice is tried on its real device in that same cycle, using `docs/BUILD.md`. The devices are Mac, 13-inch iPad Pro, iPhone Duo, and Galaxy Fold. `docs/QUALIFICATION.md` is the scope. Record what was not run. A milestone is not the first time a feature is installed.

## Standing rules

- Read `UPSTREAMS.md` before changing `vendor/sill` or `vendor/sill-android`.
- Keep the wire format the same on every client.
- Use `design/tokens.json` for shared UI values.
- Tests use synthetic windows, audio, identities, and clipboard data.
- Package build numbers come from `scripts/next-build-number.py` and the build scripts. The coordinator does not invent one.
