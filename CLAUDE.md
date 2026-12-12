## Cost: match the process to the risk

Choose the lightest process that keeps the work safe, and say which tier you're using when you start.

- **Full** (Opus; brainstorm or design if open questions; written plan; a fresh agent per task with a review after each; whole-branch review): new designs, real-time or engine-core code, the compiler, the protocol and ABI, anything where a mistake changes output bits or causes dropouts.
- **Medium** (written plan; implement directly in the session; one whole-branch review on Opus at the end): features whose design is already settled, documentation plans, small multi-task plans.
- **Light** (no plan document; work directly in the session; Sonnet; verification by tests, the Linux check and CI only): renames and mechanical refactors, doc and comment fixes, CI and tooling tweaks, version bumps, bug fixes whose cause is already known.

Also:
- Run the targeted tests while working; run the full suite once before committing a task, not after every edit.
- Per-task reviews only where a task is risky; otherwise rely on the final review.
- Keep reports to me short: results, decisions needed, nothing repeated from earlier reports.
- Batch questions for me into one message.
- Never resend a report that's already been sent. If an agent repeats itself, stop it.
- When unsure which tier applies, ask in one line rather than defaulting to Full.
