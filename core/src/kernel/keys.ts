/**
 * A task's shown key: what a person sees and types for it. It is the key of the first Jira issue the task binds, in
 * upper case, and the task's own `T-<n>` id when there is none. The stored id never changes, since sessions, files,
 * webhooks and logs refer to it.
 */
import type { Binding } from "./store.js";

const ISSUE_KEY = /^[A-Z][A-Z0-9_]*-\d+$/i;
/** Never an issue key: what was typed as a task's id must not turn out to mean some other task. */
const TASK_ID = /^T-\d+$/i;

export const isTaskId = (text: string): boolean => TASK_ID.test(text);

/** The binding a task takes its key from. A ref written some other way (a link bound as pasted) names nothing. */
export const keyBinding = (bindings: Binding[]): Binding | undefined =>
	bindings.find((binding) => binding.kind === "jira" && ISSUE_KEY.test(binding.ref) && !TASK_ID.test(binding.ref));

export const shownKey = (id: string, bindings: Binding[]): string => keyBinding(bindings)?.ref.toUpperCase() ?? id;
