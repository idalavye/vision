/**
 * Code mode: Pi Durable's own `codemode` tool, in which the model writes JavaScript that calls the assistant's tools.
 * The script runs in a QuickJS VM in a worker thread: no files, no network, no Node. Its tool calls are ordinary tool
 * calls, so one that may change something waits for the engineer like any other.
 */
import { CodemodeSandbox } from "@earendil-works/pi-codemode";
import { createCodemodeExtension } from "@earendil-works/pi-durable/codemode";

export const CODE_TOOL = "codemode";

/** The longest a script may compute between two results. Waiting for a tool, or for the engineer, does not count. */
const COMPUTING = 10_000;
/** The tool calls one script may make. */
const MOST_CALLS = 50;

type Options = Parameters<CodemodeSandbox["start"]>[1];
type Run = ReturnType<CodemodeSandbox["start"]>;

/**
 * Pi Durable starts a script with no deadline, and a deadline would count the wait for the engineer. So a script is
 * bounded by what it does instead: how long it computes, and how many calls it makes.
 */
class BoundedSandbox extends CodemodeSandbox {
	override start(code: string, options: Options): Run {
		const stop = new AbortController();
		let why = false;
		let timer: NodeJS.Timeout | undefined;
		let latest = 0;
		let end: (result: Awaited<Run["result"]>) => void = () => undefined;
		const stopped = new Promise<Awaited<Run["result"]>>((resolve) => {
			end = resolve;
		});
		const halt = (message: string) => {
			if (why) return;
			why = true;
			clearTimeout(timer);
			// Answered before the VM is stopped: an abort Pi Durable did not ask for would read as a shutdown.
			end({ ok: false, error: { kind: "timeout", message }, output: [], calls: [] });
			stop.abort();
		};
		const computing = () => {
			clearTimeout(timer);
			timer = setTimeout(() => halt("The script computed for too long and was stopped."), COMPUTING);
		};
		computing();
		const run = super.start(code, {
			...options,
			signal: options.signal ? AbortSignal.any([options.signal, stop.signal]) : stop.signal,
			onCall: (call) => {
				if (why) return;
				if (call.id > MOST_CALLS) return halt(`The script made more than ${MOST_CALLS} calls and was stopped.`);
				options.onCall(call);
			},
			onIdle: (seq, issued) => {
				if (seq === latest) clearTimeout(timer);
				options.onIdle?.(seq, issued);
			},
		});
		return {
			result: Promise.race([stopped, run.result]).finally(() => clearTimeout(timer)),
			deliver: (seq, now, id, outcome) => {
				if (why) return;
				latest = seq;
				computing();
				run.deliver(seq, now, id, outcome);
			},
			get finished() {
				return why || run.finished;
			},
		};
	}
}

export const codeExtension = () =>
	createCodemodeExtension({
		sandbox: new BoundedSandbox({ memoryLimitBytes: 64 * 1024 * 1024 }),
		// No `models.*`: a script must not spend on the AI service by itself.
		models: false,
	});
