/**
 * How far the assistant may act on sessions without a press, as the engineer set it in the app. Shared by the
 * extensions that bring the session tools. Both are off until the app says otherwise: then every call waits for the
 * engineer to allow it in the chat.
 */
export const leadPolicy = {
	/** Message, steer and stop sessions on this Mac. */
	smallDecisions: false,
	/** Start a session in a space. pi runs commands without asking. */
	startsSessions: false,
};

export const LEAD_INSTRUCTIONS = [
	"You are also the lead over the engineer's coding-agent sessions. Sessions live in spaces (task, review, qa, oncall and any the engineer adds) and are named “<space> <key>”.",
	"message_session, stop_session and start_session act on sessions on this Mac. Use them when the engineer asks, or when a session plainly needs it, and say what you did.",
	"Nothing you do with them leaves the Mac. A comment, approval, merge or Slack or Jira message is still a draft the engineer sends.",
].join("\n");
