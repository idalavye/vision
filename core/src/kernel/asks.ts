/**
 * Asks: what a task is waiting on the engineer for. An ask is one sentence saying what is expected, kept by a stable
 * key so that saying it again changes nothing. A task's open asks are the answer to "why is this waiting?".
 *
 * Asks also move their task. A new one moves it to "waiting on you"; when the last open one settles, the task goes back
 * to "can wait", unless it was you who put it in waiting.
 */
import type { DatabaseSync } from "node:sqlite";
import type { TaskState } from "./store.js";

/** An open ask, as task summaries carry it. */
export interface Ask {
	id: number;
	key: string;
	/** What is expected, in one sentence. */
	text: string;
	/** Where it came from; decides the glyph. */
	source: string;
	/** What it takes to get there. `ref` is the binding it is about: unbinding that settles the ask. */
	detail: Record<string, unknown> | null;
	openedAt: string;
}

export interface NewAsk {
	/** Names the thing asked about, the same every time it is seen. */
	key: string;
	text: string;
	/**
	 * Which occurrence of it this is: a note's id, a pipeline's id. A new mark wakes the task again, and reopens an ask
	 * the engineer settled by hand. Without one, an ask settled by hand stays settled.
	 */
	mark?: string;
	/** Defaults to the extension's id. */
	source?: string;
	/** Since when, ISO 8601. Defaults to now. */
	at?: string;
	detail?: Record<string, unknown> | null;
}

/** Who settled an ask: the engineer, or whatever saw that the thing is done. */
export type SettledBy = "you" | "extension";

const SCHEMA = `
CREATE TABLE IF NOT EXISTS asks (
	id INTEGER PRIMARY KEY AUTOINCREMENT,
	task_id TEXT NOT NULL REFERENCES tasks(id) ON DELETE CASCADE,
	owner TEXT NOT NULL,
	key TEXT NOT NULL,
	text TEXT NOT NULL,
	source TEXT NOT NULL,
	mark TEXT,
	detail TEXT,
	opened_at TEXT NOT NULL,
	settled_at TEXT,
	settled_by TEXT CHECK (settled_by IN ('you', 'extension')),
	UNIQUE (task_id, owner, key)
);
CREATE TABLE IF NOT EXISTS waits (
	task_id TEXT PRIMARY KEY REFERENCES tasks(id) ON DELETE CASCADE,
	by TEXT NOT NULL CHECK (by IN ('you', 'asks'))
);
`;

interface Row {
	id: number;
	task_id: string;
	key: string;
	text: string;
	source: string;
	mark: string | null;
	detail: string | null;
	opened_at: string;
	settled_at: string | null;
	settled_by: SettledBy | null;
}

export class Asks {
	constructor(private readonly db: DatabaseSync) {
		db.exec(SCHEMA);
	}

	/** A task's open asks, the one that has waited longest first. */
	openOf(taskId: string): Ask[] {
		const rows = this.db.prepare("SELECT * FROM asks WHERE task_id = ? AND settled_at IS NULL ORDER BY opened_at, id").all(taskId) as unknown as Row[];
		return rows.map((row) => ({
			id: row.id,
			key: row.key,
			text: row.text,
			source: row.source,
			detail: row.detail ? (JSON.parse(row.detail) as Record<string, unknown>) : null,
			openedAt: row.opened_at,
		}));
	}

	/** Who put the task in "waiting on you", when that is known. */
	waitingBy(taskId: string): "you" | "asks" | null {
		const row = this.db.prepare("SELECT by FROM waits WHERE task_id = ?").get(taskId) as { by: "you" | "asks" } | undefined;
		return row?.by ?? null;
	}

