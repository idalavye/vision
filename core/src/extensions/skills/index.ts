/**
 * Skills: folders in `<data folder>/skills`, one `SKILL.md` each, in the usual shape:
 *
 *     ---
 *     name: release-notes
 *     description: How to write release notes for this team.
 *     ---
 *     The instructions themselves.
 *
 * Only each skill's name and description travel with a message. The rest is read through `read_skill`, when a request
 * calls for it. Pi Durable has no skills of its own, so this is one read-only tool.
 */
import { readdirSync, readFileSync, realpathSync, statSync } from "node:fs";
import { join, relative, sep } from "node:path";
import type { AssistantTool, VisionAPI } from "../../api.js";
import { arg, clip } from "../shared.js";

interface Skill {
	/** The folder's name: what the model asks for. */
	name: string;
	description: string;
	/** Why it is not offered. */
	error: string | null;
	folder: string;
}

const NAME = /^[A-Za-z0-9][A-Za-z0-9_-]{0,63}$/;
/** Each skill costs a line in every message. */
const MOST = 40;
const LARGEST = 256 * 1024;
const MOST_FILES = 50;

function parts(text: string): { fields: Record<string, string>; body: string } {
	const match = /^﻿?---\r?\n([\s\S]*?)\r?\n---[ \t]*(?:\r?\n|$)/.exec(text);
	if (!match) return { fields: {}, body: text };
	// Not all of YAML: `key: value`, and a value carried over indented lines.
	const fields: Record<string, string> = {};
	let key = "";
	for (const line of (match[1] as string).split(/\r?\n/)) {
		const start = /^([A-Za-z0-9_-]+):\s*(.*)$/.exec(line);
		if (start) {
			key = start[1] as string;
			const value = (start[2] as string).trim();
			fields[key] = /^[>|][+-]?$/.test(value) ? "" : value.replace(/^(["'])(.*)\1$/, "$2");
		} else if (key && /^\s+\S/.test(line)) fields[key] = `${fields[key]} ${line.trim()}`.trim();
	}
	return { fields, body: text.slice(match[0].length) };
}

function text(path: string): string {
	const found = statSync(path);
	if (!found.isFile()) throw new Error("That is not a file.");
	if (found.size > LARGEST) throw new Error("That file is too large to read.");
	const read = readFileSync(path, "utf8");
	if (read.includes("\0")) throw new Error("That file is not text.");
	return read;
}

/** The other files in a skill's folder, as paths inside it. Hidden ones are left out. */
function files(folder: string, under = "", found: string[] = []): string[] {
	for (const entry of readdirSync(join(folder, under), { withFileTypes: true })) {
		if (found.length >= MOST_FILES) break;
		if (entry.name.startsWith(".")) continue;
		const path = under ? `${under}/${entry.name}` : entry.name;
		if (entry.isDirectory()) files(folder, path, found);
		else if (entry.isFile() && path !== "SKILL.md") found.push(path);
	}
	return found;
}

/** One file of a skill. The model chooses the path, so it must stay inside the folder, links followed. */
function inside(folder: string, file: string): string {
	const root = realpathSync(folder);
	let path: string;
	try {
		path = realpathSync(join(root, file));
	} catch {
		throw new Error(`The skill has no file ${file}.`);
	}
	const within = relative(root, path);
	if (!within || within.split(sep).some((part) => part.startsWith("."))) throw new Error("Only the skill's own files can be read.");
	return path;
}

export default function skills(vision: VisionAPI): void {
	const home = join(vision.home, "skills");

	/** Read afresh each time, so an edit counts from the next message. */
	function list(): Skill[] {
		let names: string[];
		try {
			names = readdirSync(home).filter((name) => !name.startsWith(".")).sort();
		} catch {
			return [];
		}
		const found: Skill[] = [];
		for (const name of names) {
			const folder = join(home, name);
			let description = "";
			let error: string | null = null;
			try {
				if (!statSync(folder).isDirectory()) continue;
				description = clip(parts(text(join(folder, "SKILL.md"))).fields.description ?? "", 300);
				if (!description) error = "SKILL.md needs a “description” between two “---” lines at the top.";
			} catch (why) {
				error = (why as NodeJS.ErrnoException).code === "ENOENT" ? "There is no SKILL.md in this folder." : "SKILL.md could not be read.";
			}
			if (!NAME.test(name)) error = "Name the folder with letters, digits, dashes and underscores only.";
			else if (!error && found.filter((skill) => !skill.error).length >= MOST) error = `Only ${MOST} skills are offered. Remove one you do not use.`;
			found.push({ name, description, error, folder });
		}
		return found;
	}

	function read(name: string, file: string): string {
		const skill = list().find((candidate) => candidate.name === name && !candidate.error);
		if (!skill) throw new Error(`There is no skill called ${name}.`);
		if (file) return text(inside(skill.folder, file));
		const others = files(skill.folder);
		const body = parts(text(join(skill.folder, "SKILL.md"))).body.trim();
		return others.length === 0 ? body : `${body}\n\nOther files in this skill, readable with “file”: ${others.join(", ")}`;
	}

	vision.registerTools((): AssistantTool[] => {
		const offered = list().filter((skill) => !skill.error);
		if (offered.length === 0) return [];
		return [
			{
				name: "read_skill",
				description: [
					"Read one of the engineer's skills: their own instructions for one kind of request. Read a skill only when the request is of the kind its line describes, then follow it. The skills:",
					...offered.map((skill) => `- ${skill.name}: ${skill.description}`),
				].join("\n"),
				parameters: {
					type: "object",
					properties: {
						name: { type: "string", description: "The skill's name" },
						file: { type: "string", description: "Another file of that skill, when its instructions name one" },
					},
					required: ["name"],
					additionalProperties: false,
				},
				readOnly: true,
				title: (args) => (arg(args, "file") ? `Read ${arg(args, "file")} of skill ${arg(args, "name")}` : `Read skill ${arg(args, "name")}`),
				run: async (args) => read(arg(args, "name"), arg(args, "file")),
			},
		];
	});

	vision.registerMethod("skills.list", () => ({ folder: home, skills: list().map(({ name, description, error }) => ({ name, description, error })) }));
}
