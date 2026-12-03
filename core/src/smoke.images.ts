/** Images in `chat.send`: the shape each provider receives, what is refused, and what the history carries later. */
import { createServer } from "node:http";
import { MAX_IMAGE_BYTES, replayed } from "./extensions/assistant/images.js";

type Part = { type: string; text?: string; image_url?: { url: string }; source?: { type: string; media_type: string; data: string } };
type Sent = { model?: string; messages: { role: string; content: string | Part[] }[] };

interface Host {
	call<T>(method: string, params?: Record<string, unknown>): Promise<T>;
	check(label: string, ok: boolean, detail?: unknown): void;
	/** The newest body the stand-in for Anthropic's Messages API was sent. */
	anthropicBody(): Record<string, unknown>;
}

const picture = (head: number[] | string, size = 40) => {
	const bytes = Buffer.alloc(size);
	Buffer.from(head as never).copy(bytes);
	return bytes.toString("base64");
};
const png = { mimeType: "image/png", data: picture([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]) };
const jpeg = { mimeType: "image/jpeg", data: picture([0xff, 0xd8, 0xff, 0xe0]) };
const gif = { mimeType: "image/gif", data: picture("GIF89a") };
const webp = { mimeType: "image/webp", data: picture("RIFF\0\0\0\0WEBP") };
const dataURL = (image: { mimeType: string; data: string }) => `data:${image.mimeType};base64,${image.data}`;

