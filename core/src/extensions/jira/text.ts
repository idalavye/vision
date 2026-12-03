/**
 * A comment as a person would read it. Jira Cloud sends the Atlassian Document Format (a tree of nodes); Jira Data
 * Center sends wiki markup. Mentions become names, and a mention of the engineer becomes `@you`.
 */

/** A node of the Atlassian Document Format, as far as reading it needs. */
export interface AdfNode {
	type?: string;
	text?: string;
	attrs?: { id?: string; text?: string; shortName?: string; url?: string; timestamp?: string };
	content?: AdfNode[];
}

/** Nodes that end a line, so the words on either side do not run together. */
const BLOCKS = new Set(["paragraph", "heading", "listItem", "codeBlock", "blockquote", "panel", "tableCell", "tableHeader", "rule"]);

export function fromAdf(node: AdfNode, me: string): string {
	const attrs = node.attrs ?? {};
	switch (node.type) {
		case "text":
			return node.text ?? "";
		case "mention":
			return attrs.id === me ? "@you" : `@${(attrs.text ?? "someone").replace(/^@/, "")}`;
		case "emoji":
			return attrs.text ?? attrs.shortName ?? "";
		case "status":
			return attrs.text ?? "";
		case "hardBreak":
			return " ";
		case "inlineCard":
		case "blockCard":
		case "embedCard":
			return attrs.url ?? "";
		case "date":
			return Number.isFinite(Number(attrs.timestamp)) ? new Date(Number(attrs.timestamp)).toISOString().slice(0, 10) : "";
		case "media":
		case "mediaInline":
			return "[attachment]";
		default: {
			const inside = (node.content ?? []).map((child) => fromAdf(child, me)).join("");
			return BLOCKS.has(node.type ?? "") ? `${inside} ` : inside;
		}
	}
}

export function adfMentions(node: AdfNode, me: string): boolean {
	return (node.type === "mention" && node.attrs?.id === me) || (node.content ?? []).some((child) => adfMentions(child, me));
}

const WIKI_MENTION = /\[~([^\]]+)\]/g;

/** The usernames a wiki-markup comment mentions. */
export const wikiMentions = (text: string): string[] => [...text.matchAll(WIKI_MENTION)].map((match) => match[1] as string);

/** `nameOf` gives what to show for a mentioned username, without the `@`. */
export function fromWiki(text: string, nameOf: (username: string) => string): string {
	return (
		text
			.replace(/\{\{(.*?)\}\}/g, "$1")
			.replace(/\{(?:code|noformat|quote|panel|color)(?::[^}]*)?\}/g, " ")
			.replace(/!([^!\s|]+\.[A-Za-z0-9]{2,5})(?:\|[^!]*)?!/g, "[attachment]")
			.replace(/^[ \t]*(?:h[1-6]\.|bq\.|[*#]+|-)[ \t]+/gm, "")
			// *bold*, _italic_ and +underlined+, only around whole words: snake_case and 2*3 stay as they are.
			.replace(/(^|[\s(])([*_+])(\S(?:[^\n]*?\S)?)\2(?=$|[\s).,:;!?])/gm, "$1$3")
			.replace(WIKI_MENTION, (_, username: string) => `@${nameOf(username)}`)
			.replace(/\[([^\]|]+)\|(?:https?|mailto):[^\]]*\]/g, "$1")
			.replace(/\[((?:https?|mailto):[^\]|]+)\]/g, "$1")
	);
}
