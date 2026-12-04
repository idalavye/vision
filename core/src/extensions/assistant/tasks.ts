/** The assistant's tools over Vision's own tasks: reading one, creating one, and changing its state. */
import type { VisionAPI, AssistantTool, TaskState } from "../../api.js";
import { arg, clip, takes } from "../shared.js";

/** What changes only Vision itself, so it runs without asking. Nothing here reaches another service. */
export const IN_VISION = ["set_task_state", "create_task"];

export function taskTools(vision: VisionAPI): AssistantTool[] {
	const idOf = (args: Record<string, unknown>) => arg(args, "id").toUpperCase();
	const named = (state: TaskState) => (state === "done" ? "done" : state === "later" ? "one that can wait" : "waiting on the engineer");
	const found = (args: Record<string, unknown>) => {
		const task = vision.tasks.get(idOf(args));
		if (!task) throw new Error(`No task ${arg(args, "id")}.`);
		return task;
	};
	return [
		{
			name: "read_task",
			description: "Read one Vision task: its state, what it binds, what it waits on and its latest events.",
			parameters: takes({ id: "The task's id, such as T-14." }),
			readOnly: true,
			title: (args) => `Read task ${idOf(args)}`,
			run: (args) => {
				const task = found(args);
				const events = task.flow.slice(-25);
				return [
					`${task.id} “${task.title}”: ${named(task.state)}.`,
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
					jira: { type: "string", description: "The Jira issue to bind, as its key, such as PAY-1312. Leave out when there is none." },
					merge_request: { type: "string", description: "The merge request to bind, as project path and number, such as pay/api!482. Leave out when there is none." },
				},
				required: ["title"],
				additionalProperties: false,
			},
			title: (args) => `Create task “${clip(arg(args, "title"), 60)}”`,
			run: (args) => {
				const title = arg(args, "title");
				const jira = arg(args, "jira").toUpperCase();
				const mr = arg(args, "merge_request");
				// Checked before anything is created: a task bound to something that cannot exist would sit there unfed.
				if (!title) throw new Error("A task needs a title. Nothing was created.");
				if (jira && !/^[A-Z][A-Z0-9]*-\d+$/.test(jira)) throw new Error(`${jira} is not a Jira issue key. Nothing was created.`);
				if (mr && !/^[^\s!]+\/[^\s!]+!\d+$/.test(mr)) throw new Error(`${mr} is not a merge request such as pay/api!482. Nothing was created.`);
				const task = vision.tasks.create(title, "later");
				vision.tasks.addEvent(task.id, { kind: "Created", source: "vision", who: "Vision", text: "Task created from chat." });
				if (jira) vision.tasks.bind(task.id, { kind: "jira", ref: jira, label: "" });
				if (mr) vision.tasks.bind(task.id, { kind: "gitlab", ref: mr, label: "" });
				const bound = [jira && `Jira ${jira}`, mr && `merge request ${mr}`].filter(Boolean).join(" and ");
				return `Created ${task.id} “${task.title}”${bound ? `, bound to ${bound}` : ""}. It is one that can wait.`;
			},
		},
		{
			name: "set_task_state",
			description: "Change one task's state in Vision. done closes it, later lets it wait, waiting puts it back as waiting on the engineer.",
			parameters: {
				type: "object",
				properties: {
					id: { type: "string", description: "The task's id, such as T-14." },
					state: { type: "string", enum: ["waiting", "later", "done"] },
				},
				required: ["id", "state"],
				additionalProperties: false,
			},
			title: (args) => `Set ${idOf(args)} to ${arg(args, "state")}`,
			run: (args) => {
				const task = vision.tasks.setState(idOf(args), arg(args, "state") as TaskState);
				if (!task) throw new Error(`No task ${arg(args, "id")}.`);
				return `${task.id} “${task.title}” is now ${named(task.state)}.`;
			},
		},
	];
}
