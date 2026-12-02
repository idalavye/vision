import assert from "node:assert/strict";
import { test } from "node:test";
import { checkTag, missingSecrets, REQUIRED_SECRETS } from "../release-guard.mjs";

test("the tag must be v<version>", () => {
	assert.equal(checkTag("v0.1.0", "0.1.0").ok, true);
	for (const ref of ["0.1.0", "v0.1.1", "desktop-v0.1.0", "main", ""]) {
		const result = checkTag(ref, "0.1.0");
		assert.equal(result.ok, false, ref);
		assert.match(result.message, /expected v0\.1\.0/);
	}
});

test("every missing secret is named, and blank counts as missing", () => {
	assert.deepEqual(missingSecrets({}), REQUIRED_SECRETS);
	const env = Object.fromEntries(REQUIRED_SECRETS.map((name) => [name, "set"]));
	assert.deepEqual(missingSecrets(env), []);
	assert.deepEqual(missingSecrets({ ...env, APPLE_ID: "  " }), ["APPLE_ID"]);
});
