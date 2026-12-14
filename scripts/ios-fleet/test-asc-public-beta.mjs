// check-public-beta (asc-api.mjs) judges a build on the external path:
// Apple's externalBuildState for the exact build, and the build's assignment
// to an external group, read from the group's own builds list.  These tests
// pin the three verdicts the post-sync recheck has to tell apart, plus the
// approved-but-unassigned case:
//
//   1. external pending        -- the build exists and is assigned, but Beta
//                                 App Review has not approved it yet.
//   2. approved + assigned     -- IN_BETA_TESTING and a member of Public Beta.
//   3. target absent           -- an older build is approved, but the target
//                                 build is not in App Store Connect at all;
//                                 the older approval must NOT be reported as
//                                 the target's verdict.
//   4. approved, unassigned    -- IN_BETA_TESTING but in no external group, so
//                                 no external tester can install it yet.
//   5. assigned, invite-only   -- IN_BETA_TESTING and assigned, but no
//                                 assigned group has its public link enabled
//                                 (an invite-only group, or Public Beta with
//                                 the link disabled): assigned, not
//                                 public-ready.  Jet's seq 601 follow-up
//                                 cases; both used to score rc 0.
//
// The real client runs against a local server with a synthetic key: no
// network, no fleet-secrets, no real secret.
import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { generateKeyPairSync } from "node:crypto";
import { createServer } from "node:http";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import test from "node:test";

const here = dirname(fileURLToPath(import.meta.url));
const script = join(here, "asc-api.mjs");

const keyPem = generateKeyPairSync("ec", { namedCurve: "prime256v1" }).privateKey
  .export({ type: "pkcs8", format: "pem" });

const APP_ID = "app-1";
const GROUP_ID = "grp-public";
const PUBLIC_LINK = "https://testflight.apple.com/join/TESTLINK";

const buildRow = (id, version) => ({
  id, type: "builds",
  attributes: { version, uploadedDate: "2026-12-14T00:00:00Z", processingState: "VALID", usesNonExemptEncryption: false }
});
const detailRow = (externalBuildState, internalBuildState) => ({
  data: { id: "detail-1", type: "buildBetaDetails", attributes: { externalBuildState, internalBuildState } }
});
const publicGroupRow = {
  id: GROUP_ID, type: "betaGroups",
  attributes: { name: "Public Beta", isInternalGroup: false, publicLinkEnabled: true, publicLink: PUBLIC_LINK }
};
// A scenario may override the group's attributes (name / link state) to
// model an invite-only group or Public Beta with its link disabled.
const groupRowFor = (scenario) => ({
  ...publicGroupRow,
  attributes: { ...publicGroupRow.attributes, ...(scenario.groupAttrs || {}) }
});

// One scenario: { buildsByVersion: Map<version, buildId>,
//                 detail: {externalBuildState, internalBuildState} for the found build,
//                 groupBuildIds: [ids in Public Beta],
//                 newest: { version, externalBuildState } for the absent probe }
function startServer(scenario) {
  const server = createServer((req, res) => {
    const url = new URL(req.url, "http://127.0.0.1");
    const send = (obj) => {
      res.writeHead(200, { "Content-Type": "application/json" });
      res.end(JSON.stringify(obj));
    };
    if (url.pathname === "/v1/apps") {
      return send({ data: [{ id: APP_ID, type: "apps", attributes: { bundleId: "com.example.app" } }] });
    }
    if (url.pathname === "/v1/builds") {
      const version = url.searchParams.get("filter[version]");
      if (version) {
        const id = scenario.buildsByVersion.get(version);
        return send({ data: id ? [buildRow(id, version)] : [] });
      }
      // The absent-case probe: newest build, with its beta detail included.
      const n = scenario.newest;
      return send({
        data: [buildRow("build-newest", n.version)],
        included: [{ id: "detail-newest", type: "buildBetaDetails", attributes: { externalBuildState: n.externalBuildState, internalBuildState: "READY_FOR_BETA_TESTING" } }]
      });
    }
    if (/^\/v1\/builds\/[^/]+\/buildBetaDetail$/.test(url.pathname)) {
      return send(detailRow(scenario.detail.externalBuildState, scenario.detail.internalBuildState));
    }
    if (url.pathname === `/v1/apps/${APP_ID}/betaGroups`) {
      if (scenario.groupsPaged) {
        // The external group lives on page 2: a reader that stops at page 1
        // sees only the internal group and reports the build unassigned.
        if (!url.searchParams.get("cursor")) {
          return send({
            data: [{ id: "grp-internal", type: "betaGroups", attributes: { name: "Internal Testers", isInternalGroup: true, publicLinkEnabled: false, publicLink: null } }],
            links: { next: `/v1/apps/${APP_ID}/betaGroups?cursor=p2` }
          });
        }
        return send({ data: [groupRowFor(scenario)] });
      }
      return send({ data: [groupRowFor(scenario)] });
    }
    if (url.pathname === `/v1/betaGroups/${GROUP_ID}/builds`) {
      return send({ data: scenario.groupBuildIds.map((id) => buildRow(id, "202601010000")) });
    }
    res.writeHead(404, { "Content-Type": "application/json" });
    return res.end(JSON.stringify({ errors: [{ status: "404", code: "NOT_FOUND", title: "not found" }] }));
  });
  return new Promise((resolve) => {
    server.listen(0, "127.0.0.1", () => resolve(server));
  });
}

