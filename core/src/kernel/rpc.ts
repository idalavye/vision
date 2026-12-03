/**
 * JSON-RPC 2.0 over stdio, one JSON object per LF-terminated line. Stdout carries only protocol records; logs go to
 * stderr.
 */

export class RpcError extends Error {
	constructor(
		readonly code: number,
		message: string,
		readonly data?: unknown,
	) {
		super(message);
	}
}

export type Handler = (params: Record<string, unknown>) => unknown | Promise<unknown>;

interface Request {
	jsonrpc?: string;
	id?: string | number | null;
	method?: string;
	params?: Record<string, unknown>;
}

export class RpcServer {
	private readonly handlers = new Map<string, Handler>();
	private fallback: Handler | undefined;
	private buffer = "";

	/** Answers every method that has no handler of its own, for a core that can only say why it is not serving. */
	otherwise(handler: Handler): this {
		this.fallback = handler;
		return this;
	}

	on(method: string, handler: Handler): this {
		this.handlers.set(method, handler);
		return this;
	}

	/** A server-to-client notification: no id, no reply. */
	notify(method: string, params: unknown): void {
		this.write({ jsonrpc: "2.0", method, params });
	}

	private write(record: unknown): void {
		process.stdout.write(`${JSON.stringify(record)}\n`);
	}

	private async handle(line: string): Promise<void> {
		let request: Request;
		try {
			request = JSON.parse(line) as Request;
		} catch {
			this.write({ jsonrpc: "2.0", id: null, error: { code: -32700, message: "Parse error" } });
			return;
		}
		const id = request.id ?? null;
		const handler = request.method ? (this.handlers.get(request.method) ?? this.fallback) : undefined;
		if (!handler) {
			if (id !== null) this.write({ jsonrpc: "2.0", id, error: { code: -32601, message: `Unknown method: ${request.method}` } });
			return;
		}
		try {
			const result = await handler(request.params ?? {});
			if (id !== null) this.write({ jsonrpc: "2.0", id, result: result ?? null });
		} catch (error) {
			if (id === null) return;
			const rpc = error instanceof RpcError ? error : new RpcError(-32000, error instanceof Error ? error.message : String(error));
			this.write({ jsonrpc: "2.0", id, error: { code: rpc.code, message: rpc.message, data: rpc.data } });
		}
	}

	/** Reads stdin until it closes, then resolves. Requests are handled concurrently; replies carry their id. */
	listen(): Promise<void> {
		return new Promise((resolve) => {
			process.stdin.setEncoding("utf8");
			process.stdin.on("data", (chunk: string) => {
				this.buffer += chunk;
				let newline = this.buffer.indexOf("\n");
				while (newline !== -1) {
					const line = this.buffer.slice(0, newline).replace(/\r$/, "");
					this.buffer = this.buffer.slice(newline + 1);
					if (line.trim()) void this.handle(line);
					newline = this.buffer.indexOf("\n");
				}
			});
			process.stdin.on("end", resolve);
		});
	}
}

export function str(params: Record<string, unknown>, key: string): string {
	const value = params[key];
	if (typeof value !== "string" || !value.trim()) throw new RpcError(-32602, `"${key}" must be a non-empty string`);
	return value.trim();
}
