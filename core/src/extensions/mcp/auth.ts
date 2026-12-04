/**
 * OAuth sign-in for an MCP server reached over HTTP, with `@earendil-works/pi-mcp/oauth`. The tokens and the client
 * registration live in memory here; the app keeps them in the Keychain, as it does every secret. Vision never opens a
 * browser from the core: the app is given the address and opens it, on your press.
 */
import {
	completeMcpSignIn,
	listenForLoopbackSignIn,
	startMcpSignIn,
	waitForLoopbackSignIn,
	type McpOAuthServerStore,
	type McpOAuthSettings,
	type McpOAuthState,
	type OAuthChallenge,
} from "@earendil-works/pi-mcp/oauth";

/** How long the browser step may take. */
const PATIENCE = 5 * 60_000;

const kept = (state: McpOAuthState | undefined) => Boolean(state?.tokens || state?.clientInformation);

/** One server's sign-in, in memory. */
export class OAuthStore implements McpOAuthServerStore {
	private state: McpOAuthState | undefined;
	private lock: Promise<unknown> = Promise.resolve();
	/** There is something the app has not saved yet. */
	unsaved = false;

	constructor(private readonly changed: () => void) {}

	load(): McpOAuthState | undefined {
		return this.state && structuredClone(this.state);
	}

	save(state: McpOAuthState): void {
		const worth = kept(this.state) || kept(state);
		this.state = structuredClone(state);
		if (!worth) return;
		this.unsaved = true;
		this.changed();
	}

	/** One refresh at a time: two with the same refresh token can lose the grant. */
	withRefreshLock<T>(fn: () => Promise<T>): Promise<T> {
		const run = this.lock.then(fn, fn);
		this.lock = run.catch(() => undefined);
		return run;
	}

	get signedIn(): boolean {
		return Boolean(this.state?.tokens?.access_token);
	}

	/** What the Keychain gets: nothing that only a sign-in under way needs. Null when there is nothing to keep. */
	saved(): string | null {
		if (!kept(this.state)) return null;
		const { codeVerifier: _, oauthState: __, ...rest } = this.state as McpOAuthState;
		return JSON.stringify(rest);
	}

	/** What the Keychain had. */
	restore(saved: string): void {
		const state = JSON.parse(saved) as McpOAuthState;
		if (typeof state?.serverUrl !== "string") throw new Error("That is not a saved sign-in.");
		this.state = state;
	}

	forget(): void {
		this.state = undefined;
		this.unsaved = true;
		this.changed();
	}

	/** What must not appear in anything Vision shows or logs. */
	secrets(): string[] {
		const client = this.state?.clientInformation;
		return [this.state?.tokens?.access_token, this.state?.tokens?.refresh_token, this.state?.tokens?.id_token, client?.client_secret, this.state?.codeVerifier].filter(
			(value): value is string => Boolean(value),
		);
	}
}

/** The address a browser is sent to is the server's word: only a web page, and only over https beyond this computer. */
function webPage(address: string): string {
	const url = new URL(address);
	if (url.protocol === "https:" || (url.protocol === "http:" && ["127.0.0.1", "localhost", "[::1]"].includes(url.hostname))) return url.href;
	throw new Error("The server's sign-in page is not an https address, so Vision will not open it.");
}

export interface SignIn {
	/** The page to open. Null when the saved sign-in could be renewed without one. */
	url: string | null;
	/** Settles when the browser comes back and the tokens are saved, or fails with why not. */
	finished: Promise<void>;
}

export async function signIn(options: {
	serverUrl: string;
	store: OAuthStore;
	settings: McpOAuthSettings;
	challenge?: OAuthChallenge;
	signal: AbortSignal;
}): Promise<SignIn> {
	const { serverUrl, store, settings, challenge, signal } = options;
	const { callback, redirectUrl } = await listenForLoopbackSignIn({ serverUrl, store, settings });
	const close = () => callback.close().catch(() => undefined);
	try {
		const flow = { serverUrl, store, settings, clientName: "Vision", redirectUrl, signal, ...(challenge ? { challenge } : {}) };
		const started = await startMcpSignIn(flow);
		if (started.kind === "authorized") {
			await close();
			return { url: null, finished: Promise.resolve() };
		}
		const url = webPage(started.authorizationUrl);
		const waited = AbortSignal.any([signal, AbortSignal.timeout(PATIENCE)]);
		const finished = waitForLoopbackSignIn({ callback, authorization: started, signal: waited })
			.then((response) => completeMcpSignIn({ ...flow, authorization: started, response }))
			.finally(close);
		return { url, finished };
	} catch (error) {
		await close();
		throw error;
	}
}
