/**
 * What a Jira issue needs from the engineer: an answer to each comment that mentions them and that they have not
 * commented after, and a look at an issue of theirs that someone else reopened.
 *
 * Mentions are worked out from the comments as they stand now, so a missed round corrects itself. A reopening is a
 * change, seen against the last look: Jira's "done" status category going to one that is not.
 */
import type { VisionAPI } from "../../api.js";
import { clip } from "../shared.js";

/** A comment that mentions the engineer and still has no answer from them. */
export interface Waiting {
	id: string;
	who: string;
	/** ISO 8601. */
	at: string;
	text: string;
	url: string;
	/** Not seen at the last look. */
	isNew: boolean;
}

export interface Reopened {
	/** The change's id: which reopening this is. */
	id: string;
	who: string;
	at: string;
	from: string;
	to: string;
}

export interface AskRound {
	/** The issue key. */
	key: string;
	url: string;
	/** Each task that binds the issue, with the ref as that binding writes it. */
	tasks: { id: string; ref: string }[];
	waiting: Waiting[];
	/** Set on the look that found someone else had reopened an issue assigned to the engineer. */
	reopened: Reopened | undefined;
	/** The issue is in the "done" category, or is no longer the engineer's. */
	notYours: boolean;
	/** When the engineer last commented or changed the status, as epoch milliseconds; 0 for never. */
	acted: number;
}

export function syncAsks(vision: VisionAPI, round: AskRound): void {
	const mentions = `issue:${round.key}:comment:`;
	const reopening = `issue:${round.key}:reopened`;
	const keys = new Set(round.waiting.map((comment) => `${mentions}${comment.id}`));

	for (const { id, ref } of round.tasks) {
		const task = vision.tasks.get(id);
		if (!task) continue;

		for (const comment of round.waiting) {
			// A task you finished is only asked about what happened since the last look.
			if (task.state === "done" && !comment.isNew) continue;
			vision.asks.open(id, {
				key: `${mentions}${comment.id}`,
				text: `Answer ${comment.who} on ${round.key}`,
				mark: comment.id,
				at: comment.at,
				detail: { ref, excerpt: clip(comment.text, 160), url: comment.url },
			});
		}
		for (const ask of task.asks) {
			if (ask.key.startsWith(mentions) && !keys.has(ask.key)) vision.asks.settle(id, ask.key);
		}

		if (round.reopened) {
			vision.asks.open(id, {
				key: reopening,
				text: `Look at ${round.key}: ${round.reopened.who} reopened it`,
				mark: round.reopened.id,
				at: round.reopened.at,
				detail: { ref, excerpt: `${round.reopened.from} → ${round.reopened.to}`, url: round.url },
			});
		} else {
			const open = task.asks.find((ask) => ask.key === reopening);
			if (round.notYours || (open && round.acted > Date.parse(open.openedAt))) vision.asks.settle(id, reopening);
		}
	}
}
