import { randomBytes, timingSafeEqual } from "node:crypto";
import { chmodSync, existsSync, readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import type { VisionAPI } from "../api.js";
import { message } from "./shared.js";

/**
 * Custom webhooks: anything that can POST JSON can write into a task's flow.
 *
 *     POST http://127.0.0.1:<port>/hooks/webhooks/event
 *     Authorization: Bearer <token>            (or X-Vision-Token: <token>)
 *     { "kind": "gitlab", "ref": "!482", "event": "Pipeline", "who": "GitLab", "text": "Pipeline passed." }
 *
 * Address a task directly with `"task": "T-14"` or its key (`"task": "SAS-5555"`), or everything that binds a thing with
 * `"kind"` and `"ref"`. A key that several tasks have is answered with 409 and their ids.
 * `"wake": false` leaves a parked task parked; `"note"` adds a quiet second line.
 */
export default function webhooks(vision: VisionAPI): void {
	const tokenFile = join(vision.dataDir, "token");
	if (!existsSync(tokenFile)) {
		writeFileSync(tokenFile, randomBytes(24).toString("base64url"), { mode: 0o600 });
		chmodSync(tokenFile, 0o600);
	}
	const token = Buffer.from(readFileSync(tokenFile, "utf8").trim());

	const authorized = (headers: Record<string, string>): boolean => {
		const given = Buffer.from(headers["x-vision-token"] ?? (headers.authorization ?? "").replace(/^Bearer\s+/i, ""));
		return given.length === token.length && timingSafeEqual(given, token);
	};
	const text = (value: unknown) => (typeof value === "string" ? value.trim() : "");

	const url = vision.registerWebhook("event", (request) => {
		if (!authorized(request.headers)) return { status: 401, body: { error: "Send the token as a Bearer token or in X-Vision-Token." } };
		let payload: Record<string, unknown>;
		try {
			payload = request.json() as Record<string, unknown>;
		} catch {
			return { status: 400, body: { error: "The body must be JSON." } };
		}
		if (!text(payload.text)) return { status: 400, body: { error: 'Add "text": what happened.' } };
		const event = {
			kind: text(payload.event) || "Webhook",
			who: text(payload.who) || "Webhook",
			text: text(payload.text),
			note: text(payload.note) || null,
			...(text(payload.source) ? { source: text(payload.source) } : {}),
		};
		const options = { wake: payload.wake !== false };
		const task = text(payload.task);
		if (task) {
			let id: string | undefined;
			try {
				id = vision.tasks.find(task)?.id;
			} catch (error) {
				return { status: 409, body: { error: message(error) } };
			}
			if (!id || !vision.tasks.addEvent(id, event, options)) return { status: 404, body: { error: `No task ${task}.` } };
			return { body: { delivered: [id] } };
		}
		const kind = text(payload.kind);
		const ref = text(payload.ref);
		if (!kind || !ref) return { status: 400, body: { error: 'Add "task", or "kind" and "ref".' } };
		// No task binding it is not an error: the sender should not retry.
		return { body: { delivered: vision.deliver({ kind, ref }, event, options) } };
	});

	vision.registerSource({ id: "webhooks", label: "Custom webhooks", status: () => ({ on: true, detail: `Listening at ${url}` }) });
	vision.registerMethod("webhooks.info", () => ({ url, token: token.toString() }));
}