function run(port, args) {
  return new Promise((resolve) => {
    const child = spawn("node", [script, ...args], {
      env: {
        ...process.env,
        ASC_KEY_ID: "SYNTHETICKEYID1",
        ASC_ISSUER_ID: "synthetic-issuer",
        ASC_KEY_P8: keyPem,
        ASC_KEY_PATH: "",
        APPLE_API_KEY_ID: "",
        APPLE_API_ISSUER_ID: "",
        APPLE_API_KEY_P8_BASE64: "",
        ASC_API_BASE: `http://127.0.0.1:${port}`
      },
      stdio: ["ignore", "pipe", "pipe"]
    });
    let stdout = "";
    let stderr = "";
    child.stdout.on("data", (d) => { stdout += d; });
    child.stderr.on("data", (d) => { stderr += d; });
    child.on("close", (code) => resolve({ code, stdout, stderr }));
  });
}

async function check(scenario, buildVersion) {
  const server = await startServer(scenario);
  try {
    const { port } = server.address();
    const { code, stdout, stderr } = await run(port, ["check-public-beta", "com.example.app", buildVersion]);
    const verdict = JSON.parse(stdout.trim().split("\n").pop());
    return { code, verdict, stderr };
  } finally {
    server.close();
  }
}

test("external pending: assigned and in review is not approval", async () => {
  const { code, verdict, stderr } = await check({
    buildsByVersion: new Map([["202612150900", "build-target"]]),
    detail: { externalBuildState: "IN_BETA_REVIEW", internalBuildState: "READY_FOR_BETA_TESTING" },
    groupBuildIds: ["build-target"],
    newest: { version: "202612150900", externalBuildState: "IN_BETA_REVIEW" }
  }, "202612150900");
  assert.equal(code, 3, `expected rc 3 (pending), got ${code}: ${stderr}`);
  assert.equal(verdict.outcome, "pending");
  assert.equal(verdict.ok, false);
  assert.equal(verdict.externalBuildState, "IN_BETA_REVIEW");
  assert.equal(verdict.externalGroups[0].member, true);
});

test("approved + assigned: IN_BETA_TESTING and a Public Beta member passes", async () => {
  const { code, verdict, stderr } = await check({
    buildsByVersion: new Map([["202612140919", "build-target"]]),
    detail: { externalBuildState: "IN_BETA_TESTING", internalBuildState: "READY_FOR_BETA_TESTING" },
    groupBuildIds: ["build-target"],
    newest: { version: "202612140919", externalBuildState: "IN_BETA_TESTING" }
  }, "202612140919");
  assert.equal(code, 0, `expected rc 0, got ${code}: ${stderr}`);
  assert.equal(verdict.outcome, "approved-assigned");
  assert.equal(verdict.ok, true);
  assert.equal(verdict.buildId, "build-target");
  assert.equal(verdict.externalGroups.length, 1);
  assert.equal(verdict.externalGroups[0].name, "Public Beta");
  assert.equal(verdict.externalGroups[0].member, true);
  assert.equal(verdict.externalGroups[0].publicLink, PUBLIC_LINK);
  assert.deepEqual(verdict.assignedGroups, ["Public Beta"]);
  assert.deepEqual(verdict.publicLinkGroups, ["Public Beta"]);
});