export async function smokeImages({ call, check, anthropicBody }: Host): Promise<void> {
	// An OpenAI-compatible service, and Ollama's /api/show. "team-blind" refuses any request with an image in it.
	const requests: Sent[] = [];
	const server = createServer((request, response) => {
		let body = "";
		request.on("data", (chunk) => (body += chunk));
		request.on("end", () => {
			const json = (status: number, value: unknown) => response.writeHead(status, { "Content-Type": "application/json" }).end(JSON.stringify(value));
			if (request.url === "/api/show") {
				const { model } = JSON.parse(body) as { model: string };
				return void json(200, { capabilities: model === "llava" ? ["completion", "vision"] : ["completion"] });
			}
			if (request.url !== "/v1/chat/completions") return void json(404, {});
			const sent = JSON.parse(body) as Sent;
			requests.push(sent);
			if (sent.model === "team-blind" && body.includes('"image_url"')) return void json(400, { error: { message: "Invalid content type." } });
			response.writeHead(200, { "Content-Type": "text/event-stream" });
			const chunk = (delta: object, finish: string | null) =>
				`data: ${JSON.stringify({ id: "c2", object: "chat.completion.chunk", created: 1, model: sent.model, choices: [{ index: 0, delta, finish_reason: finish }] })}\n\n`;
			response.write(chunk({ role: "assistant", content: "I see it." }, null));
			response.write(chunk({}, "stop"));
			response.end("data: [DONE]\n\n");
		});
	});
	await new Promise<void>((resolve) => server.listen(0, "127.0.0.1", resolve));
	const address = `http://127.0.0.1:${(server.address() as { port: number }).port}`;

	const send = (text: string, images?: unknown) => call<{ text: string }>("chat.send", { text, ...(images === undefined ? {} : { images }) });
	const refusal = (text: string, images?: unknown) =>
		send(text, images).then(
			() => "resolved",
			(error: Error) => error.message,
		);
	const use = (providerId: string, model: string, at = address) => call("connection.use", { providerId, address: at, model, apiKey: providerId === "anthropic" ? "sk-ant-test" : "test-key" });
	const users = () => requests.at(-1)!.messages.filter((m) => m.role === "user");
	const newest = () => users().at(-1)!.content;
	const imageURLs = () => users().flatMap((m) => (Array.isArray(m.content) ? m.content : [])).flatMap((p) => (p.image_url ? [p.image_url.url] : []));

	try {
		await use("custom", "team-large", `${address}/v1`);
		await send("Just words.");
		await send("Words again.");
		check("a text-only message is sent as plain words, as before", newest() === "Words again.", newest());

		const before = requests.length;
		const tiff = await refusal("Look", [{ mimeType: "image/tiff", data: png.data }]);
		check("an unsupported type is refused in words", tiff === "The image is image/tiff. Vision can send PNG, JPEG, GIF and WebP images.", tiff);
		const huge = await refusal("Look", [png, { mimeType: "image/png", data: picture([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a], MAX_IMAGE_BYTES + 1) }]);
		check("an oversized image is refused in words", huge === "Image 2 is too large (3.0 MB). The limit is 3.0 MB per image.", huge);
		const wrong = await refusal("Look", [{ mimeType: "image/png", data: jpeg.data }]);
		check("bytes that are not the type they claim are refused", wrong === "The image is not a readable PNG file.", wrong);
		const garbled = await refusal("Look", [{ mimeType: "image/png", data: "not base64!!" }]);
		check("data that is not base64 is refused", garbled.includes("not base64"), garbled);
		const many = await refusal("Look", [png, png, png, png, png, png]);
		check("a sixth image is refused", many === "Vision can send at most 5 images with one message.", many);
		const empty = await refusal("", []);
		check("a message with neither words nor images is refused", empty === '"text" must be a non-empty string', empty);
		check("nothing refused reached the model", requests.length === before, requests.length - before);

		await send("What is this?", [png]);
		check(
			"a custom endpoint gets an image as an image_url data URL",
			JSON.stringify(newest()) === JSON.stringify([{ type: "text", text: "What is this?" }, { type: "image_url", image_url: { url: dataURL(png) } }]),
			JSON.stringify(newest()).slice(0, 160),
		);
		await send("", [jpeg, gif, webp]);
		check(
			"images alone are a message, in all the accepted types",
			JSON.stringify(newest()) === JSON.stringify([jpeg, gif, webp].map((image) => ({ type: "image_url", image_url: { url: dataURL(image) } }))),
			JSON.stringify(newest()).slice(0, 160),
		);
		await send("And now?");
		check("a later message carries the earlier images again", imageURLs().length === 4 && newest() === "And now?", imageURLs().length);

		await use("custom", "team-blind", `${address}/v1`);
		const asked = requests.length;
		const carried = await send("Different model now.");
		check("a model that refuses earlier images still answers, without them", carried.text === "I see it." && requests.length === asked + 2 && imageURLs().length === 0, `${requests.length - asked} requests`);
		const blind = await refusal("Read this", [png]);
		check("a model that refuses an image is reported in words", blind.startsWith("team-blind would not take this message with its images") && blind.includes("Invalid content type."), blind);
		const next = await send("Never mind.");
		check("and the chat goes on after it", next.text === "I see it." && imageURLs().length === 0);
		await use("custom", "team-large", `${address}/v1`);
		await send("Back again.");
		check("images that were refused are not sent again; answered ones are", imageURLs().length === 4 && JSON.stringify(requests.at(-1)).includes("(images that were not delivered)"), imageURLs().length);

		await use("local", "llama");
		const unseen = requests.length;
		const cannot = await refusal("Look", [png]);
		check("a local model without vision is refused in words, before anything is sent", cannot === "llama can't read images. Send the message without them, or pick another model in Settings." && requests.length === unseen, cannot);
		await send("Words only.");
		check("and is not sent earlier images", imageURLs().length === 0 && newest().toString().endsWith("Words only."), imageURLs().length);
		await use("local", "llava");
		await send("Look", [png]);
		check("a local server gets an image as an image_url data URL", imageURLs().at(-1) === dataURL(png));

		const claude = () => (anthropicBody() as unknown as Sent).messages.filter((m) => m.role === "user").at(-1)!.content as Part[];
		const imageBlock = () => claude().find((part) => part.type === "image")?.source;
		for (const model of ["claude-opus-5-5", "claude-not-in-the-catalogue"]) {
			await use("anthropic", model);
			await send("What is this?", [png]);
			const block = imageBlock();
			check(
				`Anthropic (${model}) gets an image as a base64 source block`,
				block?.type === "base64" && block.media_type === "image/png" && block.data === png.data && claude().some((part) => part.type === "text" && part.text!.endsWith("What is this?")),
				JSON.stringify(claude()).slice(0, 160),
			);
		}
		await send("", [jpeg]);
		check("Anthropic takes images without words", imageBlock()?.media_type === "image/jpeg", JSON.stringify(claude()).slice(0, 160));
	} finally {
		server.close();
	}

	// A long chat: only the newest images travel.
	const user = (index: number) => ({ role: "user" as const, content: [{ type: "image" as const, ...png }], timestamp: index });
	const answer = { role: "assistant" as const, content: [], stopReason: "stop" } as never;
	const long = Array.from({ length: 25 }, (_, index) => [user(index), answer]).flat();
	const kept = replayed([...long, user(25)], false).messages.filter((m) => m.role === "user" && JSON.stringify(m.content).includes('"image"')).length;
	check("a request carries at most 20 images, the newest ones", kept === 20, kept);
}
