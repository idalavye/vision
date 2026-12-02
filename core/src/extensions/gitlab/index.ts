import { join } from "node:path";
import type { VisionAPI } from "../../api.js";
import { clip, loadJson, message, param, saveJson, serviceAddress } from "../shared.js";

/**
 * GitLab. Reads the merge requests your tasks bind and writes what happens on them into those tasks: comments and
 * review comments, approvals, new commits, the pipeline's verdict, merged or closed.
 *
 * It only reads (a token with the `read_api` scope is enough) and it polls, so it works from behind a firewall with
 * no webhook to set up. The app keeps the token in the Keychain and hands it over with `gitlab.connect`.
 *
 * A binding's ref is `group/project!iid`. `gitlab.resolve` turns what a person pastes (a merge request's link, or
 * `group/project!7`) into that form and checks the merge request exists.
 */

interface Connection {
	address: string;
	token: string;
	user: { id: number; username: string; name: string };
}

/** What was last seen on one merge request, so only what is new becomes an event. */
interface Seen {
	note: number;
	pipeline: string;
	state: string;
}

interface MergeRequest {
	iid: number;
	title: string;
	state: string;
	draft?: boolean;
	web_url?: string;
	head_pipeline?: { status?: string } | null;
	merged_by?: { name?: string } | null;
}

interface Note {
	id: number;
	body: string;
	system: boolean;
	type?: string | null;
	author: { id: number; name: string };
}

const DEFAULT_ADDRESS = "https://gitlab.com";
const VERDICTS: Record<string, string> = { failed: "Failed", success: "Passed", canceled: "Was cancelled" };

/** `https://host/group/project/-/merge_requests/7`, or `group/project!7`. */
export function parseMergeRequest(text: string): { project: string; iid: number } | undefined {
	const typed = text.trim();
	const link = /^https?:\/\/[^/]+\/(.+?)\/-\/merge_requests\/(\d+)/.exec(typed);
	if (link) return { project: link[1] as string, iid: Number(link[2]) };
	const short = /^([\w.-]+(?:\/[\w.-]+)+)!(\d+)$/.exec(typed);
	if (short) return { project: short[1] as string, iid: Number(short[2]) };
	return undefined;
}

function labelFor(mr: MergeRequest): string {
	const state = mr.state === "opened" ? (mr.draft ? "draft" : "open") : mr.state;
	const pipeline = mr.head_pipeline?.status;
	return pipeline ? `${state} · pipeline ${pipeline}` : state;
}

