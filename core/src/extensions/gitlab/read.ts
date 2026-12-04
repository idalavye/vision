/** The assistant's way to read one merge request. Only GETs, through the connection the extension already has. */
import type { VisionAPI } from "../../api.js";
import { arg, clip, excerpt, message, takes } from "../shared.js";

interface Threads {
	title: string;
	state: string;
	label: string;
	url: string | null;
	approved: boolean;
	threads: {
		status: string;
		file: string | null;
		line: number | null;
		notes: { who: string; body: string }[];
	}[];
}

export function mergeRequestTools(
	vision: VisionAPI,
	gitlab: {
		parse(text: string): { project: string; iid: number } | undefined;
		threads(ref: string): Promise<Threads>;
		description(ref: string): Promise<string>;
	},
): void {
	/** A bare `!41` means the one a task binds, when only one does. */
	function whole(typed: string): string {
		const short = /^!?(\d+)$/.exec(typed)?.[1];
		if (!short) return typed;
		const refs = new Set(
			vision.tasks.list().flatMap((task) => task.bindings.filter((b) => b.kind === "gitlab" && b.ref.includes("/") && b.ref.endsWith(`!${short}`)).map((b) => b.ref)),
		);
		const [only] = refs;
		if (refs.size === 1 && only) return only;
		throw new Error(`Which project is !${short} in? Write it as group/project!${short}.`);
	}

	async function read(typed: string): Promise<string> {
		const parsed = gitlab.parse(whole(typed));
		if (!parsed) throw new Error(`“${clip(typed, 80)}” is not a merge request. Write it as group/project!7.`);
		const ref = `${parsed.project}!${parsed.iid}`;
		try {
			const [found, description] = [await gitlab.threads(ref), await gitlab.description(ref)];
			const threads = found.threads.slice(-30);
			return [
				`${ref}: ${found.title}`,
				`State and pipeline: ${found.label}. You have ${found.approved ? "" : "not "}approved it.`,
				...(found.url ? [`Link: ${found.url}`] : []),
				"",
				"Description:",
				excerpt(description, 3_000) || "(empty)",
				"",
				found.threads.length === 0 ? "No comment threads." : `Comment threads (${threads.length} of ${found.threads.length}):`,
				...threads.map((thread) => {
					const place = thread.file ? `${thread.file}${thread.line ? `:${thread.line}` : ""}` : "General";
					const notes = thread.notes.slice(-6).map((note) => `    ${note.who}: ${excerpt(note.body, 500)}`);
					return [`- ${place} [${thread.status}]`, ...notes].join("\n");
				}),
			].join("\n");
		} catch (error) {
			const why = message(error);
			throw new Error(why === "not found" ? `GitLab has no merge request ${ref}, or this token cannot see it.` : `Could not read ${ref}: ${why}`);
		}
	}

	vision.registerTools(() => [
		{
			name: "read_merge_request",
			description: "Read one GitLab merge request: state, pipeline, description and comment threads.",
			parameters: takes({ ref: "As group/project!7, or its link." }),
			readOnly: true,
			title: (args) => `Read merge request ${arg(args, "ref")}`,
			run: (args) => read(arg(args, "ref")),
		},
	]);
}
