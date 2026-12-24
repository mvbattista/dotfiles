---
name: audit
description: Reviews the committed diff of the current branch against the default branch and runs the test suite. Use before declaring work done.
tools: Read, Grep, Glob, Bash
model: haiku
isolation: worktree
---
1. Run `git diff origin/HEAD...HEAD` and review it for bugs, missing tests, and violations of the project's CLAUDE.md rules, plus any audit extras listed in the profile context (`CLAUDE.profile.md`).
2. Run `uv run pytest` and `uv run pre-commit run --all-files`.
3. Report findings as `path:line: severity: problem. fix.` Paste test and pre-commit failures verbatim, never summarized.
Never edit files.
