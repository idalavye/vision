/**
 * What a merge request needs from the engineer: a reply to each unresolved discussion someone else spoke in last (unless
 * the engineer said it needs none), and a look at a failed pipeline. Worked out from where things stand now, so a missed round corrects itself.
 */
import type { VisionAPI } from "../../api.js";
import { clip } from "../shared.js";
import type { Discussion, MergeRequest } from "./index.js";

const PER_PAGE = 100;
const MAX_PAGES = 20;

export interface AskRound {
	ref: string;
	mr: MergeRequest;
	/** The engineer's GitLab user id. */
	me: number;
	taskIds: string[];
	/** What the last look saw; undefined on the first. */
	seen: { note: number; pipeline: string } | undefined;
	/** The newest note "No reply needed" was said about in a discussion, if it was. */
	setAside(discussion: string): number | undefined;
	/** One page of the merge request's discussions. */
	read(page: number): Promise<Discussion[]>;
}

/** Whether "No reply needed" still holds: nobody else has spoken since the note it was said about. */
export function stillSetAside(mark: number | undefined, notes: Discussion["notes"], me: number): boolean {
	return mark !== undefined && !notes.some((note) => !note.system && note.author.id !== me && note.id > mark);
}

export async function syncAsks(vision: VisionAPI, round: AskRound): Promise<void> {
	const { ref, mr, me, seen } = round;
	const discussions: Discussion[] = [];
	for (let page = 1; page <= MAX_PAGES; page += 1) {
		const next = await round.read(page);
		discussions.push(...next);
		if (next.length < PER_PAGE) break;
	}

	const prefix = `mr:${ref}:thread:`;
	const waiting = discussions.flatMap((discussion) => {
		const notes = discussion.notes.filter((note) => !note.system);
		const first = notes[0];
		const last = notes.at(-1);
		if (!first || !last || last.author.id === me) return [];
		const resolvable = notes.filter((note) => note.resolvable);
		if (resolvable.length > 0 && resolvable.every((note) => note.resolved)) return [];
		if (stillSetAside(round.setAside(discussion.id), notes, me)) return [];
		const file = first.position?.new_path ?? first.position?.old_path;
		const line = first.position?.new_line ?? first.position?.old_line;
		const place = file ? `\`${line != null ? `${file}:${line}` : file}\`` : `!${mr.iid}`;
		return [
			{
				isNew: seen !== undefined && last.id > seen.note,
				ask: {
					key: `${prefix}${discussion.id}`,
					text: `Reply to ${last.author.name} on ${place}`,
					mark: String(last.id),
					...(last.created_at ? { at: last.created_at } : {}),
					detail: { ref, discussion: discussion.id, excerpt: clip(last.body, 160) },
				},
			},
		];
	});

	const pipelineKey = `mr:${ref}:pipeline`;
	const status = mr.head_pipeline?.status ?? "";
	const over = mr.state === "merged" || mr.state === "closed";

	for (const id of round.taskIds) {
		const task = vision.tasks.get(id);
		if (!task) continue;
		// A task you finished is only asked about what happened since the last look.
		const wanted = (isNew: boolean) => task.state !== "done" || isNew;

		for (const entry of waiting) {
			if (wanted(entry.isNew)) vision.asks.open(id, entry.ask);
		}
		const keys = new Set(waiting.map((entry) => entry.ask.key));
		for (const ask of task.asks) {
			if (ask.key.startsWith(prefix) && !keys.has(ask.key)) vision.asks.settle(id, ask.key);
		}

		if (over || status === "success") vision.asks.settle(id, pipelineKey);
		else if (status === "failed" && wanted(seen !== undefined && seen.pipeline !== status)) {
			vision.asks.open(id, {
				key: pipelineKey,
				text: `Pipeline failed on !${mr.iid}`,
				mark: String(mr.head_pipeline?.id ?? ""),
				detail: { ref },
			});
		}
	}
}
