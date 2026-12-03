/** Puts Vision's extension into pi, and takes it out. Only ever on the engineer's button; only ever its own one file. */
import { existsSync, mkdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";

const MARKER = "// Installed by Vision (Settings → Tools → pi sessions). Remove it there, or delete this file.";

/** pi's config folder, by pi's own rule. */
export function piAgentDir(): string {
	return process.env.VISION_PI_AGENT_DIR ?? process.env.PI_CODING_AGENT_DIR ?? join(homedir(), ".pi", "agent");
}

export const bridgePath = (): string => join(piAgentDir(), "extensions", "vision.js");

/** The file as it would be written now: the compiled bridge, told where this Vision writes its port and token. */
function contents(linkFile: string): string {
	const compiled = readFileSync(fileURLToPath(new URL("./bridge.js", import.meta.url)), "utf8")
		.replace(/^\/\/# sourceMappingURL=.*$/m, "")
		// A function, so a `$` in the path stays a `$`.
		.replace('"__VISION_LINK_FILE__"', () => JSON.stringify(linkFile));
	return `${MARKER}\n${compiled.trimEnd()}\n`;
}

function current(): string | undefined {
	try {
		return readFileSync(bridgePath(), "utf8");
	} catch {
		return undefined;
	}
}

export function installState(linkFile: string): { available: boolean; installed: boolean; outdated: boolean; path: string } {
	const file = current();
	const installed = file?.startsWith(MARKER) === true;
	return { available: existsSync(piAgentDir()), installed, outdated: installed && file !== contents(linkFile), path: bridgePath() };
}

export function install(linkFile: string): void {
	if (!existsSync(piAgentDir())) throw new Error(`pi was not found: there is no ${piAgentDir()}. Run pi once, then try again.`);
	const file = current();
	if (file !== undefined && !file.startsWith(MARKER)) throw new Error(`${bridgePath()} already exists and is not Vision's. Move it, then try again.`);
	mkdirSync(join(piAgentDir(), "extensions"), { recursive: true });
	writeFileSync(bridgePath(), contents(linkFile));
}

export function uninstall(): void {
	if (current()?.startsWith(MARKER)) rmSync(bridgePath());
}
