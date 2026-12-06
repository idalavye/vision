import { existsSync, mkdirSync, readdirSync, statSync } from "node:fs";
import { basename, extname, join } from "node:path";
import { pathToFileURL } from "node:url";
import type { AgentSession, AssistantTool, EventOptions, Extension, Issue, NewEvent, ReadKey, SessionProvider, Source, VisionAPI, VisionEvents } from "../api.js";
import { HookServer } from "./hooks.js";
import { RpcError, RpcServer, str } from "./rpc.js";
import { type FlowEvent, Store, type Task, type TaskState } from "./store.js";

const STATES: TaskState[] = ["waiting", "later", "done"];
const NAME = /^[a-z][a-z0-9-]*$/;

export interface ExtensionInfo {
	id: string;
	/** "built-in", or the file it was loaded from. */
	origin: string;
	/** Why it did not load, when it did not. */
	error: string | null;
	methods: string[];
	webhooks: string[];
	sources: string[];
}

type Listener = (payload: never) => void | Promise<void>;

/**
 * The kernel: tasks, bindings, suggestions, events and asks in SQLite, the JSON-RPC channel to the app, the webhook listener, and the
 * extension host. It knows nothing about any one service; extensions bring those.
 */
export class Kernel {
	readonly store: Store;
	readonly rpc = new RpcServer();
	private readonly hooks: HookServer;
	private readonly methods = new Map<string, string>();
	private readonly sources: Source[] = [];
	private readonly providers: SessionProvider[] = [];
	private readonly toolProviders: { owner: string; provide: () => AssistantTool[] }[] = [];
	private readonly listeners = new Map<string, Listener[]>();
	private readonly extensions: ExtensionInfo[] = [];
	/** Extensions that open their own asks, so their `wake` is not turned into one. */
	private readonly asking = new Set<string>();
	/** How typed text becomes a Jira issue. The kernel reads no service itself. */
	private issueReader: ((text: string) => Promise<Issue>) | undefined;

	constructor(readonly dataDir: string) {
		mkdirSync(dataDir, { recursive: true });
		this.store = new Store(join(dataDir, "vision.sqlite"));
		this.hooks = new HookServer((...args) => this.log(...args));
		this.registerOwn();
	}

	log(...args: unknown[]): void {
		console.error("[vision-core]", ...args);
	}

	// --- What extensions and the kernel's own methods share ---

	private method(owner: string, name: string, handler: (params: Record<string, unknown>) => unknown): void {
		const taken = this.methods.get(name);
		if (taken) throw new Error(`The method "${name}" is already registered by ${taken}.`);
		this.methods.set(name, owner);
		this.rpc.on(name, handler);
	}

	private async emit<K extends keyof VisionEvents>(event: K, payload: VisionEvents[K]): Promise<void> {
		for (const listener of this.listeners.get(event) ?? []) {
			try {
				await (listener as (payload: VisionEvents[K]) => void | Promise<void>)(payload);
			} catch (error) {
				this.log(`a "${event}" listener failed:`, error);
			}
		}
	}

	/** A suggestion came or went. The app redraws; no binding or state changed, so extensions are not told. */
	private offered(id: string): void {
		this.rpc.notify("tasks.changed", { id });
	}

	private changed(id: string | null): void {
		this.rpc.notify("tasks.changed", { id });
		void this.emit("task.changed", { id });
	}

	private addEvent(id: string, event: NewEvent, source: string, options: EventOptions & { needsYou?: boolean } = {}, ref?: string): Task | undefined {
		const before = this.store.getTask(id);
		if (!before) return undefined;
		let task = this.store.addEvent(id, { ...event, source: event.source ?? source }) as Task;
		const written = task.flow[task.flow.length - 1];
		// Remembered as one that needs the engineer even when an ask, not the event, is what wakes the task.
		if (written && (options.wake === true || options.needsYou === true)) this.store.rememberWake(written.id);
		if (written && options.wake === true) task = this.lookAt(id, written, ref);
		this.rpc.notify("tasks.changed", { id });
		if (written) void this.emit("task.event", { task, event: written, woke: before.state !== "waiting" && task.state === "waiting" });
		return task;
	}

