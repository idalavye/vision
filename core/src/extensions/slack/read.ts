/** The assistant's way to read a Slack thread a task follows, and no other. */
import type { VisionAPI } from "../../api.js";
import { arg, excerpt, message, takes } from "../shared.js";

interface Message {
	ts: string;
	user?: string;
	username?: string;
	text?: string;
}

export function threadTools<C>(
	vision: VisionAPI,
	slack: {
		connection(): C | undefined;
		parse(text: string): { thread: { channel: string; ts: string } } | { channel: string } | undefined;
		replies(conn: C, channel: string, ts: string): Promise<Message[]>;
		who(conn: C, message: Message): Promise<string>;
		channel(conn: C, id: string): Promise<string>;
		readable(conn: C, text: string): Promise<string>;
	},
): void {
	async function read(typed: string): Promise<string> {
		const conn = slack.connection();
		if (!conn) throw new Error("Slack is not connected, so the thread cannot be read. The engineer adds a token in Settings.");
		const parsed = slack.parse(typed);
		if (!parsed || !("thread" in parsed)) throw new Error("Give the thread as a task binds it, like C0123456789:1700000000.000100, or its link.");
		const { channel, ts } = parsed.thread;
		const ref = `${channel}:${ts}`;
		if (vision.tasks.boundTo("slack", ref).length === 0) throw new Error("No task follows that Slack thread, so Vision does not read it.");
		try {
			const messages = await slack.replies(conn, channel, ts);
			const lines = [];
			for (const said of messages.slice(-50)) {
				lines.push(`- ${await slack.who(conn, said)}: ${excerpt(await slack.readable(conn, said.text ?? ""), 700)}`);
			}
			return [`Thread in #${await slack.channel(conn, channel)} (${lines.length} messages, oldest first):`, ...lines].join("\n");
		} catch (error) {
			throw new Error(`Could not read the thread: ${message(error)}`);
		}
	}

	vision.registerTools(() => [
		{
			name: "read_slack_thread",
			description: "Read a Slack thread that one of the tasks follows.",
			parameters: takes({ ref: "The thread as the task binds it, like C0123456789:1700000000.000100." }),
			readOnly: true,
			title: () => "Read a Slack thread",
			run: (args) => read(arg(args, "ref")),
		},
	]);
}
