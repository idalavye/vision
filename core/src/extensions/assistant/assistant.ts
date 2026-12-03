import { BACKGROUND_CONTEXT } from "@earendil-works/chord/context";
import { anthropicMessagesApi } from "@earendil-works/pi-ai/api/anthropic-messages.lazy";
import { openAICompletionsApi } from "@earendil-works/pi-ai/api/openai-completions.lazy";
import type { ImageContent, TextContent } from "@earendil-works/pi-ai";
import { createModels, createProvider } from "@earendil-works/pi-ai/models";
import { ANTHROPIC_MODELS } from "@earendil-works/pi-ai/providers/anthropic.models";
import { AssistantEntry, createRegistry, defineExtension, defineTool, GenerationTask, Harness, hook } from "@earendil-works/pi-durable";
import { openNodeSqliteStorage } from "@earendil-works/pi-durable/storage/sqlite/node";
import { type ActiveConnection, PROVIDERS } from "./connection.js";
import { hasImages, localModelSees, replayed } from "./images.js";

/** A message to the assistant: words, or words and images. */
export type Input = string | (TextContent | ImageContent)[];

/** What a service says when it will not take a request's content. */
const REFUSES_CONTENT = /\b(400|413|415|422)\b|image|vision|multi-?modal/i;

const INSTRUCTIONS = [
	"You are Vision, a desktop assistant for one software engineer.",
	"You track their tasks. A task has a unique id like T-14 and binds a Jira issue, GitLab merge requests, Slack threads and coding-agent sessions.",
	"Answer plainly and briefly. Name tasks by their id.",
	"You never post, send or approve anything yourself: you draft, and the engineer sends.",
	"The one thing you can do in Vision is change a task's state with the set_task_state tool, when the engineer asks: done closes it, later lets it wait, waiting puts it back on them.",
	"Never say something was done unless a tool call did it. For anything else, say plainly that you cannot and that the engineer does it in Vision.",
].join(" ");

/** What the assistant may do in Vision itself. Each answers with a sentence for the model, and throws one when it cannot. */
export interface Hands {
	setState(id: string, state: "waiting" | "later" | "done"): string;
}

/**
 * The assistant's tools. Without one it has only words, and a model asked to close a task will say it did: so what it
 * is allowed to change, it changes through a call, and the instructions tell it to claim nothing else.
 */
function toolsFor(hands: Hands) {
	const setTaskState = defineTool({
		name: "set_task_state",
		description: "Change one task's state in Vision. done closes it, later lets it wait, waiting puts it back as waiting on the engineer.",
		parameters: {
			type: "object",
			properties: {
				id: { type: "string", description: "The task's id, such as T-14." },
				state: { type: "string", enum: ["waiting", "later", "done"] },
			},
			required: ["id", "state"],
			additionalProperties: false,
		},
		// Setting a state twice ends in the same place, so a call cut off by a restart may run again.
		replay: "safe",
		execute: async (args) => {
			const { id, state } = args as { id: string; state: "waiting" | "later" | "done" };
			return { output: [{ type: "text" as const, text: hands.setState(id, state) }] };
		},
	});
	return defineExtension({ name: "vision-tasks", tools: [setTaskState] });
}

/**
 * The connection as a pi-ai provider. Anthropic speaks its Messages API through Anthropic's own SDK; everything else is
 * chat completions at `<baseUrl>/chat/completions`.
 */
function providerFor(connection: ActiveConnection) {
	const def = PROVIDERS[connection.providerId];
	// pi-ai's chat completions refuses to run without a key, so a keyless service gets a placeholder, and the null header
	// keeps the OpenAI SDK from sending it.
	const keyless = def.keyOptional ? { apiKey: "unused", headers: { Authorization: null } } : {};
	const auth = { apiKey: { name: def.name, resolve: async () => ({ auth: connection.apiKey ? { apiKey: connection.apiKey } : keyless }) } };
	if (connection.providerId === "anthropic") {
		// pi-ai's catalogue knows each model's limits and what it accepts; a model newer than the catalogue gets plain defaults.
		const known = (ANTHROPIC_MODELS as Record<string, object | undefined>)[connection.model];
		const model = known
			? { ...known, baseUrl: connection.baseUrl }
			: {
					id: connection.model,
					name: connection.model,
					api: "anthropic-messages" as const,
					provider: "anthropic",
					baseUrl: connection.baseUrl,
					reasoning: false,
					input: ["text" as const, "image" as const],
					cost: { input: 0, output: 0, cacheRead: 0, cacheWrite: 0 },
					contextWindow: 200_000,
					maxTokens: 16_000,
				};
		return createProvider({ id: "anthropic", name: def.name, baseUrl: connection.baseUrl, auth, models: [model], api: anthropicMessagesApi() } as never);
	}
	const model = {
		id: connection.model,
		name: connection.model,
		api: "openai-completions" as const,
		provider: connection.providerId,
		baseUrl: connection.baseUrl,
		reasoning: false,
		// An OpenAI-compatible service does not say what a model accepts, so images are sent and it answers for itself.
		// Without "image" here pi-ai would quietly swap each one for a placeholder.
		input: ["text" as const, "image" as const],
		cost: { input: 0, output: 0, cacheRead: 0, cacheWrite: 0 },
		contextWindow: 128_000,
		maxTokens: 8_192,
	};
	return createProvider({ id: connection.providerId, name: def.name, baseUrl: connection.baseUrl, auth, models: [model], api: openAICompletionsApi() } as never);
}

