/** The assistant's tools over Vision's own tasks: reading one, and changing its state. */
import type { VisionAPI, AssistantTool, TaskState } from "../../api.js";
import { arg, clip, takes } from "../shared.js";

/** What changes only Vision itself, so it runs without asking. Nothing here reaches another service. */
export const IN_VISION = ["set_task_state"];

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
