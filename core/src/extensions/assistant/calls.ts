/**
 * Every tool call the assistant makes, on Pi Durable's own tool task: what the chat shows for it, and the wait for the
 * engineer before a tool that is not read-only. Both are hooks, so they hold for any tool, from any extension, however
 * it was called.
 */
import type { Context } from "@earendil-works/chord/context";
import { BACKGROUND_CONTEXT } from "@earendil-works/chord/context";
import { defineExtension, defineSignal, defineTool, hook, ToolTask } from "@earendil-works/pi-durable";
import { randomUUID } from "node:crypto";
import type { AssistantTool } from "../../api.js";
import { clip, excerpt, message } from "../shared.js";
import { CODE_TOOL } from "./codemode.js";

export type CallStatus = "running" | "waiting" | "done" | "failed" | "denied";

/** One call, as the chat shows it. */
export interface ToolCallView {
	/** What `chat.allow` takes. */
	id: string;
	name: string;
	/** "Read Jira issue PAY-12". */
	title: string;
	status: CallStatus;
	/** Why it failed or did not run. */
	detail: string | null;
	/** The arguments, while the engineer is asked: what they allow is exactly this. */
	args: string | null;
	/** "Always allow" can be offered. */
	canAlways: boolean;
}

/** One message being answered. */
export interface Turn {
	requestId: string;
	/** Someone is looking at the chat and can press a button. Without that, a tool that asks does not run. */
	canAsk: boolean;
	/** Called on every change to a call. */
	changed?: (call: ToolCallView) => void;
}

export type Decision = "once" | "always" | "deny";

const Approval = defineSignal({
	name: "vision.approval",
	version: 1,
	schema: { type: "object", properties: { allow: { type: "boolean" } }, required: ["allow"] },
} as never);

/** The longest answer a tool may give the model. */
const MAX_ANSWER = 16_000;
/** For a tool that cuts its own answer, such as one from an MCP server: a bound in case it did not. */
const MAX_CONTENT = 24_000;
/** How long a call waits to be allowed. */
const PATIENCE = 30 * 60_000;
const excerptWhole = (text: string) => (text.length > MAX_CONTENT ? `${text.slice(0, MAX_CONTENT - 1)}…` : text);
const NOBODY = "This tool needs the engineer's OK, which can only be given in the chat. Nothing ran.";

export class Calls {
	/** The tools as they are now, by name. */
	private tools = new Map<string, AssistantTool>();
	/** Names that never ask: Pi Durable's own, and ones that change only Vision itself. */
	private readonly free = new Set<string>();
	private turn: Turn | undefined;
	private views = new Map<string, ToolCallView>();
	/** Calls waiting for a press: view id → the tool task and the tool. */
	private readonly waiting = new Map<string, { task: unknown; name: string }>();
	/** Marks calls made by this process. A call a restart cut off while it waited must not run on an old question. */
	private readonly life = randomUUID();
	private installed = "";
	/** The extensions the tools are in: one for those without a namespace, and one for each namespace. */
	private groups = new Set<string>();

	constructor(free: string[]) {
		for (const name of free) this.free.add(name);
	}

	/** The hooks every call goes through. */
	extension() {
		return defineExtension({
			name: "vision.calls",
			hooks: [
				hook(ToolTask, {
					beforeTool: async (call, api, context) => {
						const id = String(api.taskId);
						const tool = this.tools.get(call.name);
						const view = this.view(id, call.name, call.arguments as Record<string, unknown>);
						const refuse = (why: string) => {
							this.waiting.delete(id);
							this.show(view, "denied", why);
							return { block: why };
						};
						if (!tool && !this.free.has(call.name)) return refuse(`There is no tool called ${call.name}.`);
						// A standing "always allow" holds in the chat only: a draft or a task's question has nobody watching, and
						// what they carry came from other people.
						const standing = this.turn?.canAsk === true && tool?.always?.allowed() === true;
						if (!tool || this.free.has(call.name) || tool.readOnly === true || standing) {
							this.waiting.delete(id);
							this.show(view, "running");
							return undefined;
						}
						const opened = await api.memo("vision.life", this.life, context);
						if (opened !== this.life) return refuse("Vision restarted before this was allowed. Nothing ran.");
						const answer = await api.readSignal(Approval, "answer", context);
						if (answer?.kind === "expired") return refuse("Nobody allowed it in time. Nothing ran.");
						if (answer?.kind === "value") {
							if (!(answer.value as { allow: boolean }).allow) return refuse("The engineer did not allow this. Nothing ran.");
							this.waiting.delete(id);
							this.show(view, "running");
							return undefined;
						}
						if (this.turn?.canAsk !== true) return refuse(NOBODY);
						this.waiting.set(id, { task: api.taskId, name: call.name });
						view.args = excerpt(JSON.stringify(call.arguments, null, 2), 4_000);
						view.canAlways = tool.always !== undefined;
						this.show(view, "waiting");
						const until = await api.memo("vision.until", api.now() + PATIENCE, context);
						return { sleep: { signals: [Approval.key("answer")], until } };
					},
					afterTool: (call, result, api) => {
						const id = String(api.taskId);
						this.waiting.delete(id);
						const view = this.view(id, call.name, call.arguments as Record<string, unknown>);
						const said = result.output?.filter((part) => part.type === "text").map((part) => (part as { text: string }).text).join("\n");
						if (view.status !== "denied") this.show(view, result.isError ? "failed" : "done", result.isError ? clip(said || "It did not work.", 240) : undefined);
						// A script chooses how much it prints; the model is given no more than from any tool.
						if (call.name !== CODE_TOOL || (said?.length ?? 0) <= MAX_ANSWER) return undefined;
						return { ...result, output: [{ type: "text" as const, text: excerpt(said as string, MAX_ANSWER) }] };
					},
				}),
			],
		});
	}

