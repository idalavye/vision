/**
 * What Slack needs from the engineer: an answer where someone else spoke last in a followed thread, and a look at each
 * channel message that was matched to a task. A thread's ask settles when you post in it; a channel message's by hand.
 */
import type { VisionAPI } from "../../api.js";
import { clip } from "../shared.js";

const since = (ts: string) => new Date(Number(ts) * 1000).toISOString();

export interface ThreadLook {
	ref: string;
	/** Nothing had been seen of this thread before. */
	firstLook: boolean;
	/** The newest message, and whether you wrote it. */
	ts: string;
	mine: boolean;
	who(): Promise<string>;
	where(): Promise<string>;
	text(): Promise<string>;
}

export async function askAboutThread(vision: VisionAPI, look: ThreadLook): Promise<void> {
	const key = `thread:${look.ref}`;
	const tasks = vision.tasks.list().filter((task) => task.bindings.some((b) => b.kind === "slack" && b.ref === look.ref));
	if (look.mine) {
		for (const task of tasks) vision.asks.settle(task.id, key);
		return;
	}
	const ask = {
		key,
		text: `Answer ${await look.who()} in #${await look.where()}`,
		mark: look.ts,
		at: since(look.ts),
		detail: { ref: look.ref, excerpt: clip(await look.text(), 160) },
	};
	for (const task of tasks) {
		// Following an old thread from a finished task does not bring the task back.
		if (task.state === "done" && look.firstLook) continue;
		vision.asks.open(task.id, ask);
	}
}

export function askAboutMessage(
	vision: VisionAPI,
	taskId: string,
	posted: { ref: string; ts: string; who: string; channel: string; text: string; reason: string },
): void {
	vision.asks.open(taskId, {
		key: `message:${posted.ref}:${posted.ts}`,
		text: `Read ${posted.who}’s message in #${posted.channel}`,
		mark: posted.ts,
		at: since(posted.ts),
		detail: { ref: posted.ref, excerpt: clip(posted.text, 160), reason: posted.reason },
	});
}