	/** Opens an ask, or refreshes the one with this key. Returns whether anything changed. */
	open(taskId: string, owner: string, ask: NewAsk & { source: string }): boolean {
		const row = this.db.prepare("SELECT * FROM asks WHERE task_id = ? AND owner = ? AND key = ?").get(taskId, owner, ask.key) as Row | undefined;
		const mark = ask.mark ?? null;
		const detail = ask.detail ? JSON.stringify(ask.detail) : null;
		const given = ask.at ? new Date(ask.at) : new Date();
		const since = (Number.isNaN(given.getTime()) ? new Date() : given).toISOString();
		if (!row) {
			this.db
				.prepare("INSERT INTO asks (task_id, owner, key, text, source, mark, detail, opened_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?)")
				.run(taskId, owner, ask.key, ask.text, ask.source, mark, detail, since);
			this.wake(taskId);
			return true;
		}
		const same = row.mark === mark;
		const open = row.settled_at === null;
		// What you settled by hand stays settled until there is something new.
		if (!open && row.settled_by === "you" && same) return false;
		if (open && same && row.text === ask.text && row.source === ask.source && row.detail === detail) return false;
		this.db
			.prepare("UPDATE asks SET text = ?, source = ?, mark = ?, detail = ?, opened_at = ?, settled_at = NULL, settled_by = NULL WHERE id = ?")
			.run(ask.text, ask.source, mark, detail, open ? row.opened_at : since, row.id);
		if (!open || !same) this.wake(taskId);
		return true;
	}

	/** Settles the ask with this key. Returns whether an open one was settled. */
	settle(taskId: string, owner: string, key: string, by: SettledBy): boolean {
		const row = this.db.prepare("SELECT * FROM asks WHERE task_id = ? AND owner = ? AND key = ?").get(taskId, owner, key) as Row | undefined;
		return row ? this.close(row, by) : false;
	}

	/** The engineer's own "Done" or "Not needed". */
	settleById(taskId: string, id: number): boolean {
		const row = this.db.prepare("SELECT * FROM asks WHERE task_id = ? AND id = ?").get(taskId, id) as Row | undefined;
		if (row) this.close(row, "you");
		return row !== undefined;
	}

	/** The engineer or an extension set the state outright, so asks no longer own it. A done task asks nothing. */
	moved(taskId: string, state: TaskState): void {
		if (state === "waiting") this.record(taskId, "you");
		else this.db.prepare("DELETE FROM waits WHERE task_id = ?").run(taskId);
		if (state === "done") {
			this.db.prepare("UPDATE asks SET settled_at = ?, settled_by = 'you' WHERE task_id = ? AND settled_at IS NULL").run(new Date().toISOString(), taskId);
		}
	}

	/** A binding was removed; what was asked about it no longer is. */
	unbound(taskId: string, kind: string, ref: string): void {
		const rows = this.db
			.prepare("SELECT * FROM asks WHERE task_id = ? AND source = ? AND settled_at IS NULL AND json_extract(detail, '$.ref') = ?")
			.all(taskId, kind, ref) as unknown as Row[];
		for (const row of rows) this.close(row, "extension");
	}

	private record(taskId: string, by: "you" | "asks"): void {
		this.db.prepare("INSERT INTO waits (task_id, by) VALUES (?, ?) ON CONFLICT (task_id) DO UPDATE SET by = excluded.by").run(taskId, by);
	}

	private wake(taskId: string): void {
		const moved = this.db
			.prepare("UPDATE tasks SET state = 'waiting', updated_at = ? WHERE id = ? AND state != 'waiting'")
			.run(new Date().toISOString(), taskId);
		if (moved.changes) this.record(taskId, "asks");
	}

	private close(row: Row, by: SettledBy): boolean {
		if (row.settled_at !== null) {
			// Dismissed by hand, and now really done: the same thing happening again may ask again.
			if (by === "extension") this.db.prepare("UPDATE asks SET settled_by = 'extension' WHERE id = ?").run(row.id);
			return false;
		}
		const now = new Date().toISOString();
		this.db.prepare("UPDATE asks SET settled_at = ?, settled_by = ? WHERE id = ?").run(now, by, row.id);
		if (this.openOf(row.task_id).length === 0 && this.waitingBy(row.task_id) === "asks") {
			this.db.prepare("UPDATE tasks SET state = 'later', updated_at = ? WHERE id = ? AND state = 'waiting'").run(now, row.task_id);
			this.db.prepare("DELETE FROM waits WHERE task_id = ?").run(row.task_id);
		}
		return true;
	}
}
