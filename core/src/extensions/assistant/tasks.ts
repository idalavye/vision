/** The assistant's tools over Vision's own tasks: reading one, creating one, and changing its state or its key. */
import type { VisionAPI, AssistantTool, Task, TaskState } from "../../api.js";
import { arg, clip, message, nameOf, takes } from "../shared.js";

/** What changes only Vision itself, so it runs without asking. Nothing here reaches another service. */
export const IN_VISION = ["set_task_state", "set_task_key", "create_task"];

export function taskTools(vision: VisionAPI): AssistantTool[] {
	const typedId = (args: Record<string, unknown>) => arg(args, "id").toUpperCase();
	/** The task as the engineer knows it, for the line the chat shows. */
	const shown = (args: Record<string, unknown>) => {
		try {
			return vision.tasks.find(typedId(args))?.key ?? typedId(args);
		} catch {
			// A key several tasks have: the call fails and says which.
			return typedId(args);
		}
	};
	const named = (state: TaskState) => (state === "done" ? "done" : state === "later" ? "one that can wait" : "waiting on the engineer");
	const found = (args: Record<string, unknown>): Task => {
		const task = vision.tasks.find(arg(args, "id"));
		if (!task) throw new Error(`No task ${arg(args, "id")}.`);
		return task;
	};
	const id = "The task's id, such as T-14, or its Jira key.";
	return [
		{
			name: "read_task",
			description: "Read one Vision task: its state, what it binds, what it waits on and its latest events.",
			parameters: takes({ id }),
			readOnly: true,
			title: (args) => `Read task ${shown(args)}`,
			run: (args) => {
				const task = found(args);
				const events = task.flow.slice(-25);
				return [
					`${nameOf(task)} “${task.title}”: ${named(task.state)}.`,
					"",
					"Bound:",
					...(task.bindings.length === 0 ? ["- nothing"] : task.bindings.map((b) => `- ${b.kind} ${b.ref}${b.label ? ` (${b.label})` : ""}`)),
					"",
					"Waiting on the engineer for:",
					...(task.asks.length === 0 ? ["- nothing"] : task.asks.map((ask) => `- ${ask.text}`)),
					"",
					`Latest events, oldest first (${events.length} of ${task.flow.length}):`,
					...events.map((event) => `- ${event.at.slice(0, 16)} ${event.kind}, ${event.who}: ${clip(event.text, 400)}`),
				].join("\n");
			},
		},
		{
			name: "create_task",
			description:
				"Create a new task in Vision when the engineer asks for one. Give it a short title, and bind the Jira issue or merge request it is about when there is one.",
			parameters: {
				type: "object",
				properties: {
					title: { type: "string", description: "A short title for the task." },
					jira: { type: "string", description: "The Jira issue it is about, as its key, such as PAY-1312, or its link. The task goes by that key. Leave out when there is none." },
					merge_request: { type: "string", description: "The merge request to bind, as project path and number, such as pay/api!482. Leave out when there is none." },
				},
				required: ["title"],
				additionalProperties: false,
			},
			title: (args) => `Create task “${clip(arg(args, "title"), 60)}”`,
			run: async (args) => {
				const title = arg(args, "title");
				const jira = arg(args, "jira");
				const mr = arg(args, "merge_request");
				// Checked before anything is created: a task bound to something that cannot exist would sit there unfed.
				if (!title) throw new Error("A task needs a title. Nothing was created.");
				const issue = jira
					? await vision.tasks.readKey(jira).catch((error) => {
							throw new Error(`${message(error)} Nothing was created.`);
						})
					: undefined;
				if (mr && !/^[^\s!]+\/[^\s!]+!\d+$/.test(mr)) throw new Error(`${mr} is not a merge request such as pay/api!482. Nothing was created.`);
				const created = vision.tasks.create(title, "later");
				vision.tasks.addEvent(created.id, { kind: "Created", source: "vision", who: "Vision", text: "Task created from chat." });
				if (issue) vision.tasks.setKey(created.id, issue);
				if (mr) vision.tasks.bind(created.id, { kind: "gitlab", ref: mr, label: "" });
				const task = vision.tasks.get(created.id) ?? created;
				const bound = [issue && `Jira ${issue.ref}`, mr && `merge request ${mr}`].filter(Boolean).join(" and ");
				const shared = issue?.shared.length ? ` ${issue.shared.map(nameOf).join(", ")} also ${issue.shared.length === 1 ? "has" : "have"} that key.` : "";
				return `Created ${nameOf(task)} “${task.title}”${bound ? `, bound to ${bound}` : ""}. It is one that can wait.${shared}`;
			},
		},
		{
			name: "set_task_state",
			description: "Change one task's state in Vision. done closes it, later lets it wait, waiting puts it back as waiting on the engineer.",
			parameters: {
				type: "object",
				properties: {
					id: { type: "string", description: id },
					state: { type: "string", enum: ["waiting", "later", "done"] },
				},
				required: ["id", "state"],
				additionalProperties: false,
			},
			title: (args) => `Set ${shown(args)} to ${arg(args, "state")}`,
			run: (args) => {
				const task = vision.tasks.setState(found(args).id, arg(args, "state") as TaskState);
				if (!task) throw new Error(`No task ${arg(args, "id")}.`);
				return `${nameOf(task)} “${task.title}” is now ${named(task.state)}.`;
			},
		},
		{
			name: "set_task_key",
			description:
				"Give a task its Jira key, or change or remove it, when the engineer asks. The task then goes by that key. It changes only Vision: nothing is sent to Jira.",
			parameters: {
				type: "object",
				properties: {
					id: { type: "string", description: id },
					jira: { type: "string", description: "The Jira key, such as PAY-1312, or the issue's link. An empty string removes the task's key." },
				},
				required: ["id", "jira"],
				additionalProperties: false,
			},
			title: (args) => (arg(args, "jira") ? `Set ${shown(args)}'s Jira key to ${clip(arg(args, "jira"), 60)}` : `Remove ${shown(args)}'s Jira key`),
			run: async (args) => {
				const before = found(args);
				const jira = arg(args, "jira");
				// Left out is not "remove it".
				if (typeof args.jira !== "string") throw new Error("Give the Jira key, or an empty string to remove it. Nothing changed.");
				const issue = jira ? await vision.tasks.readKey(jira, before.id) : null;
				const task = vision.tasks.setKey(before.id, issue);
				if (!task) throw new Error(`No task ${arg(args, "id")}.`);
				const shared = issue?.shared.length ? ` ${issue.shared.map(nameOf).join(", ")} also ${issue.shared.length === 1 ? "has" : "have"} that key.` : "";
				return `${nameOf(task)} “${task.title}” ${issue ? `has the Jira key ${issue.ref}` : "had its Jira key removed"}.${shared}`;
			},
		},
	];
}
