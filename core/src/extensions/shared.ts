/** Small things the service extensions (GitLab, Slack) share. */
import { existsSync, readFileSync, renameSync, writeFileSync } from "node:fs";
import type { TaskSummary, VisionAPI } from "../api.js";

const LOOPBACK = new Set(["127.0.0.1", "localhost", "[::1]", "::1"]);

/** A service's address, checked: https anywhere, http on this computer only. No trailing slash. Throws a sentence. */
export function serviceAddress(address: string, fallback: string): string {
	const typed = address.trim() || fallback;
	let url: URL;
	try {
		url = new URL(typed);
	} catch {
		throw new Error("That is not an address. Start it with https://.");
	}
	if (!(url.protocol === "https:" || (url.protocol === "http:" && LOOPBACK.has(url.hostname)))) {
		throw new Error("Use an https:// address, or http:// for this computer only.");
	}
	return typed.replace(/\/+$/, "");
}

export function loadJson<T>(file: string, fallback: T): T {
	if (!existsSync(file)) return fallback;
	try {
		return JSON.parse(readFileSync(file, "utf8")) as T;
	} catch {
		return fallback;
	}
}

export function saveJson(file: string, value: unknown): void {
	// Written beside the file and moved into place: a reader, or a crash, never meets half a file.
	const half = `${file}.${process.pid}.tmp`;
	writeFileSync(half, `${JSON.stringify(value, null, 2)}\n`, { mode: 0o600 });
	renameSync(half, file);
}

export const param = (params: Record<string, unknown>, key: string): string => (typeof params[key] === "string" ? (params[key] as string).trim() : "");

/** One line, cut to length, for an event's text. */
export function clip(text: string, max = 320): string {
	const line = text.replace(/\s+/g, " ").trim();
	return line.length > max ? `${line.slice(0, max - 1).trimEnd()}…` : line;
}

/** A string argument a model gave a tool, trimmed; empty when it gave none. */
export const arg = (args: Record<string, unknown>, key: string): string => (typeof args[key] === "string" ? (args[key] as string).trim() : "");

/** The schema of a tool that takes these strings, all required. */
export const takes = (properties: Record<string, string>): Record<string, unknown> => ({
	type: "object",
	properties: Object.fromEntries(Object.entries(properties).map(([name, description]) => [name, { type: "string", description }])),
	required: Object.keys(properties),
	additionalProperties: false,
});

/** Longer text for a tool's answer: lines kept, cut to length. */
export function excerpt(text: string, max: number): string {
	const kept = text.trim().replace(/\n{3,}/g, "\n\n");
	return kept.length > max ? `${kept.slice(0, max - 1).trimEnd()}…` : kept;
}

/**
 * Gives this kind's bindings the address of their page, wherever `pageOf` can tell it from what is already known:
 * nothing is asked of the service here. A binding whose page it cannot tell keeps the address it had. This runs by
 * itself when a task changes, so a new binding is linked at once; call what it returns after a poll has learned more.
 */
export function linkBindings(vision: VisionAPI, kind: string, pageOf: (ref: string) => string | undefined): () => void {
	// Binding announces a change, which would come straight back here.
	let linking = false;
	const link = (tasks: TaskSummary[]) => {
		if (linking) return;
		linking = true;
		try {
			for (const task of tasks) {
				for (const binding of task.bindings) {
					const url = binding.kind === kind ? pageOf(binding.ref) : undefined;
					if (url && url !== binding.url) vision.tasks.bind(task.id, { ...binding, url });
				}
			}
		} finally {
			linking = false;
		}
	};
	vision.on("task.changed", ({ id }) => {
		const task = id ? vision.tasks.get(id) : undefined;
		link(task ? [task] : vision.tasks.list());
	});
	return () => link(vision.tasks.list());
}

export const message = (error: unknown): string => (error instanceof Error ? error.message : String(error));

/** A task as the assistant and sessions are told of it: its key, with the id beside it, which tools and files use. */
export const nameOf = (task: { id: string; key: string }): string => (task.key === task.id ? task.id : `${task.key} (id ${task.id})`);