	private view(id: string, name: string, args: Record<string, unknown>): ToolCallView {
		let view = this.views.get(id);
		if (!view) {
			let title = name === CODE_TOOL ? "Run a script" : name;
			try {
				title = this.tools.get(name)?.title(args ?? {}) ?? title;
			} catch {
				// A tool that cannot name its call is shown by its name.
			}
			view = { id, name, title: clip(title, 160), status: "running", detail: null, args: null, canAlways: false };
			this.views.set(id, view);
		}
		return view;
	}

	private show(view: ToolCallView, status: CallStatus, detail?: string): void {
		view.status = status;
		view.detail = detail ?? null;
		if (status !== "waiting") view.args = null;
		this.turn?.changed?.({ ...view });
	}

	/**
	 * Puts the tools as they are now into the registry. The definitions only change when a name, description or schema
	 * does; what runs is looked up at each call, so it is always today's code.
	 */
	install(registry: { install(extension: never): unknown; uninstall(extension: never): unknown }, tools: AssistantTool[]): void {
		this.tools = new Map(tools.map((tool) => [tool.name, tool]));
		const shape = JSON.stringify(tools.map((tool) => [tool.name, tool.description, tool.parameters, tool.readOnly === true, tool.namespace, tool.structuredSchema]));
		if (shape === this.installed) return;
		this.installed = shape;
		const groups = new Map<string, AssistantTool[]>([["vision.tools", []]]);
		for (const tool of tools) {
			const name = tool.namespace ? `vision.tools.${tool.namespace.name}` : "vision.tools";
			groups.set(name, [...(groups.get(name) ?? []), tool]);
		}
		for (const name of this.groups) if (!groups.has(name)) registry.uninstall({ name } as never);
		this.groups = new Set(groups.keys());
		for (const [name, group] of groups) {
			const namespace = group[0]?.namespace;
			registry.install(defineExtension({ name, ...(namespace ? { namespace } : {}), tools: group.map((tool) => this.define(tool)) }) as never);
		}
	}

	private define(tool: AssistantTool) {
		return defineTool({
			name: tool.name,
			description: tool.description,
			parameters: tool.parameters as never,
			...(tool.structuredSchema ? { structuredOutputSchema: tool.structuredSchema } : {}),
			// Reading twice does no harm. Anything else cut off by a restart is reported, not repeated.
			...(tool.readOnly === true || this.free.has(tool.name) ? { replay: "safe" as const } : {}),
			execute: async (args: unknown, _api: unknown, context: Context) => {
				const now = this.tools.get(tool.name);
				const failed = (text: string) => ({ output: [{ type: "text" as const, text }], isError: true });
				if (!now) return failed("That tool is gone.");
				try {
					const out = await now.run(args as Record<string, unknown>, context.abortSignal);
					if (typeof out !== "string" && "content" in out) {
						const output = out.content.map((part) => (part.type === "text" ? { type: "text" as const, text: excerptWhole(part.text) } : part));
						const structured = tool.structuredSchema && out.structured !== undefined ? { structuredOutput: out.structured as never } : {};
						return { output, isError: out.isError === true, ...structured };
					}
					const { text, isError } = typeof out === "string" ? { text: out, isError: false } : out;
					return { output: [{ type: "text" as const, text: excerpt(text, MAX_ANSWER) }], isError: isError === true };
				} catch (error) {
					return failed(message(error));
				}
			},
		});
	}

	/** A call is waiting for the engineer's press. */
	get asking(): boolean {
		return this.waiting.size > 0;
	}

	begin(turn: Turn): void {
		this.turn = turn;
		this.views = new Map();
	}

	/** The calls of the turn that is ending, in the order they were made. */
	end(): ToolCallView[] {
		// A script can finish without waiting for a call it made. That call is over, and nothing is left to allow.
		for (const view of this.views.values()) {
			if (view.status === "waiting") this.show(view, "denied", "The answer ended before this was allowed. Nothing ran.");
			else if (view.status === "running") this.show(view, "failed", "Stopped before it finished.");
		}
		this.turn = undefined;
		this.waiting.clear();
		return [...this.views.values()];
	}

	/** The engineer pressed a button on one waiting call. */
	async answer(
		harness: { signal(task: never, token: never, key: string, value: never, context: Context): Promise<string> },
		id: string,
		decision: Decision,
	): Promise<void> {
		const found = this.waiting.get(id);
		if (!found) throw new Error("That call is no longer waiting.");
		if (decision === "always") this.tools.get(found.name)?.always?.remember();
		this.waiting.delete(id);
		await harness.signal(found.task as never, Approval as never, "answer", { allow: decision !== "deny" } as never, BACKGROUND_CONTEXT);
	}
}
