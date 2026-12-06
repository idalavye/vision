import { mkdirSync } from "node:fs";
import { dirname } from "node:path";
import { DatabaseSync } from "node:sqlite";
import { type Ask, Asks } from "./asks.js";
import { keyBinding, shownKey } from "./keys.js";
import { type Suggestion, Suggestions } from "./suggestions.js";

export type TaskState = "waiting" | "later" | "done";
/** What kind of thing is bound: "jira", "gitlab", "slack", "session", or whatever an extension brings ("github"). */
export type BindingKind = string;
/** Where an event came from: a binding kind, "you", "vision", or an extension's id. */
export type EventSource = string;

export interface Binding {
	kind: BindingKind;
	/** The thing bound: an issue key, `!482`, `#channel`, or a session name. */
	ref: string;
	/** Short state shown beside it: "In Review", "pipeline failed", "thread, always", "pi". */
	label: string;
	/**
	 * The thing's own page on the web, when whoever owns the kind knows it. Absent otherwise: a binding made before
	 * pages were kept, a service not connected yet, or a thing with no page (a session).
	 */
	url?: string;
}

export interface FlowEvent {
	id: number;
	/** What happened, in one word or two: "Reply", "Pipeline", "Mention". */
	kind: string;
	source: EventSource;
	who: string;
	text: string;
	note: string | null;
	/** Structured facts an extension attached, or null. The kernel stores them and does not read them. */
	detail: Record<string, unknown> | null;
	at: string;
}

export interface TaskSummary {
	id: string;
	/** What a person sees and types for it: its Jira issue's key, or the id when it binds none (./keys.ts). */
	key: string;
	title: string;
	state: TaskState;
	last: string;
	createdAt: string;
	updatedAt: string;
	bindings: Binding[];
	/** What the task is waiting on the engineer for: its open asks, the oldest first. */
	asks: Ask[];
	/** Who put it in "waiting on you". Null in another state, or when that was never recorded. */
	waitingBy: "you" | "asks" | null;
	/** How many events from outside arrived after the last one the engineer has seen. */
	unread: number;
	/** What extensions propose it could bind, newest first. */
	suggestions: Suggestion[];
}

export interface Task extends TaskSummary {
	flow: FlowEvent[];
}

export interface UnreadEvent extends FlowEvent {
	taskId: string;
	/** It was written as one that needs the engineer: it moves a parked task back to "waiting on you". */
	wakes: boolean;
}

interface TaskRow {
	id: string;
	title: string;
	state: TaskState;
	last: string;
	created_at: string;
	updated_at: string;
}

const SCHEMA = `
CREATE TABLE IF NOT EXISTS meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
CREATE TABLE IF NOT EXISTS tasks (
	id TEXT PRIMARY KEY,
	title TEXT NOT NULL,
	state TEXT NOT NULL CHECK (state IN ('waiting', 'later', 'done')),
	last TEXT NOT NULL DEFAULT '',
	created_at TEXT NOT NULL,
	updated_at TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS bindings (
	task_id TEXT NOT NULL REFERENCES tasks(id) ON DELETE CASCADE,
	kind TEXT NOT NULL,
	ref TEXT NOT NULL,
	label TEXT NOT NULL DEFAULT '',
	url TEXT,
	PRIMARY KEY (task_id, kind, ref)
);
CREATE TABLE IF NOT EXISTS events (
	id INTEGER PRIMARY KEY AUTOINCREMENT,
	task_id TEXT NOT NULL REFERENCES tasks(id) ON DELETE CASCADE,
	kind TEXT NOT NULL,
	source TEXT NOT NULL,
	who TEXT NOT NULL,
	text TEXT NOT NULL,
	note TEXT,
	detail TEXT,
	at TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS events_by_task ON events (task_id, id);
CREATE TABLE IF NOT EXISTS seen (
	task_id TEXT PRIMARY KEY REFERENCES tasks(id) ON DELETE CASCADE,
	event_id INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS wakes (event_id INTEGER PRIMARY KEY REFERENCES events(id) ON DELETE CASCADE);
`;

const EVENT_COLUMNS = "id, kind, source, who, text, note, detail, at";

type EventRow<T extends FlowEvent = FlowEvent> = Omit<T, "detail"> & { detail: string | null };

function readEvent<T extends FlowEvent>(row: EventRow<T>): T {
	let detail: FlowEvent["detail"] = null;
	try {
		detail = row.detail ? (JSON.parse(row.detail) as FlowEvent["detail"]) : null;
	} catch {
		// A detail that cannot be read costs the extra facts, not the task.
	}
	return { ...row, detail } as unknown as T;
}