	/** A woken event nobody described an ask for: ask the engineer to look at it, until they say they have. */
	private lookAt(id: string, event: FlowEvent, ref: string | undefined): Task {
		const line = `${event.kind}: ${event.text}`;
		this.store.asks.open(id, "", {
			key: `event:${event.id}`,
			text: `Look at: ${line.length > 160 ? `${line.slice(0, 159).trimEnd()}…` : line}`,
			source: event.source,
			at: event.at,
			detail: ref ? { ref } : null,
		});
		return this.store.getTask(id) as Task;
	}

	/** Every session, with the task it belongs to: the one that binds it by name, or else the one that binds its issue. */
	private sessions(): (AgentSession & { taskId: string | null })[] {
		const all = this.providers.flatMap((provider) => {
			try {
				return provider.list();
			} catch (error) {
				this.log(`reading ${provider.id} sessions failed:`, error);
				return [];
			}
		});
		return all.map((session) => {
			const byName = session.name ? this.store.tasksBoundTo("session", session.name) : [];
			const byIssue = session.issue ? this.store.tasksBoundTo("jira", session.issue) : [];
			return { ...session, taskId: byName[0] ?? byIssue[0] ?? null };
		});
	}

	/** Every extension's assistant tools. One that cannot list its own does not take the others with it. */
	private tools(): AssistantTool[] {
		const found = new Map<string, AssistantTool>();
		for (const { owner, provide } of this.toolProviders) {
			try {
				for (const tool of provide()) {
					if (!/^[A-Za-z0-9_-]{1,64}$/.test(tool.name)) this.log(`[${owner}] a tool needs a name of letters, digits, _ and -`);
					else if (!found.has(tool.name)) found.set(tool.name, tool);
				}
			} catch (error) {
				this.log(`listing ${owner}'s tools failed:`, error);
			}
		}
		return [...found.values()];
	}

	private wakes(extension: string, options: EventOptions | undefined): EventOptions & { needsYou?: boolean } {
		const needsYou = options?.wake === true;
		return this.asking.has(extension) ? { ...options, wake: false, needsYou } : { ...options, needsYou };
	}

	// --- Tasks as a person names them ---

	private find(typed: string): Task | undefined {
		const ids = this.store.findIds(typed);
		if (ids.length > 1) {
			const named = ids.map((id) => `${id} “${this.store.getTask(id)?.title}”`).join(", ");
			throw new RpcError(-32005, `${typed.trim().toUpperCase()} is the key of several tasks: ${named}. Use one of those ids.`);
		}
		return ids[0] ? this.store.getTask(ids[0]) : undefined;
	}

	private async readKey(text: string, own?: string): Promise<ReadKey> {
		if (!this.issueReader) throw new Error("Jira keys cannot be read: the jira extension did not load.");
		const issue = await this.issueReader(text);
		const shared = this.store
			.listTasks()
			.filter((task) => task.id !== own && task.key === issue.ref.toUpperCase())
			.map(({ id, key, title }) => ({ id, key, title }))
			.sort((a, b) => Number(a.id.slice(2)) - Number(b.id.slice(2)));
		return { ...issue, shared };
	}

	// --- The kernel's own RPC methods ---

