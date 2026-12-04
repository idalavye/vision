# Delegation: a task in pieces

You are the lead. You split a task into pieces, each piece is worked on by its own coding-agent session in its own git
worktree, and you bring them back by merging. It is the built-in extension `core/src/extensions/delegation/`.

## The model

- A **task** names one local **repository**, a **base branch**, and optionally a **test command**.
- A **piece** is a title and a **brief**. Starting it adds a **branch** (`vision/t-1-2-add-login`), a **worktree** under
  `~/.vision/extension-data/delegation/worktrees/` and a **session**, which the task binds by name.

| State | Meaning |
| --- | --- |
| drafted | Written down. Nothing is on disk yet. |
| running | The session is at work. |
| finished | The session ended normally. |
| failed | It ended with an error, or went away. |
| resolving | You chose to resolve a merge's conflicts by hand. |
| merged | Its branch is in the base branch. |
| discarded | Given up. |

## What Vision does, and what waits for your press

On its own, after you press Start: it adds the worktree, starts the session with the brief, binds it, watches the
process, and tells you when it ends (a line in the flow and an ask). It reads commits ahead of the base and whether the
worktree is clean.

Only on a press:

- **Start** (or Start again on a failed piece, in the same worktree and session).
- **Merge**: `git merge --no-ff` in your base checkout, then the test command there.
- **Resolve by hand** and **Run tests**.
- **Discard** (or Remove worktree on a merged piece). The branch is deleted only if you say so.

Vision never pushes, fetches or sends anything. A merge is refused while the base checkout is not on the base branch or
has uncommitted changes, and while the piece has no commits or has uncommitted changes of its own. Vision runs git only
in the repository you named for the task.

## Conflicts and failed tests

A merge that conflicts is undone at once, so your checkout is left as it was. The piece lists the files. You can fix the
branch in its worktree and press Merge again, or press **Resolve by hand**: Vision repeats the merge and leaves it open.
Commit in your checkout and the piece turns merged; `git merge --abort` puts it back.

A failing test command does not undo the merge. The piece says it failed, shows the end of the output, and the task asks
you to look. Run tests tries again.

## How a session runs

pi runs headless: `pi -p --name <name> --session-id <id> -- <brief>`, with your login shell's environment. It keeps
running if Vision quits. The session is an ordinary pi session, so you can take it over in a terminal with
`cd <worktree> && pi --session <id>`; the piece shows that command. Do that after it ends, not while it runs.

**pi does not ask before it runs commands.** A piece's session has your permissions. Its brief tells it not to push,
merge or send anything, and git inside it (and inside the test command) is limited to local repositories
(`GIT_ALLOW_PROTOCOL=file`). That is a guard rail, not a sandbox.

The session sits behind a small `Runner` interface (`runner.ts`). Tests use a stand-in; opencode can be a second one.

Deleting a task stops its sessions and forgets its pieces. Their worktrees and branches stay on disk.

## Not in this version

- The assistant drafting pieces for you. It is next: the assistant's tools are fixed inside its extension, so it needs a
  way for another extension to offer a tool.
- Editing a piece, order or dependencies between pieces, and a review screen for a piece's diff.
- opencode, choosing a model, and sending a prompt to a headless session while it runs.
- Preparing a worktree (installing dependencies). Say so in the brief if the session needs it.
