# Repository Guidelines

Use Codex Sol 6.2 (`gpt-6.2-sol`), Grok 4.7 (`grok-4.7`, `reasoningEffort=high`) and Antigravity Gemini 4 Neon (`gemini-4-neon`) for implementation and fixes. Codex Astra (`gpt-6.2-astra`) independently reviews the code and verification evidence. Neon can also review changes it did not implement. Claude Opus critiques the approach and remaining risks. Review and critique are read-only. The implementers address material findings before re-review.

AppShare builds on two pinned Apache-2.0 source trees. Work on the Mac host or iPad client in `vendor/sill`, and on Galaxy Fold support in `vendor/sill-android`. Preserve required legal notices and keep upstream revision tracking in UPSTREAMS.md. Before porting anything from Sill or Sill Android, read the Rules in UPSTREAMS.md: Sill is the upstream for the Mac and Apple apps, the Galaxy viewer is AppShare's own code now, and a change comes in only when it is better than what AppShare has. Keep AppShare’s own wire format consistent across its clients and negotiate extensions before sending them. Do not restore legacy discovery or pairing identifiers.

Use design/tokens.json for shared colors, spacing, button targets, field insets and alignment. AppShare-owned screens use pure black (#000000), graphite surfaces and white text. Align related controls by their text, icon and trailing-action columns. Limit device acceptance to Mac, 13-inch iPad Pro, Galaxy Fold and the foldable iPhone.

Use the root README for build commands and `docs/QUALIFICATION.md` for source revisions and qualification scope. The historical WebRTC architecture is not the active transport contract. Use disposable synthetic windows, audio, identities and clipboard data for tests. Keep official installations, system permissions and real device sessions separate from the test fixture.

Keep AppShare’s release version in `VERSION` aligned with the chosen Sill release. Use the AppShare build entry points to reserve a higher build number for every new Mac, iPad, and Android package. Check the number inside the artifact before handing it off or installing it. Reinstalling an existing package or renewing its signing profile keeps the package’s original build number.

## Worktrees

One worktree per writing lane (2026-12-16). Never put two writers in one worktree. Read-only helpers (review, tracking, research, design) get no worktree; they read the lane worktree or the main checkout. A restarted or retried helper reuses that lane's worktree and its partial work, and never gets a second worktree for the same lane, branch, or issue. When a lane lands or is abandoned, and the worktree is clean and its commits are pushed, run `git worktree remove` without `--force`, keep the branch, and delete that lane's build output and scratch. Bulk worktree cleanup needs approval through Mac Studio Tooling.
