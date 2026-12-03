#!/usr/bin/env node
/**
 * Vision's version line. One version covers the app and the core; it lives in core/package.json, and the packaging
 * script stamps it into Vision.app.
 *
 *   node scripts/bump-version.mjs              decide and, when something changed, bump the patch number
 *   node scripts/bump-version.mjs --minor      bump the minor number instead (--major likewise)
 *   node scripts/bump-version.mjs --check      the same decision, writing nothing
 *
 * "Changed" is a path rule: any file under app/ or core/ since the last `v*` tag, minus documentation and tests.
 * No tag yet means the first release, which ships the version already in core/package.json.
 *
 * A bump also turns CHANGELOG.md's "Unreleased" section into the new version's, and refuses when it is empty: a
 * release always says what changed.
 *
 * Prints a `VISION_RELEASE=<version>` or `VISION_RELEASE=none` line. Only `node:` modules.
 */
import { execFileSync } from "node:child_process";
import { readFileSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { releaseUnreleased } from "./changelog.mjs";

const root = join(dirname(fileURLToPath(import.meta.url)), "..");
const check = process.argv.includes("--check");
const prefix = check ? "(check) " : "";
const part = process.argv.includes("--major") ? 0 : process.argv.includes("--minor") ? 1 : 2;

const readJson = (path) => JSON.parse(readFileSync(path, "utf8"));
const git = (...args) => execFileSync("git", args, { cwd: root, encoding: "utf8" }).trim();

const IGNORED = [/\.md$/, /(^|\/)tests?\//, /\.test\.[cm]?[jt]s$/, /^core\/src\/smoke\.ts$/];

export function nextVersion(version, which) {
	const numbers = version.split(".").map(Number);
	numbers[which] += 1;
	for (let i = which + 1; i < numbers.length; i += 1) numbers[i] = 0;
	return numbers.join(".");
}

function decide() {
	const tag = git("tag", "-l", "v*", "--sort=-v:refname").split("\n")[0];
	if (!tag) return { first: true, changed: true, tag: null };
	const files = git("diff", "--name-only", `${tag}..HEAD`, "--", "app", "core")
		.split("\n")
		.filter(Boolean)
		.filter((file) => !IGNORED.some((pattern) => pattern.test(file)));
	return { first: false, changed: files.length > 0, count: files.length, tag };
}

const pkgPath = join(root, "core", "package.json");
const lockPath = join(root, "core", "package-lock.json");
const pkg = readJson(pkgPath);
const decision = decide();

if (!decision.changed) {
	console.log(`${prefix}vision: nothing under app/ or core/ changed since ${decision.tag}; no release`);
	console.log("VISION_RELEASE=none");
	process.exit(0);
}

if (decision.first) {
	console.log(`${prefix}vision: first release, at the version already in core/package.json: ${pkg.version}`);
	console.log(`VISION_RELEASE=${pkg.version}`);
	console.log(`${prefix}Next: git tag v${pkg.version}, push main, then push the tag on its own.`);
	process.exit(0);
}

const next = nextVersion(pkg.version, part);
const changelogPath = join(root, "CHANGELOG.md");
let changelog;
try {
	// The date where the release is made, as YYYY-MM-DD.
	changelog = releaseUnreleased(readFileSync(changelogPath, "utf8"), next, new Date().toLocaleDateString("en-CA"));
} catch (error) {
	console.error(`${prefix}vision: ${error.message}`);
	process.exit(1);
}
console.log(`${prefix}vision: ${pkg.version} → ${next} (${decision.count} file(s) changed since ${decision.tag})`);
if (!check) {
	pkg.version = next;
	writeFileSync(pkgPath, `${JSON.stringify(pkg, null, 2)}\n`);
	const lock = readJson(lockPath);
	lock.version = next;
	if (lock.packages?.[""]) lock.packages[""].version = next;
	writeFileSync(lockPath, `${JSON.stringify(lock, null, 2)}\n`);
	writeFileSync(changelogPath, changelog);
}
console.log(`VISION_RELEASE=${next}`);
console.log(`${prefix}Next: commit "chore: bump version to ${next}", git tag v${next}, push main, then push the tag on its own.`);