/**
 * An event (`e`) that is news to the engineer: not their own and not the assistant's. Extensions write what the engineer
 * did on a service under that service's source, as "You" or "You · #channel".
 */
const OUTSIDE = "e.source NOT IN ('you', 'vision') AND e.who <> 'You' AND e.who NOT LIKE 'You · %'";

/** Vision's own state: tasks, what is bound to each, and the events that flowed into it. */
export class Store {
	private readonly db: DatabaseSync;
	readonly asks: Asks;
	readonly suggestions: Suggestions;

	constructor(file: string) {
		if (file !== ":memory:") mkdirSync(dirname(file), { recursive: true });
		this.db = new DatabaseSync(file);
		this.db.exec("PRAGMA journal_mode = WAL; PRAGMA foreign_keys = ON;");
		this.db.exec(SCHEMA);
		this.addMissingColumn("events", "detail", "TEXT");
		this.addMissingColumn("bindings", "url", "TEXT");
		this.asks = new Asks(this.db);
		// A task with no mark yet (from before marks were kept) starts read, so an update does not light everything up.
		this.db.exec("INSERT OR IGNORE INTO seen (task_id, event_id) SELECT t.id, COALESCE((SELECT MAX(id) FROM events WHERE task_id = t.id), 0) FROM tasks t");
		this.suggestions = new Suggestions(this.db);
	}

	/** There are no migrations: a database made before a nullable column existed gets it here. */
	private addMissingColumn(table: string, column: string, type: string): void {
		const columns = this.db.prepare(`PRAGMA table_info(${table})`).all() as unknown as { name: string }[];
		if (!columns.some((existing) => existing.name === column)) this.db.exec(`ALTER TABLE ${table} ADD COLUMN ${column} ${type}`);
	}

	close(): void {
		this.db.close();
	}

	/** Task ids are `T-<n>`, issued once and never reused, even after a task is deleted. */
	private nextTaskId(): string {
		const row = this.db.prepare("SELECT value FROM meta WHERE key = 'next_task'").get() as { value: string } | undefined;
		const n = row ? Number(row.value) : 1;
		this.db
			.prepare("INSERT INTO meta (key, value) VALUES ('next_task', ?) ON CONFLICT (key) DO UPDATE SET value = excluded.value")
			.run(String(n + 1));
		return `T-${n}`;
	}

	private bindingsOf(id: string): Binding[] {
		const rows = this.db.prepare("SELECT kind, ref, label, url FROM bindings WHERE task_id = ? ORDER BY rowid").all(id) as unknown as (Omit<Binding, "url"> & {
			url: string | null;
		})[];
		return rows.map(({ url, ...binding }) => (url ? { ...binding, url } : binding));
	}

	private summary(row: TaskRow): TaskSummary {
		const bindings = this.bindingsOf(row.id);
		return {
			id: row.id,
			key: shownKey(row.id, bindings),
			title: row.title,
			state: row.state,
			last: row.last,
			createdAt: row.created_at,
			updatedAt: row.updated_at,
			bindings,
			asks: this.asks.openOf(row.id),
			waitingBy: row.state === "waiting" ? this.asks.waitingBy(row.id) : null,
			unread: this.unreadCount(row.id),
			suggestions: this.suggestions.openOf(row.id),
		};
	}

	private unreadCount(id: string): number {
		const row = this.db
			.prepare(`SELECT COUNT(*) AS n FROM events e JOIN seen s ON s.task_id = e.task_id WHERE e.task_id = ? AND e.id > s.event_id AND ${OUTSIDE}`)
			.get(id) as { n: number };
		return row.n;
	}

	listTasks(): TaskSummary[] {
		const rows = this.db.prepare("SELECT * FROM tasks ORDER BY updated_at DESC").all() as unknown as TaskRow[];
		return rows.map((row) => this.summary(row));
	}

	getTask(id: string): Task | undefined {
		const row = this.db.prepare("SELECT * FROM tasks WHERE id = ?").get(id) as TaskRow | undefined;
		if (!row) return undefined;
		const events = this.db.prepare(`SELECT ${EVENT_COLUMNS} FROM events WHERE task_id = ? ORDER BY id`).all(id) as unknown as EventRow[];
		return { ...this.summary(row), flow: events.map((event) => readEvent(event)) };
	}