/**
 * The free-chat assistant, run on Pi Durable: every input, model turn and tool call is committed to SQLite before it is
 * shown, so a restart continues an unfinished answer instead of losing it.
 */
export class Assistant {
	/** Set once the service has refused a request over earlier images; they are left out from then on. */
	private refusedHistory = false;
	/** Whether the last request carried images from earlier messages. */
	private carriedEarlier = false;
	private seeing: Promise<boolean> | undefined;

	private constructor(
		private readonly harness: Awaited<ReturnType<typeof Harness.open>>,
		private readonly connection: ActiveConnection,
	) {}

	static async open(file: string, connection: ActiveConnection, hands: Hands): Promise<Assistant> {
		const context = BACKGROUND_CONTEXT;
		const models = createModels();
		models.setProvider(providerFor(connection) as never);
		const registry = createRegistry();
		registry.install(toolsFor(hands) as never);
		let assistant: Assistant | undefined;
		registry.install(
			defineExtension({
				name: "vision.images",
				hooks: [
					hook(GenerationTask, {
						beforeRequest: async ({ messages }) => {
							if (!assistant) return undefined;
							const blind = assistant.refusedHistory || (messages.some(hasImages) && !(await assistant.takesImages()));
							const sent = replayed(messages, blind);
							assistant.carriedEarlier = sent.carriesEarlier;
							return { messages: sent.messages };
						},
					}),
				],
			}),
		);
		const harness = await Harness.open(
			await openNodeSqliteStorage(file),
			{ models, registry, identity: { attribution: { name: "vision" } } as never },
			context,
		);
		assistant = new Assistant(harness, connection);
		// The root conversation remembers the model it was created with; point it at the one in use now.
		const root = await harness.root(context, { agent: assistant.agent() } as never);
		await root.configure(assistant.agent() as never, context);
		// Continue any answer the last process left unfinished.
		harness.resume();
		return assistant;
	}

	private agent() {
		return { model: { provider: this.connection.providerId, modelId: this.connection.model }, instructions: INSTRUCTIONS };
	}

	/**
	 * Whether the model in use reads images, as far as anyone says: Anthropic from pi-ai's catalogue (a newer Claude
	 * does), a local server through Ollama. For the rest only sending one tells.
	 */
	takesImages(): Promise<boolean> {
		const { providerId, model } = this.connection;
		this.seeing ??= (async () => {
			if (providerId === "anthropic") return (ANTHROPIC_MODELS as Record<string, { input: string[] } | undefined>)[model]?.input.includes("image") ?? true;
			if (providerId === "local") return (await localModelSees(this.connection)) ?? true;
			return true;
		})();
		return this.seeing;
	}

	/** Sends one message to the root conversation and waits for the answer. `requestId` makes a retry idempotent. */
	async ask(content: Input, requestId: string): Promise<{ text: string; submissionId: string }> {
		const context = BACKGROUND_CONTEXT;
		const root = await this.harness.root(context);
		const submission = await root.submit({ type: "input", content, requestId }, context);
		const settled = (await submission.wait(context)) as { status: string; type?: string; answer?: unknown; reason?: unknown };
		if (settled.status !== "done" || settled.type !== "input") {
			const reason = await this.failure(root, settled.reason ?? settled.status);
			const withImages = Array.isArray(content) && content.some((part) => part.type === "image");
			if (REFUSES_CONTENT.test(reason)) {
				if (withImages) {
					throw new Error(`${this.connection.model} would not take this message with its images; it may not be able to read pictures. Send it without them, or pick another model in Settings. The service said: ${reason.slice(0, 300)}`);
				}
				// Images from earlier messages, perhaps read by another model, must not end the chat: try once without them.
				if (this.carriedEarlier && !this.refusedHistory) {
					this.refusedHistory = true;
					return this.ask(content, `${requestId}:without-images`).catch((error) => {
						this.refusedHistory = false;
						throw error;
					});
				}
			}
			throw new Error(`The model did not answer: ${reason}`);
		}
		const entry = (await root.commit((tx) => tx.entry(AssistantEntry, settled.answer as never), context)) as
			| { model?: { content?: { type: string; text?: string }[]; errorMessage?: string }[] }
			| undefined;
		const message = entry?.model?.[0];
		const text = (message?.content ?? [])
			.filter((part) => part.type === "text")
			.map((part) => part.text ?? "")
			.join("");
		if (!text && message?.errorMessage) throw new Error(message.errorMessage);
		return { text, submissionId: String((submission as { id?: unknown }).id ?? "") };
	}

	/** Why the newest run ended without an answer, read from the conversation's live state. */
	private async failure(root: { watch(context: unknown): Promise<unknown> }, fallback: unknown): Promise<string> {
		try {
			const watch = (await root.watch(BACKGROUND_CONTEXT)) as {
				value?: { docs?: Record<string, { runFailure?: { reason?: string; detail?: string } }> };
				close?: () => unknown;
			};
			const failure = watch.value?.docs?.["pi.live"]?.runFailure;
			await watch.close?.();
			if (failure) return failure.detail ? `${failure.reason}: ${failure.detail}` : String(failure.reason);
		} catch {
			// Fall through to what the submission itself said.
		}
		return describe(fallback);
	}

	async close(): Promise<void> {
		await this.harness.close(BACKGROUND_CONTEXT);
	}
}

function describe(value: unknown): string {
	if (typeof value === "string") return value;
	try {
		return JSON.stringify(value);
	} catch {
		return String(value);
	}
}
