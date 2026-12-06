/**
 * The app's update check against a stand-in for GitHub on this computer. It drives the built app's
 * `--updates-test` mode (UpdateCommand.swift), which refuses any server but 127.0.0.1 and touches no settings.
 *
 * The binary is app/.build/debug/Vision (`swift build` in app/ first), or VISION_BINARY. Without one the tests are
 * skipped; with VISION_BINARY set, a missing binary fails them.
 */
import assert from "node:assert/strict";
import { execFile, execFileSync } from "node:child_process";
import { createHash } from "node:crypto";
import { existsSync, mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { createServer } from "node:http";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { after, before, describe, test } from "node:test";
import { fileURLToPath } from "node:url";

const binary = process.env.VISION_BINARY ?? join(dirname(fileURLToPath(import.meta.url)), "..", "..", "app", ".build", "debug", "Vision");
const skip = !process.env.VISION_BINARY && !existsSync(binary) ? "the app is not built: run `swift build` in app/" : false;

// A binary built before this mode existed ignores the flag and starts as the app itself. Should that ever run, it gets
// a throwaway data folder instead of yours, and a deadline instead of staying open.
const sandbox = { timeout: 60_000, env: { ...process.env, VISION_DATA_DIR: mkdtempSync(join(tmpdir(), "vision-updates-test-")) } };

const image = Buffer.alloc(3 * 1024 * 1024, "vision");
const sum = createHash("sha256").update(image).digest("hex");

describe("the update check", { skip }, () => {
	let server;
	let base;
	/** What the stand-in answers; each test sets what it needs. */
	let stand;
	const seen = [];

	const release = (tag, more = {}) => {
		const version = tag.replace(/^v/, "");
		const name = `Vision-${version}-arm64.dmg`;
		return {
			tag_name: tag,
			draft: false,
			prerelease: false,
			body: `- A new thing.\n- Another.\n\n**Full Changelog**: https://github.com/idalavye/vision/compare/a...b`,
			assets: [name, `Vision-${version}-arm64.zip`, "SHA256SUMS.txt"].map((asset) => ({ name: asset, browser_download_url: `${base}/files/${asset}` })),
			...more,
		};
	};

	before(async () => {
		server = createServer((request, response) => {
			seen.push({ url: request.url, headers: request.headers });
			if (request.url === "/repos/idalavye/vision/releases/latest") {
				response.writeHead(stand.status ?? 200, { "content-type": "application/json" });
				response.end(typeof stand.latest === "string" ? stand.latest : JSON.stringify(stand.latest));
			} else if (request.url === "/files/SHA256SUMS.txt") {
				response.end(stand.sums ?? `${"0".repeat(64)}  Vision-0.1.10-arm64.zip\n${sum}  Vision-0.1.10-arm64.dmg\n`);
			} else if (request.url?.endsWith(".dmg") || request.url?.endsWith(".zip")) {
				response.writeHead(200, { "content-length": image.length });
				response.end(stand.image ?? image);
			} else {
				response.writeHead(404).end();
			}
		});
		await new Promise((resolve) => server.listen(0, "127.0.0.1", resolve));
		base = `http://127.0.0.1:${server.address().port}`;
	});
	after(() => server.close());

	/** Runs one check. Not `execFileSync`: the stand-in must answer while the app asks. */
	const ask = (current, answer, ...more) => {
		stand = answer;
		return new Promise((resolve, reject) => {
			execFile(binary, ["--updates-test", base, "--current", current, ...more], sandbox, (error, stdout) => {
				if (error) reject(error);
				else resolve(JSON.parse(stdout.trim().split("\n").at(-1)));
			});
		});
	};

	test("a newer release is offered, with its own notes and not GitHub's links", async () => {
		const result = await ask("0.1.9", { latest: release("v0.1.10") });
		assert.deepEqual(result, { outcome: "update", version: "0.1.10", notes: "- A new thing.\n- Another." });
	});

	test("versions are ordered as numbers, and a pre-release comes before its release", async () => {
		for (const [current, tag, outcome] of [
			["0.1.9", "v0.1.10", "update"], // not as text, where "10" < "9"
			["0.1.10", "v0.1.9", "current"],
			["0.9.9", "v1.0.0", "update"],
			["0.2.0", "v0.2.0", "current"],
			["0.2.0-rc.1", "v0.2.0", "update"],
			["0.2.1", "v0.2.0", "current"],
		]) {
			assert.equal((await ask(current, { latest: release(tag) })).outcome, outcome, `${current} against ${tag}`);
		}
	});

	test("pre-releases are ignored, by their tag or by GitHub's mark", async () => {
		assert.equal((await ask("0.1.2", { latest: release("v0.2.0-beta.1") })).outcome, "current");
		assert.equal((await ask("0.1.2", { latest: release("v0.2.0", { prerelease: true }) })).outcome, "current");
		assert.equal((await ask("0.1.2", { latest: release("v0.2.0", { draft: true }) })).outcome, "current");
	});

	test("a skipped version is known as skipped, and the one after it is offered", async () => {
		assert.equal((await ask("0.1.2", { latest: release("v0.1.3") }, "--skipped", "0.1.3")).outcome, "skipped");
		assert.equal((await ask("0.1.2", { latest: release("v0.1.4") }, "--skipped", "0.1.3")).outcome, "update");
	});

	test("answers that cannot be used are one sentence each", async () => {
		for (const [answer, sentence] of [
			[{ latest: "<html>not what was asked</html>" }, /could not be read/],
			[{ latest: { message: "no tag here" } }, /could not be read/],
			[{ latest: release("nightly") }, /could not be read/],
			[{ latest: {}, status: 403 }, /limiting requests/],
			[{ latest: {}, status: 429 }, /limiting requests/],
			[{ latest: {}, status: 404 }, /no release/],
			[{ latest: {}, status: 500 }, /error \(500\)/],
			[{ latest: release("v0.1.3", { assets: [] }) }, /disk image is not published/],
			// Files are only fetched from where the release was asked.
			[{ latest: release("v0.1.3", { assets: ["Vision-0.1.3-arm64.dmg", "SHA256SUMS.txt"].map((name) => ({ name, browser_download_url: `https://example.com/${name}` })) }) }, /disk image is not published/],
		]) {
			const result = await ask("0.1.2", answer);
			assert.equal(result.outcome, "failed", String(sentence));
			assert.match(result.error, sentence);
		}
	});

	test("an unreachable server is said to be unreachable", async () => {
		const closed = createServer();
		await new Promise((resolve) => closed.listen(0, "127.0.0.1", resolve));
		const gone = `http://127.0.0.1:${closed.address().port}`;
		await new Promise((resolve) => closed.close(resolve));
		const output = await new Promise((resolve, reject) => {
			execFile(binary, ["--updates-test", gone, "--current", "0.1.2"], sandbox, (error, stdout) => (error ? reject(error) : resolve(stdout)));
		});
		assert.match(JSON.parse(output).error, /Could not reach/);
	});

	test("nothing is sent but the request", async () => {
		seen.length = 0;
		await ask("0.1.2", { latest: release("v0.1.3") });
		assert.equal(seen.length, 1);
		const [{ url, headers }] = seen;
		assert.equal(url, "/repos/idalavye/vision/releases/latest");
		assert.equal(headers["user-agent"], "Vision");
		assert.equal(headers["accept-language"], "en");
		for (const name of Object.keys(headers)) {
			assert.ok(["host", "user-agent", "accept", "accept-language", "accept-encoding", "connection"].includes(name), `unexpected header ${name}`);
		}
	});

	const folder = (t) => {
		const path = mkdtempSync(join(tmpdir(), "vision-downloads-"));
		t.after(() => rmSync(path, { recursive: true, force: true }));
		return path;
	};

	test("a download that matches its checksum is kept, once", async (t) => {
		const into = folder(t);
		const result = await ask("0.1.9", { latest: release("v0.1.10") }, "--download", into);
		assert.equal(result.error, undefined);
		assert.ok(readFileSync(result.file).equals(image));
		// Marked like a browser's download, so Gatekeeper looks at it when it is opened.
		// `xattr` fails when the mark is not there.
		assert.match(execFileSync("xattr", ["-p", "com.apple.quarantine", result.file], { encoding: "utf8" }), /^[0-9a-f]{4};/);
		seen.length = 0;
		const again = await ask("0.1.9", { latest: release("v0.1.10") }, "--download", into);
		assert.equal(again.file, result.file);
		assert.ok(!seen.some((request) => request.url.endsWith(".dmg")), "fetched a file it already had");
		assert.deepEqual(readdirSync(into), ["Vision-0.1.10-arm64.dmg"]);
	});

	test("a download that does not match is deleted, and said so", async (t) => {
		const into = folder(t);
		const result = await ask("0.1.9", { latest: release("v0.1.10"), image: Buffer.alloc(image.length, "tamper") }, "--download", into);
		assert.match(result.error, /did not match.*deleted/);
		assert.equal(result.file, undefined);
		assert.deepEqual(readdirSync(into), []);
	});

	test("the zip is checked the same way, and left unmarked for Vision's own check", async (t) => {
		const into = folder(t);
		const sums = `${sum}  Vision-0.1.10-arm64.zip\n`;
		const result = await ask("0.1.9", { latest: release("v0.1.10"), sums }, "--download", into, "--zip");
		assert.ok(result.file.endsWith("Vision-0.1.10-arm64.zip"), result.error);
		assert.throws(() => execFileSync("xattr", ["-p", "com.apple.quarantine", result.file], { stdio: "ignore" }));
		const other = await ask("0.1.9", { latest: release("v0.1.10"), sums, image: Buffer.alloc(image.length, "tamper") }, "--download", folder(t), "--zip");
		assert.match(other.error, /did not match.*deleted/);
	});

	test("another file of the same name is left alone", async (t) => {
		const into = folder(t);
		writeFileSync(join(into, "Vision-0.1.10-arm64.dmg"), "yours");
		const result = await ask("0.1.9", { latest: release("v0.1.10") }, "--download", into);
		assert.ok(result.file.endsWith("Vision-0.1.10-arm64 2.dmg"), result.file);
		assert.equal(readFileSync(join(into, "Vision-0.1.10-arm64.dmg"), "utf8"), "yours");
	});

	test("a checksum list without the disk image downloads nothing", async (t) => {
		const into = folder(t);
		const result = await ask("0.1.9", { latest: release("v0.1.10"), sums: `${sum}  something-else.dmg\n` }, "--download", into);
		assert.match(result.error, /does not name/);
		assert.deepEqual(readdirSync(into), []);
	});
});