export default function gitlab(vision: VisionAPI): void {
	const stateFile = join(vision.dataDir, "state.json");
	const state = loadJson<{ seen: Record<string, Seen> }>(stateFile, { seen: {} });
	let connection: Connection | undefined;
	let lastError = "";
	let followed = 0;
	let busy = false;

	async function call<T>(conn: { address: string; token: string }, path: string): Promise<T> {
		let response: Response;
		try {
			response = await fetch(`${conn.address}/api/v4${path}`, {
				headers: { "PRIVATE-TOKEN": conn.token, Accept: "application/json" },
				signal: AbortSignal.timeout(15_000),
			});
		} catch {
			throw new Error("Couldn't reach GitLab. Check the address and your connection.");
		}
		if (response.status === 401) throw new Error("GitLab didn't accept this token.");
		if (response.status === 403) throw new Error("This token is not allowed to read that. It needs the read_api scope.");
		if (response.status === 404) throw new Error("not found");
		if (!response.ok) throw new Error(`GitLab answered ${response.status}.`);
		return (await response.json()) as T;
	}

	const mrPath = (project: string, iid: number) => `/projects/${encodeURIComponent(project)}/merge_requests/${iid}`;

	async function whoAmI(address: string, token: string): Promise<Connection> {
		if (!token) throw new Error("Add an access token.");
		const checked = serviceAddress(address, DEFAULT_ADDRESS);
		const user = await call<Connection["user"]>({ address: checked, token }, "/user").catch((error) => {
			throw message(error) === "not found" ? new Error("That address does not answer like GitLab.") : error;
		});
		return { address: checked, token, user: { id: user.id, username: user.username, name: user.name } };
	}

	async function fetchMergeRequest(conn: Connection, project: string, iid: number): Promise<MergeRequest> {
		return call<MergeRequest>(conn, mrPath(project, iid)).catch((error) => {
			throw message(error) === "not found" ? new Error(`No merge request !${iid} in ${project}, or this token cannot see it.`) : error;
		});
	}

	/** Reads every bound merge request once and delivers what is new since the last look. */
	async function poll(): Promise<{ checked: number; delivered: number; problems: string[] }> {
		const conn = connection;
		if (!conn || busy) return { checked: 0, delivered: 0, problems: [] };
		busy = true;
		let delivered = 0;
		// One merge request that cannot be read must not stop the others.
		const problems: string[] = [];
		try {
			// ref → the tasks that bind it, with the label each shows now.
			const bound = new Map<string, { task: string; label: string }[]>();
			for (const task of vision.tasks.list()) {
				for (const binding of task.bindings) {
					if (binding.kind !== "gitlab") continue;
					bound.set(binding.ref, [...(bound.get(binding.ref) ?? []), { task: task.id, label: binding.label }]);
				}
			}
			followed = 0;
			for (const [ref, tasks] of bound) {
				const parsed = parseMergeRequest(ref);
				// A bare `!482` names no project; it stays a label until it is bound again from a link.
				if (!parsed) continue;
				try {
				const mr = await fetchMergeRequest(conn, parsed.project, parsed.iid);
				const notes = await call<Note[]>(conn, `${mrPath(parsed.project, parsed.iid)}/notes?sort=desc&order_by=created_at&per_page=50`);
				const newest = notes.reduce((max, note) => Math.max(max, note.id), 0);
				const pipeline = mr.head_pipeline?.status ?? "";
				const key = ref.toLowerCase();
				const seen = state.seen[key];
				const target = { kind: "gitlab", ref };
				const short = `!${mr.iid}`;

				if (seen) {
					for (const note of notes.filter((candidate) => candidate.id > seen.note).reverse()) {
						const mine = note.author.id === conn.user.id;
						if (note.system) {
							const kind = /approved/i.test(note.body) ? "Approval" : /added \d+ commit/i.test(note.body) ? "Commits" : "Activity";
							vision.deliver(target, { kind, who: mine ? "You" : note.author.name, text: `${clip(note.body.split("\n")[0] ?? "", 160)} on ${short}.` });
						} else {
							const kind = note.type === "DiffNote" ? "Review comment" : "Comment";
							vision.deliver(target, { kind, who: mine ? "You" : note.author.name, text: `“${clip(note.body)}”`, note: `On ${short} ${clip(mr.title, 80)}` }, { wake: !mine });
						}
						delivered += 1;
					}
					if (pipeline !== seen.pipeline && VERDICTS[pipeline]) {
						vision.deliver(target, { kind: "Pipeline", who: "Pipeline", text: `${VERDICTS[pipeline]} on ${short}.` }, { wake: pipeline === "failed" });
						delivered += 1;
					}
					if (mr.state !== seen.state && (mr.state === "merged" || mr.state === "closed")) {
						const kind = mr.state === "merged" ? "Merged" : "Closed";
						vision.deliver(target, { kind, who: mr.merged_by?.name ?? "GitLab", text: `${short} ${clip(mr.title, 120)}` });
						delivered += 1;
					}
				}
				// The first look only takes note of where things stand: binding an old merge request does not replay it.
				state.seen[key] = { note: Math.max(newest, seen?.note ?? 0), pipeline, state: mr.state };

				const label = labelFor(mr);
				for (const entry of tasks) {
					if (entry.label !== label) vision.tasks.bind(entry.task, { kind: "gitlab", ref, label });
				}
				followed += 1;
				} catch (error) {
					problems.push(message(error));
				}
			}
			saveJson(stateFile, state);
			lastError = problems[0] ?? "";
			return { checked: followed, delivered, problems };
		} finally {
			busy = false;
		}
	}

	const every = Number(process.env.VISION_GITLAB_POLL_MS ?? 30_000);
	const timer = setInterval(() => void poll().catch(() => undefined), every);
	timer.unref();
	vision.on("shutdown", () => clearInterval(timer));

	const status = () =>
		connection
			? { connected: true, address: connection.address, user: connection.user.username, name: connection.user.name, followed, error: lastError || null }
			: { connected: false, address: null, user: null, name: null, followed: 0, error: null };

	vision.registerSource({
		id: "gitlab",
		label: "GitLab merge requests",
		status: () => {
			if (!connection) return { on: false, detail: "Not connected. Add a token in Settings." };
			const count = followed === 1 ? "one merge request" : `${followed} merge requests`;
			const detail = `Connected as @${connection.user.username}. Checks ${count} every ${Math.round(every / 1000)} seconds.`;
			return lastError ? { on: followed > 0, detail: `${detail} Problem: ${lastError}` } : { on: true, detail };
		},
	});

	vision.registerMethod("gitlab.status", status);
	vision.registerMethod("gitlab.test", async (p) => {
		try {
			const conn = await whoAmI(param(p, "address"), param(p, "token"));
			return { ok: true, sentence: `Connected as ${conn.user.name} (@${conn.user.username}).` };
		} catch (error) {
			return { ok: false, sentence: message(error) };
		}
	});
	vision.registerMethod("gitlab.connect", async (p) => {
		connection = await whoAmI(param(p, "address"), param(p, "token"));
		lastError = "";
		await poll().catch(() => undefined);
		return status();
	});
	vision.registerMethod("gitlab.disconnect", () => {
		connection = undefined;
		lastError = "";
		return status();
	});
	vision.registerMethod("gitlab.poll", () => poll());
	vision.registerMethod("gitlab.resolve", async (p) => {
		if (!connection) throw new Error("GitLab is not connected. Add a token in Settings.");
		const parsed = parseMergeRequest(param(p, "text"));
		if (!parsed) throw new Error("Paste the merge request's link, or write it as group/project!7.");
		const mr = await fetchMergeRequest(connection, parsed.project, parsed.iid);
		return { ref: `${parsed.project}!${parsed.iid}`, label: labelFor(mr), title: mr.title };
	});
}
