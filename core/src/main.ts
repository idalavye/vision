import { mkdirSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";
import type { Extension } from "./api.js";
import assistant from "./extensions/assistant/index.js";
import delegation from "./extensions/delegation/index.js";
import gitlab from "./extensions/gitlab/index.js";
import jira from "./extensions/jira/index.js";
import mcp from "./extensions/mcp/index.js";
import pi from "./extensions/pi/index.js";
import sessions from "./extensions/sessions/index.js";
import skills from "./extensions/skills/index.js";
import slack from "./extensions/slack/index.js";
import webhooks from "./extensions/webhooks.js";
import { Kernel } from "./kernel/kernel.js";
import { holdFolder } from "./kernel/lock.js";
import { RpcError, RpcServer } from "./kernel/rpc.js";
import { seedSample } from "./seed.js";

/** What ships with Vision. Each is an ordinary extension: it gets the same API a user's extension gets. */
const BUILT_IN: [string, Extension][] = [
	["sessions", sessions],
	["pi", pi],
	["delegation", delegation],
	["assistant", assistant],
	["webhooks", webhooks],
	["gitlab", gitlab],
	["slack", slack],
	["jira", jira],
	["mcp", mcp],
	["skills", skills],
];

// Everything Vision keeps lives in one folder in your home directory: ~/.vision.
const dataDir = process.env.VISION_DATA_DIR ?? join(homedir(), ".vision");

mkdirSync(dataDir, { recursive: true });
if (!(await holdFolder(dataDir))) {
	// Another core has this folder. This one opens nothing and stays up only to say so: the app shows what a call
	// answers, where a core that just vanished would read as a crash.
	console.error("[vision-core] another core already holds", dataDir);
	const busy = new RpcServer().otherwise(() => {
		throw new RpcError(-32004, "Another Vision is already open with the same data. Quit it, then open this one again.");
	});
	await busy.listen();
	process.exit(0);
}

const kernel = new Kernel(dataDir);

await kernel.start(Number(process.env.VISION_HOOKS_PORT ?? 4747));
for (const [id, extension] of BUILT_IN) await kernel.load(id, extension);
// Your own extensions: <data folder>/extensions/<name>.ts, or <name>/index.ts. They run with your permissions.
await kernel.loadFolder(join(dataDir, "extensions"));

// Development only: fills an empty store with sample tasks.
kernel.rpc.on("dev.seed", () => {
	if (kernel.store.listTasks().length > 0) throw new RpcError(-32003, "The store already has tasks; sample data only goes into an empty one.");
	seedSample(kernel.store);
	kernel.rpc.notify("tasks.changed", { id: null });
	return kernel.store.listTasks();
});

kernel.log(`ready, data in ${dataDir}`);
// The app is gone once stdin closes. A shutdown listener that hangs, or a timer an extension left running, must not
// keep this core alive beside the next one on the same data folder: two cores would write every event twice.
process.stdin.once("end", () => setTimeout(() => process.exit(0), 5_000).unref());
await kernel.serve();
process.exit(0);