	private registerOwn(): void {
		const { store } = this;
		const oneOf = <T extends string>(params: Record<string, unknown>, key: string, allowed: readonly T[]): T => {
			const value = str(params, key) as T;
			if (!allowed.includes(value)) throw new RpcError(-32602, `"${key}" must be one of: ${allowed.join(", ")}`);
			return value;
		};
		const kind = (params: Record<string, unknown>, key: string): string => {
			const value = str(params, key);
			if (!NAME.test(value)) throw new RpcError(-32602, `"${key}" must be lower-case letters, digits and dashes`);
			return value;
		};
		const found = <T>(value: T | undefined, id: string): T => {
			if (value === undefined) throw new RpcError(-32004, `No task ${id}`);
			return value;
		};
		const own = (name: string, handler: (params: Record<string, unknown>) => unknown) => this.method("the kernel", name, handler);

		own("ping", () => ({ ok: true, dataDir: this.dataDir }));
		own("extensions.list", () => this.extensions);
		own("sources.list", () =>
			this.sources.map((source) => {
				try {
					return { id: source.id, label: source.label, ...source.status() };
				} catch (error) {
					return { id: source.id, label: source.label, on: false, detail: error instanceof Error ? error.message : String(error) };
				}
			}),
		);
		own("tasks.list", () => store.listTasks());
		// Wherever a task is named here, its key does as well as its id.
		const named = (p: Record<string, unknown>): Task => found(this.find(str(p, "id")), str(p, "id"));
		const optional = (p: Record<string, unknown>, key: string): string => {
			if (p[key] !== undefined && typeof p[key] !== "string") throw new RpcError(-32602, `"${key}" must be a string`);
			return ((p[key] as string | undefined) ?? "").trim();
		};
		own("tasks.get", (p) => named(p));
		own("tasks.create", (p) => {
			const title = str(p, "title");
			const state = p.state === undefined ? "later" : oneOf(p, "state", STATES);
			const typed = optional(p, "jiraKey");
			const create = (issue?: Issue) => {
				const task = store.createTask(title, state);
				store.addEvent(task.id, {
					kind: "Created",
					source: "vision",
					who: "Vision",
					text: "Task created. Bind an issue, a merge request, a session or a Slack thread and its events will flow in here.",
				});
				if (issue) store.setKey(task.id, issue);
				this.changed(task.id);
				return store.getTask(task.id);
			};
			// The key is read first: text that is not one must leave no task behind.
			return typed ? this.readKey(typed).then(create) : create();
		});
		// What the app shows beside the "Jira key" field while it is being filled in. Changes nothing.
		own("tasks.readKey", (p) => this.readKey(str(p, "jiraKey"), typeof p.id === "string" ? this.find(p.id)?.id : undefined));
		own("tasks.setKey", async (p) => {
			const { id } = named(p);
			const typed = optional(p, "jiraKey");
			const issue = typed ? await this.readKey(typed, id) : null;
			// It may have been deleted while Jira was being asked.
			const task = found(store.setKey(id, issue), id);
			this.changed(id);
			return task;
		});
		// The engineer's alone: the extension API has no way to delete a task.
		own("tasks.delete", (p) => {
			const { id } = named(p);
			const bindings = found(store.deleteTask(id), id);
			this.rpc.notify("tasks.changed", { id });
			// Not `task.changed`: a listener to that may expect the task to be there.
			void this.emit("task.deleted", { id, bindings });
			return { id };
		});
		own("tasks.setState", (p) => {
			const { id } = named(p);
			const task = found(store.setState(id, oneOf(p, "state", STATES)), id);
			this.changed(id);
			return task;
		});
		own("tasks.bind", (p) => {
			const { id } = named(p);
			const task = found(store.bind(id, { kind: kind(p, "kind"), ref: str(p, "ref"), label: typeof p.label === "string" ? p.label : "" }), id);
			this.changed(id);
			return task;
		});
		own("tasks.unbind", (p) => {
			const { id } = named(p);
			const task = found(store.unbind(id, kind(p, "kind"), str(p, "ref")), id);
			this.changed(id);
			return task;
		});
		own("tasks.addEvent", (p) => {
			const { id } = named(p);
			return found(
				this.addEvent(
					id,
					{ kind: str(p, "kind"), who: str(p, "who"), text: str(p, "text"), note: typeof p.note === "string" ? p.note : null },
					kind(p, "source"),
					{ wake: p.wake === true },
				),
				id,
			);
		});
		own("tasks.settleAsk", (p) => {
			const { id } = named(p);
			if (typeof p.ask !== "number") throw new RpcError(-32602, '"ask" must be a number');
			if (!store.asks.settleById(id, p.ask)) throw new RpcError(-32004, `No ask ${p.ask} on ${id}`);
			this.changed(id);
			return store.getTask(id);
		});
		const suggestion = (p: Record<string, unknown>) => {
			const { id } = named(p);
			if (typeof p.suggestion !== "number") throw new RpcError(-32602, '"suggestion" must be a number');
			const open = store.suggestions.get(id, p.suggestion);
			if (!open) throw new RpcError(-32004, `No suggestion ${p.suggestion} on ${id}`);
			return { id, open };
		};
		own("tasks.acceptSuggestion", (p) => {
			const { id, open } = suggestion(p);
			// An ordinary binding from here on, which also takes the suggestion off the list.
			const task = store.bind(id, { kind: open.kind, ref: open.ref, label: open.label });
			this.changed(id);
			return task;
		});
		own("tasks.dismissSuggestion", (p) => {
			const { id, open } = suggestion(p);
			store.suggestions.dismiss(id, open.id);
			this.offered(id);
			return store.getTask(id);
		});
		own("events.recent", (p) => store.recentEvents(typeof p.limit === "number" ? p.limit : 20));
		own("events.unread", (p) => store.unreadEvents(typeof p.after === "number" ? p.after : 0));
		own("tasks.markSeen", (p) => {
			const { id } = found(this.find(str(p, "id")), str(p, "id"));
			// Reading changes no task, so only the app hears of it, and only when something was unread.
			if (store.markSeen(id, typeof p.upTo === "number" ? p.upTo : undefined)) this.rpc.notify("tasks.changed", { id });
			return store.getTask(id);
		});
		own("sessions.list", () => this.sessions());
	}