test("invite-only membership is assigned but not public-ready (Jet seq 601 follow-up)", async () => {
  // The build sits only in an invite-only external group: invited testers
  // can install it, but scoring it rc 0 would claim the public verdict.
  const { code, verdict, stderr } = await check({
    buildsByVersion: new Map([["202612140919", "build-target"]]),
    detail: { externalBuildState: "IN_BETA_TESTING", internalBuildState: "READY_FOR_BETA_TESTING" },
    groupBuildIds: ["build-target"],
    groupAttrs: { name: "Invited Testers", publicLinkEnabled: false, publicLink: null },
    newest: { version: "202612140919", externalBuildState: "IN_BETA_TESTING" }
  }, "202612140919");
  assert.equal(code, 8, `expected rc 8 (assigned, invite-only), got ${code}: ${stderr}`);
  assert.equal(verdict.outcome, "assigned-invite-only");
  assert.equal(verdict.ok, false);
  assert.deepEqual(verdict.assignedGroups, ["Invited Testers"]);
  assert.deepEqual(verdict.publicLinkGroups, []);
});

test("Public Beta membership with the public link disabled is not public-ready (Jet seq 601 follow-up)", async () => {
  const { code, verdict, stderr } = await check({
    buildsByVersion: new Map([["202612140919", "build-target"]]),
    detail: { externalBuildState: "IN_BETA_TESTING", internalBuildState: "READY_FOR_BETA_TESTING" },
    groupBuildIds: ["build-target"],
    groupAttrs: { publicLinkEnabled: false, publicLink: null },
    newest: { version: "202612140919", externalBuildState: "IN_BETA_TESTING" }
  }, "202612140919");
  assert.equal(code, 8, `expected rc 8 (assigned, link disabled), got ${code}: ${stderr}`);
  assert.equal(verdict.outcome, "assigned-invite-only");
  assert.equal(verdict.ok, false);
  assert.deepEqual(verdict.assignedGroups, ["Public Beta"]);
  assert.deepEqual(verdict.publicLinkGroups, []);
});

test("target absent: an older approved build is not the target's verdict", async () => {
  const { code, verdict, stderr } = await check({
    buildsByVersion: new Map([["202612132052", "build-older"]]),
    detail: { externalBuildState: "IN_BETA_TESTING", internalBuildState: "READY_FOR_BETA_TESTING" },
    groupBuildIds: ["build-older"],
    newest: { version: "202612132052", externalBuildState: "IN_BETA_TESTING" }
  }, "202612150900");
  assert.equal(code, 4, `expected rc 4 (absent), got ${code}: ${stderr}`);
  assert.equal(verdict.outcome, "absent");
  assert.equal(verdict.ok, false);
  assert.equal(verdict.buildId, null);
  // The older build's approval is reported as a fact about the older build,
  // in newestPresent -- never as the target's state.
  assert.equal(verdict.newestPresent.version, "202612132052");
  assert.equal(verdict.newestPresent.externalBuildState, "IN_BETA_TESTING");
  assert.notEqual(verdict.externalBuildState, "IN_BETA_TESTING");
});

test("an external group on a later page still counts (group list is paged)", async () => {
  const { code, verdict, stderr } = await check({
    buildsByVersion: new Map([["202612140919", "build-target"]]),
    detail: { externalBuildState: "IN_BETA_TESTING", internalBuildState: "READY_FOR_BETA_TESTING" },
    groupBuildIds: ["build-target"],
    groupsPaged: true,
    newest: { version: "202612140919", externalBuildState: "IN_BETA_TESTING" }
  }, "202612140919");
  assert.equal(code, 0, `expected rc 0, got ${code}: ${stderr}`);
  assert.equal(verdict.outcome, "approved-assigned");
  assert.equal(verdict.externalGroups.length, 1);
  assert.equal(verdict.externalGroups[0].name, "Public Beta");
});

test("approved but unassigned: IN_BETA_TESTING in no external group reaches nobody", async () => {
  const { code, verdict, stderr } = await check({
    buildsByVersion: new Map([["202612140919", "build-target"]]),
    detail: { externalBuildState: "IN_BETA_TESTING", internalBuildState: "READY_FOR_BETA_TESTING" },
    groupBuildIds: [],
    newest: { version: "202612140919", externalBuildState: "IN_BETA_TESTING" }
  }, "202612140919");
  assert.equal(code, 5, `expected rc 5 (approved, unassigned), got ${code}: ${stderr}`);
  assert.equal(verdict.outcome, "approved-unassigned");
  assert.equal(verdict.ok, false);
  assert.equal(verdict.externalGroups[0].member, false);
});
