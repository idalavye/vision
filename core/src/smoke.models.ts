/** Switching model from the message box: the same key, the same conversation, and the new model in the next request. */
import { createServer, type ServerResponse } from "node:http";

interface Host {
	call<T>(method: string, params?: Record<string, unknown>): Promise<T>;
	check(label: string, ok: boolean, detail?: unknown): void;
}

type Sent = { model: string; key: string; messages: string };

export async function smokeModels({ call, check }: Host): Promise<void> {
	// An OpenAI-compatible service. "team-slow" holds its answer until it is let go.
	const requests: Sent[] = [];
	let letGo: (() => void) | undefined;
	const answer = (response: ServerResponse, model: string) => {
		response.writeHead(200, { "Content-Type": "text/event-stream" });
		const chunk = (delta: object, finish: string | null) =>
			`data: ${JSON.stringify({ id: "c3", object: "chat.completion.chunk", created: 1, model, choices: [{ index: 0, delta, finish_reason: finish }] })}\n\n`;
		response.write(chunk({ role: "assistant", content: `Answered by ${model}.` }, null));
		response.write(chunk({}, "stop"));
		response.end("data: [DONE]\n\n");
	};
	const server = createServer((request, response) => {
		let body = "";
		request.on("data", (chunk) => (body += chunk));
		request.on("end", () => {
			if (request.url !== "/v1/chat/completions") return void response.writeHead(404).end();
			const sent = JSON.parse(body) as { model: string; messages: unknown };
			requests.push({ model: sent.model, key: request.headers.authorization ?? "", messages: JSON.stringify(sent.messages) });
			if (sent.model === "team-slow") letGo = () => answer(response, sent.model);
			else answer(response, sent.model);
		});
	});
	await new Promise<void>((resolve) => server.listen(0, "127.0.0.1", resolve));
	const address = `http://127.0.0.1:${(server.address() as { port: number }).port}/v1`;

	// What the app does: the saved address, the new model, and the key it reads from the Keychain itself.
	const use = (model: string) => call<{ model: string }>("connection.use", { providerId: "custom", address, model, apiKey: "test-key" });
	const send = (text: string) =>
		call<{ text: string }>("chat.send", { text }).then(
			(answered) => answered.text,
			(error: Error) => `failed: ${error.message}`,
		);
	const current = () => call<{ model: string }>("connection.current").then((now) => now.model);

	try {
		await use("team-large");
		await send("Remember the word heron.");
		const switched = await use("team-fast");
		const said = await send("Which word?");
		const next = requests.at(-1)!;
		check("after a switch the next request asks for the new model", switched.model === "custom/team-fast" && next.model === "team-fast" && said === "Answered by team-fast.", `${next.model}: ${said}`);
		check("with the same key", next.key === "Bearer test-key", next.key);
		check("and the conversation stays", next.messages.includes("Remember the word heron.") && next.messages.includes("Answered by team-large."));

		// Switching while an answer is still coming must not lose it.
		await use("team-slow");
		const slow = send("Take your time.");
		for (let waited = 0; !letGo && waited < 200; waited++) await new Promise((resolve) => setTimeout(resolve, 25));
		await use("team-fast");
		check("a switch during an answer takes effect at once", (await current()) === "custom/team-fast");
		const following = send("And after that?");
		setTimeout(() => letGo?.(), 300);
		const [first, second] = await Promise.all([slow, following]);
		check("the answer under way is finished by the model it was asked of", first === "Answered by team-slow.", first);
		const last = requests.at(-1)!;
		check("and the next message waits for it, then goes to the new model", second === "Answered by team-fast." && last.messages.includes("Answered by team-slow."), second);
	} finally {
		await call("connection.clear").catch(() => {});
		server.closeAllConnections();
		server.close();
	}
}