	/**
	 * The ids of the tasks a person means by what they typed, in any case: the task with that id, or else every task
	 * whose key it is, oldest first. More than one is the caller's to report, never to pick from.
	 */
	findIds(typed: string): string[] {
		const wanted = typed.trim().toUpperCase();
		if (this.db.prepare("SELECT 1 FROM tasks WHERE id = ?").get(wanted)) return [wanted];
		const rows = this.db.prepare("SELECT task_id, kind, ref, label FROM bindings WHERE kind = 'jira' ORDER BY rowid").all() as unknown as (Binding & {
			task_id: string;
		})[];
		const byTask = new Map<string, Binding[]>();
		for (const row of rows) byTask.set(row.task_id, [...(byTask.get(row.task_id) ?? []), row]);
		return [...byTask]
			.filter(([id, bindings]) => shownKey(id, bindings) === wanted)
			.map(([id]) => id)
			.sort((a, b) => Number(a.slice(2)) - Number(b.slice(2)));
	}

	/**
	 * Gives a task its key, changes it, or with null takes it away. A change takes the old issue's place among the
	 * bindings, so the new one is the first and gives the key; every other binding stays.
	 */
	setKey(id: string, issue: { ref: string; label: string } | null): Task | undefined {
		const task = this.getTask(id);
		if (!task) return undefined;
		const old = keyBinding(task.bindings);
		if (!issue) return old ? this.unbind(id, old.kind, old.ref) : task;
		if (!old) return this.bind(id, { kind: "jira", ref: issue.ref, label: issue.label });
		const same = (binding: Binding) => binding.kind === "jira" && binding.ref.toUpperCase() === issue.ref.toUpperCase();
		const moved = !same(old);
		// The task may bind the new issue already, further down: that binding moves up rather than being doubled.
		const twin = task.bindings.find((binding) => binding !== old && same(binding));
		const label = issue.label || (moved ? (twin?.label ?? "") : old.label);
		this.db.exec("BEGIN");
		try {
			if (twin) this.db.prepare("DELETE FROM bindings WHERE task_id = ? AND kind = 'jira' AND ref = ?").run(id, twin.ref);
			this.db.prepare("UPDATE bindings SET ref = ?, label = ? WHERE task_id = ? AND kind = 'jira' AND ref = ?").run(issue.ref, label, id, old.ref);
			this.db.exec("COMMIT");
		} catch (error) {
			this.db.exec("ROLLBACK");
			throw error;
		}
		if (moved) {
			// As if the old one had been unbound: what was asked or suggested because of it no longer applies.
			this.asks.unbound(id, "jira", old.ref);
			this.suggestions.unbound(id, "jira", old.ref);
		}
		this.suggestions.bound(id, "jira", issue.ref);
		return this.getTask(id);
	}

	createTask(title: string, state: TaskState = "later"): Task {
		const now = new Date().toISOString();
		this.db.exec("BEGIN");
		try {
			const id = this.nextTaskId();
			this.db
				.prepare("INSERT INTO tasks (id, title, state, last, created_at, updated_at) VALUES (?, ?, ?, '', ?, ?)")
				.run(id, title, state, now, now);
			this.asks.moved(id, state);
			this.db.prepare("INSERT INTO seen (task_id, event_id) VALUES (?, 0)").run(id);
			this.db.exec("COMMIT");
			return this.getTask(id) as Task;
		} catch (error) {
			this.db.exec("ROLLBACK");
			throw error;
		}
	}

	setState(id: string, state: TaskState): Task | undefined {
		const set = this.db.prepare("UPDATE tasks SET state = ?, updated_at = ? WHERE id = ?").run(state, new Date().toISOString(), id);
		if (set.changes) this.asks.moved(id, state);
		return this.getTask(id);
	}

	bind(id: string, binding: Binding): Task | undefined {
		if (!this.getTask(id)) return undefined;
		// Binding again without an address keeps the one already known.
		this.db
			.prepare(
				"INSERT INTO bindings (task_id, kind, ref, label, url) VALUES (?, ?, ?, ?, ?) ON CONFLICT (task_id, kind, ref) DO UPDATE SET label = excluded.label, url = COALESCE(excluded.url, bindings.url)",
			)
			.run(id, binding.kind, binding.ref, binding.label, binding.url || null);
		this.suggestions.bound(id, binding.kind, binding.ref);
		return this.getTask(id);
	}

	unbind(id: string, kind: BindingKind, ref: string): Task | undefined {
		this.db.prepare("DELETE FROM bindings WHERE task_id = ? AND kind = ? AND ref = ?").run(id, kind, ref);
		this.asks.unbound(id, kind, ref);
		this.suggestions.unbound(id, kind, ref);
		return this.getTask(id);
	}

