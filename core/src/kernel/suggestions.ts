/**
 * Suggestions: things an extension proposes a task could bind. A suggestion is not a binding. It routes nothing and
 * writes nothing into the flow; it waits until the engineer binds it or dismisses it. A dismissed one never comes back
 * for that task, and something the task already binds is never suggested.
 */
import type { DatabaseSync } from "node:sqlite";

/** An open suggestion, as task summaries carry it. */
export interface Suggestion {
	id: number;
	/** What would be bound: the binding's kind, ref and label. */
	kind: string;
	ref: string;
	label: string;
	/** The thing's own name, when it has one: a merge request's title. */
	title: string | null;
	/** Why it is offered, in a few words: "Mentions PAY-1312". */
	reason: string;
	/** The extension that offered it, the only one that may refresh or withdraw it. */
	source: string;
	/** The thing's own date, newest first. ISO 8601. */
	at: string;
}

export interface NewSuggestion {
	kind: string;
	ref: string;
	label?: string;
	title?: string | null;
	reason: string;
	/** The binding that led here. Removing it removes the suggestion. */
	because?: { kind: string; ref: string };
	/** ISO 8601, for the order. Defaults to when it was first suggested. */
	at?: string;
}

const SCHEMA = `
CREATE TABLE IF NOT EXISTS suggestions (
	id INTEGER PRIMARY KEY AUTOINCREMENT,
	task_id TEXT NOT NULL REFERENCES tasks(id) ON DELETE CASCADE,
	owner TEXT NOT NULL,
	kind TEXT NOT NULL,
	ref TEXT NOT NULL COLLATE NOCASE,
	label TEXT NOT NULL DEFAULT '',
	title TEXT,
	reason TEXT NOT NULL,
	because_kind TEXT,
	because_ref TEXT,
	at TEXT NOT NULL,
	dismissed_at TEXT,
	UNIQUE (task_id, kind, ref)
);
`;

interface Row {
	id: number;
	owner: string;
	kind: string;
	ref: string;
	label: string;
	title: string | null;
	reason: string;
	because_kind: string | null;
	because_ref: string | null;
	at: string;
	dismissed_at: string | null;
}

export class Suggestions {
	constructor(private readonly db: DatabaseSync) {
		db.exec(SCHEMA);
	}

	/** A task's open suggestions, newest first. */
	openOf(taskId: string): Suggestion[] {
		const rows = this.db.prepare("SELECT * FROM suggestions WHERE task_id = ? AND dismissed_at IS NULL ORDER BY at DESC, id DESC").all(taskId) as unknown as Row[];
		return rows.map((row) => ({ id: row.id, kind: row.kind, ref: row.ref, label: row.label, title: row.title, reason: row.reason, source: row.owner, at: row.at }));
	}

	/** One open suggestion of this task. */
	get(taskId: string, id: number): Suggestion | undefined {
		return this.openOf(taskId).find((suggestion) => suggestion.id === id);
	}

	/** Offers a thing, or refreshes the offer. Returns whether anything changed. */
	suggest(taskId: string, owner: string, offer: NewSuggestion): boolean {
		const bound = this.db.prepare("SELECT 1 FROM bindings WHERE task_id = ? AND kind = ? AND ref = ? COLLATE NOCASE").get(taskId, offer.kind, offer.ref);
		if (bound) return false;
		const row = this.db.prepare("SELECT * FROM suggestions WHERE task_id = ? AND kind = ? AND ref = ?").get(taskId, offer.kind, offer.ref) as Row | undefined;
		// Dismissed stays dismissed. One another extension offered is already on the screen, and stays theirs.
		if (row && (row.dismissed_at !== null || row.owner !== owner)) return false;
		const given = offer.at ? new Date(offer.at) : undefined;
		const at = given && !Number.isNaN(given.getTime()) ? given.toISOString() : (row?.at ?? new Date().toISOString());
		const values = [offer.label ?? "", offer.title ?? null, offer.reason, offer.because?.kind ?? null, offer.because?.ref ?? null, at] as const;
		if (!row) {
			this.db
				.prepare("INSERT INTO suggestions (task_id, owner, kind, ref, label, title, reason, because_kind, because_ref, at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)")
				.run(taskId, owner, offer.kind, offer.ref, ...values);
			return true;
		}
		const before = [row.label, row.title, row.reason, row.because_kind, row.because_ref, row.at];
		if (values.every((value, index) => value === before[index])) return false;
		this.db.prepare("UPDATE suggestions SET label = ?, title = ?, reason = ?, because_kind = ?, because_ref = ?, at = ? WHERE id = ?").run(...values, row.id);
		return true;
	}

	/** It no longer applies. Only its owner's open offer goes; a dismissal is remembered. */
	withdraw(taskId: string, owner: string, kind: string, ref: string): boolean {
		const gone = this.db.prepare("DELETE FROM suggestions WHERE task_id = ? AND owner = ? AND kind = ? AND ref = ? AND dismissed_at IS NULL").run(taskId, owner, kind, ref);
		return Number(gone.changes) > 0;
	}

	/** The engineer's "no". Returns whether there was an open one. */
	dismiss(taskId: string, id: number): boolean {
		const set = this.db.prepare("UPDATE suggestions SET dismissed_at = ? WHERE task_id = ? AND id = ? AND dismissed_at IS NULL").run(new Date().toISOString(), taskId, id);
		return Number(set.changes) > 0;
	}

	/** The thing is bound now, so there is nothing left to offer. */
	bound(taskId: string, kind: string, ref: string): void {
		this.db.prepare("DELETE FROM suggestions WHERE task_id = ? AND kind = ? AND ref = ? AND dismissed_at IS NULL").run(taskId, kind, ref);
	}

	/** A binding was removed; what it led to no longer applies. */
	unbound(taskId: string, kind: string, ref: string): void {
		this.db.prepare("DELETE FROM suggestions WHERE task_id = ? AND because_kind = ? AND because_ref = ? COLLATE NOCASE AND dismissed_at IS NULL").run(taskId, kind, ref);
	}
}