	// --- Extensions ---

	private api(info: ExtensionInfo): VisionAPI {
		const { store } = this;
		const kernel = this;
		const dataDir = join(this.dataDir, "extension-data", info.id);
		return {
			id: info.id,
			home: this.dataDir,
			get dataDir() {
				mkdirSync(dataDir, { recursive: true });
				return dataDir;
			},
			log: (...args) => this.log(`[${info.id}]`, ...args),
			tasks: {
				list: () => store.listTasks(),
				get: (id) => store.getTask(id),
				find: (typed) => kernel.find(typed),
				readKey: (text, own) => kernel.readKey(text, own),
				setKey: (id, issue) => {
					const task = store.setKey(id, issue);
					if (task) kernel.changed(id);
					return task;
				},
				create: (title, state) => {
					const task = store.createTask(title, state);
					kernel.changed(task.id);
					return task;
				},
				setState: (id, state) => {
					const task = store.setState(id, state);
					if (task) kernel.changed(id);
					return task;
				},
				bind: (id, binding) => {
					const task = store.bind(id, binding);
					if (task) kernel.changed(id);
					return task;
				},
				unbind: (id, kind, ref) => {
					const task = store.unbind(id, kind, ref);
					if (task) kernel.changed(id);
					return task;
				},
				boundTo: (kind, ref) => store.tasksBoundTo(kind, ref),
				addEvent: (id, event, options) => kernel.addEvent(id, event, info.id, kernel.wakes(info.id, options)),
				suggest: (id, offer) => {
					if (!NAME.test(offer.kind) || !offer.ref) throw new Error("A suggestion needs a kind (lower-case letters, digits and dashes) and a ref.");
					if (!store.getTask(id)) return undefined;
					if (store.suggestions.suggest(id, info.id, offer)) kernel.offered(id);
					return store.getTask(id);
				},
				withdrawSuggestion: (id, kind, ref) => {
					if (store.suggestions.withdraw(id, info.id, kind, ref)) kernel.offered(id);
					return store.getTask(id);
				},
			},
			asks: {
				open: (id, ask) => {
					if (!store.getTask(id)) return undefined;
					if (store.asks.open(id, info.id, { ...ask, source: ask.source ?? info.id })) kernel.changed(id);
					return store.getTask(id);
				},
				settle: (id, key) => {
					if (store.asks.settle(id, info.id, key, "extension")) kernel.changed(id);
					return store.getTask(id);
				},
				replaceWake: () => {
					kernel.asking.add(info.id);
				},
			},
			deliver: (target, event, options) => {
				const ids = store.tasksBoundTo(target.kind, target.ref);
				for (const id of ids) kernel.addEvent(id, event, target.kind, kernel.wakes(info.id, options), target.ref);
				return ids;
			},
			on: (event, handler) => {
				this.listeners.set(event, [...(this.listeners.get(event) ?? []), handler as Listener]);
			},
			registerTools: (provide) => {
				this.toolProviders.push({ owner: info.id, provide });
			},
			assistantTools: () => kernel.tools(),
			sessions: () => kernel.sessions(),
			registerIssueReader: (read) => {
				this.issueReader ??= read;
			},
			registerSource: (source) => {
				this.sources.push(source);
				info.sources.push(source.id);
			},
			registerSessions: (provider) => {
				this.providers.push(provider);
			},
			registerMethod: (name, handler) => {
				this.method(info.id, name, handler);
				info.methods.push(name);
			},
			registerWebhook: (name, handler) => {
				if (!NAME.test(name)) throw new Error(`A webhook name must be lower-case letters, digits and dashes; got "${name}".`);
				const path = `/hooks/${info.id}/${name}`;
				this.hooks.add(path, handler);
				info.webhooks.push(path);
				return this.hooks.base + path;
			},
			notify: (method, params) => this.rpc.notify(method, params),
		};
	}