	/**
	 * Removes a task and everything kept for it, and returns what it bound; undefined when there is no such task. Every
	 * table with a task's rows declares `ON DELETE CASCADE` (`wakes` through `events`), so this one statement is the
	 * whole removal, and one transaction. A new table keyed by task has to declare it too. `next_task` stays where it is.
	 */
	deleteTask(id: string): Binding[] | undefined {
		const task = this.getTask(id);
		if (!task) return undefined;
		this.db.prepare("DELETE FROM tasks WHERE id = ?").run(id);
		return task.bindings;
	}

	/** Every task that has this thing bound, for routing an incoming event to its tasks. */
	tasksBoundTo(kind: BindingKind, ref: string): string[] {
		const rows = this.db.prepare("SELECT task_id FROM bindings WHERE kind = ? AND ref = ? COLLATE NOCASE").all(kind, ref) as unknown as {
			task_id: string;
		}[];
		return rows.map((row) => row.task_id);
	}

	/** Appends to a task's flow. `wake` moves a parked task back to "waiting on you". */
	addEvent(
		id: string,
		event: Omit<FlowEvent, "id" | "at" | "note" | "detail"> & { note?: string | null; detail?: FlowEvent["detail"]; at?: string },
		wake = false,
	): Task | undefined {
		const task = this.getTask(id);
		if (!task) return undefined;
		const at = event.at ?? new Date().toISOString();
		const written = this.db
			.prepare("INSERT INTO events (task_id, kind, source, who, text, note, detail, at) VALUES (?, ?, ?, ?, ?, ?, ?, ?)")
			.run(id, event.kind, event.source, event.who, event.text, event.note ?? null, event.detail ? JSON.stringify(event.detail) : null, at);
		if (wake) this.db.prepare("INSERT INTO wakes (event_id) VALUES (?)").run(written.lastInsertRowid);
		const state: TaskState = wake && task.state !== "waiting" ? "waiting" : task.state;
		this.db.prepare("UPDATE tasks SET last = ?, state = ?, updated_at = ? WHERE id = ?").run(`${event.kind}: ${event.text}`, state, at, id);
		return this.getTask(id);
	}

	/** Remembers an event as one that needs the engineer, whether or not it moved the task. */
	rememberWake(eventId: number): void {
		this.db.prepare("INSERT OR IGNORE INTO wakes (event_id) VALUES (?)").run(eventId);
	}

	/**
	 * Marks the task's flow as seen up to `upTo`, or to its newest event. The mark only moves forward. Returns whether it
	 * moved.
	 */
	markSeen(id: string, upTo?: number): boolean {
		const row = this.db.prepare("SELECT COALESCE(MAX(id), 0) AS newest FROM events WHERE task_id = ?").get(id) as { newest: number };
		const mark = upTo === undefined ? row.newest : Math.min(upTo, row.newest);
		const result = this.db.prepare("UPDATE seen SET event_id = ? WHERE task_id = ? AND event_id < ?").run(mark, id, mark);
		return Number(result.changes) > 0;
	}

	/** Unread events from outside with an id above `after`, across every task, oldest first. */
	unreadEvents(after = 0): UnreadEvent[] {
		const rows = this.db
			.prepare(
				`SELECT e.id, e.task_id AS taskId, e.kind, e.source, e.who, e.text, e.note, e.at, w.event_id IS NOT NULL AS wakes
				FROM events e JOIN seen s ON s.task_id = e.task_id LEFT JOIN wakes w ON w.event_id = e.id
				WHERE e.id > ? AND e.id > s.event_id AND ${OUTSIDE} ORDER BY e.id`,
			)
			.all(after) as unknown as (Omit<UnreadEvent, "wakes"> & { wakes: number })[];
		return rows.map((row) => ({ ...row, wakes: row.wakes === 1 }));
	}

	/** The newest events across every task, newest first: the "live" stream on Home. */
	recentEvents(limit = 20): (FlowEvent & { taskId: string; unread: boolean })[] {
		type Recent = FlowEvent & { taskId: string };
		const rows = this.db
			.prepare(
				`SELECT e.id, e.task_id AS taskId, e.kind, e.source, e.who, e.text, e.note, e.detail, e.at, e.id > s.event_id AND ${OUTSIDE} AS unread
				FROM events e JOIN seen s ON s.task_id = e.task_id ORDER BY e.id DESC LIMIT ?`,
			)
			.all(limit) as unknown as (EventRow<Recent> & { unread: number })[];
		return rows.map(({ unread, ...row }) => ({ ...readEvent<Recent>(row as EventRow<Recent>), unread: unread === 1 }));
	}
}
