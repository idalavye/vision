/** The assistant's way to read one Jira issue. Only GETs, through the connection the extension already has. */
import type { VisionAPI } from "../../api.js";
import { arg, clip, excerpt, message, takes } from "../shared.js";
import { type AdfNode, fromAdf, fromWiki } from "./text.js";

interface Connected {
	address: string;
	cloud: boolean;
	me: { accountId?: string };
}

interface Named {
	displayName?: string;
}

interface Read {
	fields: {
		summary?: string;
		description?: AdfNode | string | null;
		status?: { name?: string } | null;
		priority?: { name?: string } | null;
		assignee?: Named | null;
		reporter?: Named | null;
		duedate?: string | null;
		issuetype?: { name?: string } | null;
	};
}

interface Said {
	author?: Named;
	created: string;
	body?: AdfNode | string;
}

export function issueTools<C extends Connected>(
	vision: VisionAPI,
	jira: {
		connection(): C | undefined;
		parse(text: string): { key: string } | undefined;
		call<T>(conn: C, path: string): Promise<T>;
		comments(conn: C, key: string): Promise<Said[]>;
	},
): void {
	const words = (conn: C, body: AdfNode | string | null | undefined) =>
		!body ? "" : typeof body === "string" ? fromWiki(body, (name) => name) : fromAdf(body, conn.me.accountId ?? "");

	async function read(typed: string): Promise<string> {
		const conn = jira.connection();
		if (!conn) throw new Error("Jira is not connected, so the issue cannot be read. The engineer adds a token in Settings.");
		const key = jira.parse(typed)?.key;
		if (!key) throw new Error(`“${clip(typed, 80)}” is not an issue key like PAY-1312.`);
		try {
			const fields = "summary,description,status,priority,assignee,reporter,duedate,issuetype";
			const { fields: issue } = await jira.call<Read>(conn, `/issue/${encodeURIComponent(key)}?fields=${fields}`);
			const comments = await jira.comments(conn, key);
			const shown = comments.slice(-20);
			return [
				`${key}: ${issue.summary ?? "(no summary)"}`,
				`Type: ${issue.issuetype?.name ?? "unknown"}. Status: ${issue.status?.name ?? "unknown"}. Priority: ${issue.priority?.name ?? "none"}.`,
				`Assignee: ${issue.assignee?.displayName ?? "nobody"}. Reporter: ${issue.reporter?.displayName ?? "unknown"}. Due: ${issue.duedate ?? "no date"}.`,
				`Link: ${conn.address}/browse/${key}`,
				"",
				"Description:",
				excerpt(words(conn, issue.description), 6_000) || "(empty)",
				"",
				comments.length === 0 ? "No comments." : `Comments, oldest first (${shown.length} of ${comments.length}):`,
				...shown.map((said) => `- ${said.author?.displayName ?? "Someone"}, ${said.created.slice(0, 10)}: ${excerpt(words(conn, said.body), 700)}`),
			].join("\n");
		} catch (error) {
			const why = message(error);
			throw new Error(why === "not found" ? `Jira has no issue ${key}, or this account cannot see it.` : `Could not read ${key}: ${why}`);
		}
	}

	vision.registerTools(() => [
		{
			name: "read_jira_issue",
			description: "Read one Jira issue: summary, status, description and comments.",
			parameters: takes({ key: "The issue key, such as PAY-1312, or its link." }),
			readOnly: true,
			title: (args) => `Read Jira issue ${arg(args, "key").toUpperCase()}`,
			run: (args) => read(arg(args, "key")),
		},
	]);
}
