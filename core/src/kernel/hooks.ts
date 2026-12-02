import { createServer, type IncomingMessage, type Server, type ServerResponse } from "node:http";
import type { AddressInfo } from "node:net";
import type { WebhookHandler } from "../api.js";

const MAX_BODY = 1_048_576;

/**
 * The webhook listener: `POST /hooks/<extension>/<name>` on this computer only. Anything that must reach it from
 * another machine needs a tunnel or a relay the user sets up; the kernel never listens on a public address.
 */
export class HookServer {
	private readonly routes = new Map<string, WebhookHandler>();
	private server: Server | undefined;
	private port = 0;

	constructor(private readonly log: (...args: unknown[]) => void) {}

	get base(): string {
		return `http://127.0.0.1:${this.port}`;
	}

	add(path: string, handler: WebhookHandler): void {
		this.routes.set(path, handler);
	}

	/** Takes `preferred`, or any free port when that one is taken (a second core running beside the app's). */
	async start(preferred: number): Promise<void> {
		const listen = (port: number) =>
			new Promise<number>((resolve, reject) => {
				const server = createServer((request, response) => void this.handle(request, response));
				server.once("error", reject);
				server.listen(port, "127.0.0.1", () => {
					this.server = server;
					resolve((server.address() as AddressInfo).port);
				});
			});
		try {
			this.port = await listen(preferred);
		} catch (error) {
			if (preferred === 0 || (error as NodeJS.ErrnoException).code !== "EADDRINUSE") throw error;
			this.port = await listen(0);
			this.log(`port ${preferred} is taken; webhooks listen on ${this.port} for this run`);
		}
	}

	close(): void {
		this.server?.close();
		this.server?.closeAllConnections();
	}

	private async handle(request: IncomingMessage, response: ServerResponse): Promise<void> {
		const reply = (status: number, body: unknown) => {
			response.writeHead(status, { "Content-Type": "application/json" }).end(JSON.stringify(body ?? {}));
		};
		const url = new URL(request.url ?? "/", this.base);
		const handler = this.routes.get(url.pathname);
		if (!handler) return reply(404, { error: "No webhook is registered at this path." });
		if (request.method !== "POST") return reply(405, { error: "Webhooks take POST." });

		const chunks: Buffer[] = [];
		let size = 0;
		for await (const chunk of request) {
			size += (chunk as Buffer).length;
			if (size > MAX_BODY) return reply(413, { error: "The body is larger than 1 MB." });
			chunks.push(chunk as Buffer);
		}
		const body = Buffer.concat(chunks);
		const headers: Record<string, string> = {};
		for (const [name, value] of Object.entries(request.headers)) headers[name] = Array.isArray(value) ? value.join(", ") : (value ?? "");
		try {
			const result = await handler({ headers, query: url.searchParams, body, json: () => JSON.parse(body.toString("utf8")) });
			reply(result?.status ?? 200, result?.body ?? { ok: true });
		} catch (error) {
			this.log(`webhook ${url.pathname} failed:`, error);
			reply(500, { error: "The extension could not handle this request." });
		}
	}
}
