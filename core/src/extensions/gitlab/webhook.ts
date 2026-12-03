/**
 * Instant updates: GitLab's project webhook, as an option beside polling.
 *
 *     POST http://127.0.0.1:<port>/hooks/gitlab/events
 *     X-Gitlab-Token: <the secret in extension-data/gitlab/webhook-token>
 *
 * A webhook is only a signal. It says which merge request something happened on, and that one is read through the API
 * at once, by the same code the poll runs. So both paths write the same events, share one record of what has been seen
 * (nothing appears twice, whichever got there first), and nothing a payload says is ever written into a task. The only
 * fields read are `object_kind`, `project.path_with_namespace`, `object_attributes.noteable_type`,
 * `object_attributes.iid` and `merge_request.iid`.
 *
 * Polling stays on as the safety net. A project that sent an event in the last 20 rounds (10 minutes) has its merge
 * requests polled every 10th round (5 minutes); every other one is polled each round, as without a webhook. What was
 * heard is kept in memory only, so after a restart everything is read straight away.
 */
import { randomBytes, timingSafeEqual } from "node:crypto";
import { chmodSync, existsSync, readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { setTimeout as sleep } from "node:timers/promises";
import type { VisionAPI } from "../../api.js";
import { loadJson, saveJson } from "../shared.js";

interface Reader {
	/** How often the poll runs, in milliseconds. */
	every: number;
	connected(): boolean;
	/** A read is running; another one started now would do nothing. */
	busy(): boolean;
	/** Reads the bound merge requests `wanted` picks, by lower-cased ref, and delivers what is new. */
	read(wanted: (key: string) => boolean): Promise<{ delivered: number }>;
}

/** The parts of GitLab's note, merge request and pipeline payloads that say where something happened. */
interface Payload {
	object_kind?: string;
	project?: { path_with_namespace?: string };
	object_attributes?: { iid?: number; noteable_type?: string };
	merge_request?: { iid?: number } | null;
}

/** GitLab's own record may trail its webhook; one more look this much later covers it. */
const SECOND_LOOK_MS = 3_000;

const span = (ms: number): string => (ms < 120_000 ? `${Math.round(ms / 1000)} seconds` : `${Math.round(ms / 60_000)} minutes`);

export function instantUpdates(vision: VisionAPI, reader: Reader) {
	const secretFile = join(vision.dataDir, "webhook-token");
	const stateFile = join(vision.dataDir, "webhook.json");
	const state = loadJson<{ lastEventAt: string | null }>(stateFile, { lastEventAt: null });
	/** The app's setting, handed over with `gitlab.setWebhook`. */
	let on = false;
	let secret = "";
	/** When each project last sent an event, and when each merge request was last read. This run only. */
	const heard = new Map<string, number>();
	const readAt = new Map<string, number>();
	const waiting = new Set<string>();
	let draining = false;
	const stop = new AbortController();
	vision.on("shutdown", () => stop.abort());

	function newSecret(): void {
		secret = randomBytes(24).toString("base64url");
		writeFileSync(secretFile, secret, { mode: 0o600 });
		chmodSync(secretFile, 0o600);
	}
	if (existsSync(secretFile)) secret = readFileSync(secretFile, "utf8").trim();
	if (!secret) newSecret();

	const authorized = (given: string): boolean => {
		const left = Buffer.from(given);
		const right = Buffer.from(secret);
		return left.length === right.length && timingSafeEqual(left, right);
	};

	async function readNow(keys: Set<string>): Promise<number> {
		while (reader.busy()) await sleep(100, undefined, { signal: stop.signal });
		// Switched off while this one waited.
		if (!on) return 0;
		return (await reader.read((key) => keys.has(key))).delivered;
	}

	/** One read at a time; events that arrive meanwhile are gathered into the next one. */
	async function drain(): Promise<void> {
		if (draining) return;
		draining = true;
		try {
			while (waiting.size > 0) {
				const keys = new Set(waiting);
				waiting.clear();
				if ((await readNow(keys)) > 0) continue;
				void sleep(SECOND_LOOK_MS, undefined, { signal: stop.signal, ref: false })
					.then(() => readNow(keys))
					.catch(() => undefined);
			}
		} finally {
			draining = false;
		}
	}

	/** The bound merge requests a payload is about, by lower-cased ref. A branch pipeline names none: all of its project's. */
	function concerned(payload: Payload, project: string): string[] {
		const kind = payload.object_kind;
		if (kind === "note" && payload.object_attributes?.noteable_type !== "MergeRequest") return [];
		const iid = kind === "merge_request" ? payload.object_attributes?.iid : payload.merge_request?.iid;
		if (!iid && kind !== "pipeline") return [];
		const bound = vision.tasks.list().flatMap((task) => task.bindings.filter((binding) => binding.kind === "gitlab").map((binding) => binding.ref.toLowerCase()));
		return bound.filter((key) => (iid ? key === `${project}!${iid}` : key.startsWith(`${project}!`)));
	}

	const url = vision.registerWebhook("events", (request) => {
		// Checked before the body is looked at.
		if (!authorized(request.headers["x-gitlab-token"] ?? "")) return { status: 401, body: { error: "Set Vision's secret token on this webhook." } };
		if (!on) return { body: { ok: true } };
		let payload: Payload;
		try {
			payload = (request.json() ?? {}) as Payload;
		} catch {
			return { status: 400, body: { error: "The body must be JSON." } };
		}
		state.lastEventAt = new Date().toISOString();
		saveJson(stateFile, state);
		const project = String(payload.project?.path_with_namespace ?? "").toLowerCase();
		if (project && ["note", "merge_request", "pipeline"].includes(payload.object_kind ?? "")) {
			heard.set(project, Date.now());
			if (reader.connected()) {
				// Answered before reading: GitLab expects a quick reply, and an unbound merge request is simply dropped.
				for (const key of concerned(payload, project)) waiting.add(key);
				void drain().catch((error) => {
					if (!stop.signal.aborted) vision.log("reading after a webhook failed:", error);
				});
			}
		}
		vision.notify("gitlab.changed", {});
		return { body: { ok: true } };
	});

	const status = () => ({ on, lastEventAt: state.lastEventAt });
	const info = () => ({ ...status(), url, token: secret });
	vision.registerMethod("gitlab.webhook", info);
	vision.registerMethod("gitlab.setWebhook", (p) => {
		on = p.on === true;
		if (!on) heard.clear();
		return info();
	});
	vision.registerMethod("gitlab.rotateWebhookSecret", () => {
		newSecret();
		return info();
	});

	return {
		status,
		/** Whether the periodic round should read this merge request now. */
		due(key: string): boolean {
			const project = key.slice(0, key.lastIndexOf("!"));
			const quiet = Date.now() - (heard.get(project) ?? 0) >= reader.every * 20;
			return !on || quiet || Date.now() - (readAt.get(key) ?? 0) >= reader.every * 10;
		},
		/** Keeps when a merge request was last read; one that failed is due again at the next round. */
		wasRead(key: string, ok: boolean): void {
			if (ok) readAt.set(key, Date.now());
			else readAt.delete(key);
		},
		hasRead: (key: string): boolean => readAt.has(key),
		/** The Watching screen's sentence about how Vision is listening to `count` merge requests. */
		listening(count: string): string {
			if (!on) return `Checks ${count} every ${span(reader.every)}.`;
			const slower = state.lastEventAt ? `, every ${span(reader.every * 10)} for projects that are sending events` : "";
			return `Listens for GitLab's webhook${state.lastEventAt ? "" : " (no events yet)"}; also checks ${count} every ${span(reader.every)}${slower}.`;
		},
	};
}
