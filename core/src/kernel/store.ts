import { mkdirSync } from "node:fs";
import { dirname } from "node:path";
import { DatabaseSync } from "node:sqlite";
import { type Ask, Asks } from "./asks.js";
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
	/** What extensions propose it could bind, newest first. */
	suggestions: Suggestion[];
}

export interface Task extends TaskSummary {
	flow: FlowEvent[];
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
		this.asks = new Asks(this.db);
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
		return this.db.prepare("SELECT kind, ref, label FROM bindings WHERE task_id = ? ORDER BY rowid").all(id) as unknown as Binding[];
	}

	private summary(row: TaskRow): TaskSummary {
		return {
			id: row.id,
			title: row.title,
			state: row.state,
			last: row.last,
			createdAt: row.created_at,
			updatedAt: row.updated_at,
			bindings: this.bindingsOf(row.id),
			asks: this.asks.openOf(row.id),
			waitingBy: row.state === "waiting" ? this.asks.waitingBy(row.id) : null,
			suggestions: this.suggestions.openOf(row.id),
		};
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

	createTask(title: string, state: TaskState = "later"): Task {
		const now = new Date().toISOString();
		this.db.exec("BEGIN");
		try {
			const id = this.nextTaskId();
			this.db
				.prepare("INSERT INTO tasks (id, title, state, last, created_at, updated_at) VALUES (?, ?, ?, '', ?, ?)")
				.run(id, title, state, now, now);
			this.asks.moved(id, state);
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
		this.db
			.prepare(
				"INSERT INTO bindings (task_id, kind, ref, label) VALUES (?, ?, ?, ?) ON CONFLICT (task_id, kind, ref) DO UPDATE SET label = excluded.label",
			)
			.run(id, binding.kind, binding.ref, binding.label);
		this.suggestions.bound(id, binding.kind, binding.ref);
		return this.getTask(id);
	}

	unbind(id: string, kind: BindingKind, ref: string): Task | undefined {
		this.db.prepare("DELETE FROM bindings WHERE task_id = ? AND kind = ? AND ref = ?").run(id, kind, ref);
		this.asks.unbound(id, kind, ref);
		this.suggestions.unbound(id, kind, ref);
		return this.getTask(id);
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
		this.db
			.prepare("INSERT INTO events (task_id, kind, source, who, text, note, detail, at) VALUES (?, ?, ?, ?, ?, ?, ?, ?)")
			.run(id, event.kind, event.source, event.who, event.text, event.note ?? null, event.detail ? JSON.stringify(event.detail) : null, at);
		const state: TaskState = wake && task.state !== "waiting" ? "waiting" : task.state;
		this.db.prepare("UPDATE tasks SET last = ?, state = ?, updated_at = ? WHERE id = ?").run(`${event.kind}: ${event.text}`, state, at, id);
		return this.getTask(id);
	}

	/** The newest events across every task, newest first: the "live" stream on Home. */
	recentEvents(limit = 20): (FlowEvent & { taskId: string })[] {
		const events = this.db
			.prepare(`SELECT task_id AS taskId, ${EVENT_COLUMNS} FROM events ORDER BY id DESC LIMIT ?`)
			.all(limit) as unknown as EventRow<FlowEvent & { taskId: string }>[];
		return events.map((event) => readEvent<FlowEvent & { taskId: string }>(event));
	}
}
