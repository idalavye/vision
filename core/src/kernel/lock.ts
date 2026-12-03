import { rmSync } from "node:fs";
import { connect, createServer } from "node:net";
import { join } from "node:path";

/**
 * One core per data folder: two would each poll the same services and write every event twice. The lock is a socket in
 * the folder. The system stops answering on it the moment its owner dies, so a crash leaves no lock to clear by hand,
 * only a file nobody answers on, which the next core replaces.
 *
 * Answers false when another core holds the folder. A folder that cannot hold a socket at all (a path too long for one,
 * a filesystem without them) is run unlocked rather than not at all.
 */
export async function holdFolder(dataDir: string): Promise<boolean> {
	const path = join(dataDir, "core.lock");
	const listen = () =>
		new Promise<"held" | "taken" | "unlockable">((resolve) => {
			const server = createServer((socket) => socket.end());
			server.once("error", (error: NodeJS.ErrnoException) => resolve(error.code === "EADDRINUSE" ? "taken" : "unlockable"));
			server.listen(path, () => {
				// Held for as long as the process lives, without keeping it alive.
				server.unref();
				resolve("held");
			});
		});
	const answered = () =>
		new Promise<boolean>((resolve) => {
			const socket = connect(path);
			socket.once("connect", () => {
				socket.destroy();
				resolve(true);
			});
			socket.once("error", () => resolve(false));
		});

	if ((await listen()) !== "taken") return true;
	if (await answered()) return false;
	rmSync(path, { force: true });
	return (await listen()) !== "taken";
}
