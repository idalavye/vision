/**
 * The extension API. An extension is a module whose default export takes this object and registers what it brings:
 *
 *     import type { VisionAPI } from "vision-core/api";
 *
 *     export default function (vision: VisionAPI) {
 *         vision.registerWebhook("push", (request) => {
 *             const push = request.json() as { ref: string; pusher: string };
 *             vision.deliver({ kind: "github", ref: push.ref }, { kind: "Push", who: push.pusher, text: "New commits." });
 *         });
 *     }
 *
 * The kernel owns tasks, bindings, suggestions, events, asks, the app's RPC channel and the webhook listener. Everything else (the chat
 * assistant, the session readers, custom webhooks, and later GitHub, GitLab, Jira, Slack) is an extension.
 */
import type { Ask, NewAsk } from "./kernel/asks.js";
import type { NewSuggestion, Suggestion } from "./kernel/suggestions.js";
import type { Binding, FlowEvent, Task, TaskState, TaskSummary } from "./kernel/store.js";

export type { Ask, NewAsk };
export type { NewSuggestion, Suggestion };
export type { Binding, FlowEvent, Task, TaskState, TaskSummary };

/** Something that happened, to be written into a task's flow. */
export interface NewEvent {
	/** What happened, in a word or two: "Reply", "Pipeline", "Mention". */
	kind: string;
	who: string;
	text: string;
	note?: string | null;
	/**
	 * Structured facts about the event, as the extension defines them, kept as JSON and handed to the app as they are.
	 * GitLab puts a comment's thread here. Never a token.
	 */
	detail?: Record<string, unknown> | null;
	/** Where it came from; decides the glyph. Defaults to the binding kind it was delivered to, or the extension's id. */
	source?: string;
	/** ISO 8601. Defaults to now. */
	at?: string;
}

export interface EventOptions {
	/**
	 * Move a parked task back to "waiting on you". The kernel opens a "Look at: …" ask for the event, unless the
	 * extension called `asks.replaceWake()`.
	 */
	wake?: boolean;
}

/** One line on the Watching screen: something this extension keeps an eye on. */
export interface Source {
	id: string;
	label: string;
	status(): { on: boolean; detail: string };
}

export type SessionRole = "task" | "review" | "qa";
export type SessionState = "working" | "waiting" | "idle";

/** A coding-agent session running in a terminal. */
export interface AgentSession {
	/** Which tool runs it: "pi", "opencode". */
	tool: string;
	id: string;
	/** The display name you gave it, if any. */
	name: string | null;
	cwd: string;
	file: string;
	startedAt: string;
	lastActivityAt: string;
	state: SessionState;
	/** Parsed from the name: `PAY-1287`, `review PAY-1312`, `qa PAY-1298`. */
	role: SessionRole | null;
	issue: string | null;
}

export interface SessionProvider {
	id: string;
	list(): AgentSession[];
}

export interface WebhookRequest {
	/** Header names are lower-case. */
	headers: Record<string, string>;
	query: URLSearchParams;
	body: Buffer;
	/** The body parsed as JSON; throws when it is not JSON. */
	json(): unknown;
}

export interface WebhookResponse {
	status?: number;
	body?: unknown;
}

export type WebhookHandler = (request: WebhookRequest) => WebhookResponse | void | Promise<WebhookResponse | void>;

/** A JSON-RPC method the app can call. Throw an `Error` and its message reaches the app. */
export type MethodHandler = (params: Record<string, unknown>) => unknown | Promise<unknown>;

export interface VisionEvents {
	/** An event was written into a task's flow, by anyone. */
	"task.event": { task: Task; event: FlowEvent; woke: boolean };
	/** A task was created, bound, unbound or changed state. `id` is null when many changed at once. */
	"task.changed": { id: string | null };
	/** The engineer deleted a task. It is already gone, so this carries what it bound. */
	"task.deleted": { id: string; bindings: Binding[] };
	/** The core is stopping; close what you opened. */
	shutdown: undefined;
}

export interface VisionAPI {
	/** This extension's id. */
	readonly id: string;
	/** A folder of this extension's own, for its files. */
	readonly dataDir: string;
	log(...args: unknown[]): void;

	readonly tasks: {
		list(): TaskSummary[];
		get(id: string): Task | undefined;
		create(title: string, state?: TaskState): Task;
		setState(id: string, state: TaskState): Task | undefined;
		bind(id: string, binding: Binding): Task | undefined;
		unbind(id: string, kind: string, ref: string): Task | undefined;
		/** The ids of every task that binds this thing. */
		boundTo(kind: string, ref: string): string[];
		addEvent(id: string, event: NewEvent, options?: EventOptions): Task | undefined;
		/**
		 * Proposes something the task could bind, or refreshes the proposal. The engineer binds or dismisses it. Nothing
		 * happens for a thing the task already binds or has dismissed.
		 */
		suggest(id: string, suggestion: NewSuggestion): Task | undefined;
		/** A proposal of this extension's no longer applies. */
		withdrawSuggestion(id: string, kind: string, ref: string): Task | undefined;
	};

	/** What a task is waiting on the engineer for. Keys are this extension's own. */
	readonly asks: {
		/** Opens an ask, or refreshes the one with this key. A new one moves the task to "waiting on you". */
		open(taskId: string, ask: NewAsk): Task | undefined;
		/** The thing is done. When no ask is left, a task that asks moved to waiting goes back to "can wait". */
		settle(taskId: string, key: string): Task | undefined;
		/** Says this extension opens its own asks: from now on `wake` on its events does nothing. */
		replaceWake(): void;
	};

	/**
	 * Routes something that happened outside to every task that binds `ref`: a reply on `gitlab !482` lands in each task
	 * that binds that merge request. Returns the ids of the tasks it reached.
	 */
	deliver(target: { kind: string; ref: string }, event: NewEvent, options?: EventOptions): string[];

	on<K extends keyof VisionEvents>(event: K, handler: (payload: VisionEvents[K]) => void | Promise<void>): void;

	/** Adds a line to the Watching screen. */
	registerSource(source: Source): void;
	/** Adds a place sessions are read from. */
	registerSessions(provider: SessionProvider): void;
	/** Adds a JSON-RPC method for the app. Names are global; prefix yours with your id (`github.repos`). */
	registerMethod(name: string, handler: MethodHandler): void;
	/** Listens for `POST <returned URL>` on this computer. Returns the full URL, `http://127.0.0.1:<port>/hooks/<id>/<name>`. */
	registerWebhook(name: string, handler: WebhookHandler): string;
	/** Pushes a JSON-RPC notification to the app. */
	notify(method: string, params: unknown): void;
}

export type Extension = (vision: VisionAPI) => void | Promise<void>;