	/** Runs one extension. A failure is recorded and logged; it never stops the core or the other extensions. */
	async load(id: string, extension: Extension, origin = "built-in"): Promise<void> {
		const info: ExtensionInfo = { id, origin, error: null, methods: [], webhooks: [], sources: [] };
		this.extensions.push(info);
		try {
			if (!NAME.test(id)) throw new Error("An extension's name must be lower-case letters, digits and dashes.");
			if (this.extensions.filter((other) => other.id === id).length > 1) throw new Error(`Another extension is already called "${id}".`);
			await extension(this.api(info));
		} catch (error) {
			info.error = error instanceof Error ? error.message : String(error);
			this.log(`extension ${id} did not load:`, info.error);
		}
	}

	/** Loads the user's extensions: each `<name>.js|.mjs|.ts` file, or `<name>/index.js|.mjs|.ts`, in `folder`. */
	async loadFolder(folder: string): Promise<void> {
		if (!existsSync(folder)) return;
		for (const entry of readdirSync(folder).sort()) {
			if (entry.startsWith(".")) continue;
			const path = join(folder, entry);
			const file = statSync(path).isDirectory()
				? ["index.js", "index.mjs", "index.ts"].map((name) => join(path, name)).find((candidate) => existsSync(candidate))
				: [".js", ".mjs", ".ts"].includes(extname(entry))
					? path
					: undefined;
			if (!file) continue;
			const id = basename(entry, extname(entry));
			try {
				const module = (await import(pathToFileURL(file).href)) as { default?: unknown };
				if (typeof module.default !== "function") throw new Error("It has no default export function.");
				await this.load(id, module.default as Extension, file);
			} catch (error) {
				const message = error instanceof Error ? error.message : String(error);
				this.extensions.push({ id, origin: file, error: message, methods: [], webhooks: [], sources: [] });
				this.log(`extension ${id} did not load:`, message);
			}
		}
	}

	/** Opens the webhook listener. Call before loading extensions, so each gets its full URL. */
	async start(hooksPort: number): Promise<void> {
		await this.hooks.start(hooksPort);
	}

	/** Serves the app until it closes stdin, then lets extensions close what they opened. */
	async serve(): Promise<void> {
		let last = "";
		const poll = setInterval(() => {
			const now = this.sessions();
			const key = JSON.stringify(now.map((s) => [s.id, s.name, s.state, s.taskId, s.lastActivityAt]));
			if (key !== last) {
				last = key;
				this.rpc.notify("sessions.changed", now);
			}
		}, 5_000);
		await this.rpc.listen();
		clearInterval(poll);
		await this.emit("shutdown", undefined);
		this.hooks.close();
		this.store.close();
	}
}
