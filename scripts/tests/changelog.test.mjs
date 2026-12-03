import assert from "node:assert/strict";
import { execFileSync, spawnSync } from "node:child_process";
import { copyFileSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { test } from "node:test";
import { fileURLToPath } from "node:url";
import { notesFor, parseChangelog, releaseUnreleased } from "../changelog.mjs";

const root = join(dirname(fileURLToPath(import.meta.url)), "..", "..");
const sample = `# Changelog

Words about the file.

## Unreleased

- A new thing.
- Another.

## 0.1.2 - 2026-12-02

- The old thing.
`;

test("a version's lines are read, and only its own", () => {
	assert.equal(notesFor(sample, "0.1.2"), "- The old thing.");
	assert.equal(notesFor(sample, "Unreleased"), "- A new thing.\n- Another.");
	assert.equal(notesFor(sample, "0.1.3"), null);
});

test("Unreleased becomes the new version's section, and an empty one is left above it", () => {
	const released = releaseUnreleased(sample, "0.1.3", "2026-12-03");
	assert.deepEqual(parseChangelog(released).map((s) => [s.version, s.date, s.lines.length]), [
		["Unreleased", null, 0],
		["0.1.3", "2026-12-03", 2],
		["0.1.2", "2026-12-02", 1],
	]);
	assert.throws(() => releaseUnreleased(released, "0.1.4", "2026-12-04"), /nothing under "## Unreleased"/);
	assert.throws(() => releaseUnreleased(sample, "0.1.2", "2026-12-04"), /already has a 0\.1\.2/);
});

test("the repository's changelog has dated sections, newest first, none empty", () => {
	const sections = parseChangelog(readFileSync(join(root, "CHANGELOG.md"), "utf8"));
	assert.equal(sections[0].version, "Unreleased");
	const versions = sections.slice(1);
	for (const section of versions) {
		assert.ok(section.date, section.version);
		assert.ok(section.lines.length > 0, section.version);
	}
	const sorted = versions.map((s) => s.version).sort((a, b) => b.localeCompare(a, "en", { numeric: true }));
	assert.deepEqual(versions.map((s) => s.version), sorted);
	const { version } = JSON.parse(readFileSync(join(root, "core", "package.json"), "utf8"));
	assert.ok(notesFor(readFileSync(join(root, "CHANGELOG.md"), "utf8"), version), `no lines for ${version}`);
});

/** A throwaway repository with the bump script in it, one release tagged and one change since. */
function repository(changelog) {
	const folder = mkdtempSync(join(tmpdir(), "vision-bump-"));
	mkdirSync(join(folder, "scripts"));
	mkdirSync(join(folder, "core", "src"), { recursive: true });
	for (const name of ["bump-version.mjs", "changelog.mjs"]) copyFileSync(join(root, "scripts", name), join(folder, "scripts", name));
	writeFileSync(join(folder, "core", "package.json"), JSON.stringify({ version: "0.1.2" }));
	writeFileSync(join(folder, "core", "package-lock.json"), JSON.stringify({ version: "0.1.2", packages: { "": { version: "0.1.2" } } }));
	writeFileSync(join(folder, "CHANGELOG.md"), changelog);
	const git = (...args) => execFileSync("git", ["-c", "user.name=t", "-c", "user.email=t@example.com", "-c", "commit.gpgsign=false", "-c", "tag.gpgsign=false", ...args], { cwd: folder });
	git("init", "-q");
	git("add", "-A");
	git("commit", "-qm", "first");
	git("tag", "v0.1.2");
	writeFileSync(join(folder, "core", "src", "main.ts"), "// changed\n");
	git("add", "-A");
	git("commit", "-qm", "change");
	const bump = (...args) => spawnSync(process.execPath, [join(folder, "scripts", "bump-version.mjs"), ...args], { encoding: "utf8" });
	const read = (...path) => readFileSync(join(folder, ...path), "utf8");
	return { folder, bump, read };
}

test("bumping dates the Unreleased section as the new version", (t) => {
	const repo = repository(sample);
	t.after(() => rmSync(repo.folder, { recursive: true, force: true }));

	assert.equal(repo.bump("--check").status, 0);
	assert.equal(repo.read("CHANGELOG.md"), sample);

	const result = repo.bump();
	assert.equal(result.status, 0, result.stderr);
	assert.match(result.stdout, /VISION_RELEASE=0\.1\.3/);
	assert.match(repo.read("CHANGELOG.md"), /## Unreleased\n\n## 0\.1\.3 - \d{4}-\d{2}-\d{2}\n\n- A new thing\./);
	assert.equal(JSON.parse(repo.read("core", "package.json")).version, "0.1.3");
});

test("bumping with nothing under Unreleased is refused and writes nothing", (t) => {
	const empty = sample.replace("- A new thing.\n- Another.\n", "");
	const repo = repository(empty);
	t.after(() => rmSync(repo.folder, { recursive: true, force: true }));

	for (const args of [[], ["--check"]]) {
		const result = repo.bump(...args);
		assert.equal(result.status, 1);
		assert.match(result.stderr, /Unreleased/);
		assert.doesNotMatch(result.stdout, /VISION_RELEASE/);
	}
	assert.equal(repo.read("CHANGELOG.md"), empty);
	assert.equal(JSON.parse(repo.read("core", "package.json")).version, "0.1.2");
});
