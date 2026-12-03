import type { NewAsk } from "./kernel/asks.js";
import type { Binding, EventSource, Store, TaskState } from "./kernel/store.js";

interface Sample {
	title: string;
	state: TaskState;
	bindings: [Binding["kind"], string, string][];
	flow: [kind: string, source: EventSource, who: string, text: string, note?: string, detail?: Record<string, unknown>][];
	/** What the task waits on you for, and how many minutes ago it started to. */
	asks?: [minutes: number, source: EventSource, text: string, detail: NonNullable<NewAsk["detail"]>][];
	/** Merge requests offered for binding: ref, title, and the issue they mention. */
	suggestions?: [ref: string, title: string, issue: string][];
}

/** The sample tasks from the mockups, for trying the app before Jira, GitLab and Slack are connected. */
const SAMPLES: Sample[] = [
	{
		title: "Idempotency keys for capture retry",
		state: "later",
		bindings: [
			["jira", "PAY-1287", "In Progress"],
			["session", "PAY-1287", "pi"],
		],
		flow: [["Session", "session", "PAY-1287 · pi", "Running the capture retry tests, 3 of 12 passing."]],
	},
	{
		title: "Settlement report drops FX rows",
		state: "later",
		bindings: [
			["jira", "PAY-1320", "In Progress"],
			["session", "PAY-1320", "opencode"],
		],
		flow: [
			["Session", "session", "PAY-1320 · opencode", "Wrote the FX rounding fix. Nothing is committed yet."],
			["Mention", "jira", "Mert", "“@you can you confirm the rounding rule?”"],
		],
	},
	{
		title: "Migrate notifications to queue",
		state: "later",
		bindings: [["gitlab", "!489", "pipeline running"]],
		flow: [["Review request", "gitlab", "Elif", "Requested your review on !489. 14 files, 312 added, 88 removed."]],
	},
	{
		title: "3DS fallback flow",
		state: "waiting",
		bindings: [
			["jira", "PAY-1298", "Ready for QA"],
			["session", "qa PAY-1298", "opencode"],
			["slack", "#release-train", "thread, always"],
		],
		flow: [
			["Status", "jira", "Jira", "PAY-1298 moved to Ready for QA. You own QA."],
			["Session", "session", "qa PAY-1298 · opencode", "On the 3DS fallback checklist, step 4 of 7."],
			["Mention", "slack", "Mert · #release-train", "“@you QA sign-off for PAY-1298 before Thursday?”"],
		],
	},
	{
		title: "Refund 500 on partial capture",
		state: "waiting",
		bindings: [
			["jira", "PAY-1312", "In Review"],
			["gitlab", "!482", "pipeline passed"],
			["session", "review PAY-1312", "pi"],
		],
		flow: [
			["Status", "jira", "Jira", "PAY-1312 moved to In Review. You are the reviewer."],
			["Reply", "gitlab", "Deniz", "Replied on 2 threads and pushed a3f9c1e."],
		],
		asks: [
			[
				95,
				"gitlab",
				"Reply to Deniz on `refund/capture.go:141`",
				{ ref: "!482", discussion: "d1", excerpt: "Guarded the nil capture in a3f9c1e. Can you take another look?" },
			],
		],
	},
	{
		title: "Webhook dispatcher retries",
		state: "waiting",
		bindings: [
			["jira", "PAY-1305", "In Review"],
			["gitlab", "!476", "pipeline failed"],
			["gitlab", "!473", "1 of 2 approvals"],
			["slack", "#payments-eng", "thread, always"],
			["slack", "#incidents", "channel, when related"],
		],
		flow: [
			["Opened", "gitlab", "You", "Opened !476 Add retry to webhook dispatcher", undefined, { ref: "!476", project: "payments/platform/webhook-dispatcher" }],
			// A second repository, so the flow shows which one each merge request is in.
			["Commits", "gitlab", "Mert", "added 1 commit on !473.", undefined, { ref: "!473", project: "payments/web/checkout-bff" }],
			[
				"Review comment",
				"gitlab",
				"Elif",
				"“This retries a 4xx too. Should only timeouts and 5xx go round again?”",
				"On !476 Add retry to webhook dispatcher",
				{ ref: "!476", project: "payments/platform/webhook-dispatcher", discussion: "d1", place: "dispatch/retry.go:48" },
			],
			[
				"Reply",
				"gitlab",
				"Deniz",
				"“Raised it to 10 seconds, the provider is slower on staging.”",
				"On !476 Add retry to webhook dispatcher",
				{ ref: "!476", project: "payments/platform/webhook-dispatcher", discussion: "d2", place: "dispatch/client.go:21", answers: { who: "You", excerpt: "Is 2 seconds enough of a timeout for the first attempt?" } },
			],
			["Message", "slack", "Selin · #payments-eng", "“Staging webhooks are timing out again since the dispatcher change landed.”"],
			["Pipeline", "gitlab", "Pipeline", "Failed on !476. The integration-tests job timed out.", undefined, { ref: "!476", project: "payments/platform/webhook-dispatcher" }],
			[
				"Message",
				"slack",
				"Mert · #incidents",
				"“Seeing webhook timeouts on staging since about 16:30.”",
				"Matched to this task: same timeouts as the failed job on !476.",
			],
			["Mention", "slack", "Selin · #payments-eng", "“@you can you confirm !476 is safe to revert?”"],
			// Enough below to make the flow scroll, ending on a long event with a note.
			["Session", "session", "review PAY-1305 · pi", "Reading the dispatcher diff and the staging logs."],
			["Reply", "gitlab", "Deniz", "“The retry loop has no cap, so one slow endpoint holds a worker for minutes.”"],
			[
				"Message",
				"slack",
				"Selin · #payments-eng",
				"“If we revert, the queued retries from this afternoon are dropped. Can we instead cap the attempts at five, shorten the timeout to two seconds and ship that today, then follow up with backoff tomorrow?”",
				"Matched to this task: a reply in the thread you follow.",
			],
		],
		asks: [
			[52, "gitlab", "Pipeline failed on !476", { ref: "!476" }],
			[
				31,
				"gitlab",
				"Reply to Elif on `dispatcher/retry.go:57`",
				{ ref: "!473", discussion: "d2", excerpt: "Should a 429 count against the retry budget, or wait for Retry-After first?" },
			],
			[8, "slack", "Answer Selin in #payments-eng", { ref: "#payments-eng", excerpt: "@you can you confirm !476 is safe to revert?" }],
		],
		suggestions: [
			["payments/platform/webhook-dispatcher!479", "PAY-1305 Cap the retry backoff at one minute", "PAY-1305"],
			["payments/web/checkout-bff!91", "Show retried webhooks on the order page", "PAY-1305"],
		],
	},
];

export function seedSample(store: Store): void {
	for (const sample of SAMPLES) {
		const task = store.createTask(sample.title, sample.state);
		for (const [kind, ref, label] of sample.bindings) store.bind(task.id, { kind, ref, label });
		for (const [kind, source, who, text, note, detail] of sample.flow) store.addEvent(task.id, { kind, source, who, text, note: note ?? null, detail: detail ?? null });
		// addEvent keeps the state; restore the sample's own. A sample with asks waits because of them.
		store.setState(task.id, sample.asks ? "later" : sample.state);
		for (const [index, [minutes, source, text, detail]] of (sample.asks ?? []).entries()) {
			const at = new Date(Date.now() - minutes * 60_000).toISOString();
			store.asks.open(task.id, source, { key: `sample:${index}`, source, text, detail, at });
		}
		// Sample history is where things stand, not news.
		store.markSeen(task.id);
		for (const [ref, title, issue] of sample.suggestions ?? []) {
			store.suggestions.suggest(task.id, "gitlab", { kind: "gitlab", ref, label: "open", title, reason: `Mentions ${issue}`, because: { kind: "jira", ref: issue } });
		}
	}
}
