import test from "node:test";
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import vm from "node:vm";

const html = await readFile(new URL("../maintdesk_app.html", import.meta.url), "utf8");
const workspaceCode = await readFile(new URL("../industry_workspaces.js", import.meta.url), "utf8");
const helperStart = html.indexOf("function buildIndustrySwitchSecondaries(current,selected,existing){");
const helperEnd = html.indexOf("\n}\n", helperStart) + 2;
const switchStart = html.indexOf("async function savePrimaryIndustry(slug){");
const switchEnd = html.indexOf("\nasync function saveIndustryProfile(){", switchStart);
assert.ok(helperStart >= 0 && helperEnd > helperStart, "industry secondary helper must exist");
assert.ok(switchStart >= 0 && switchEnd > switchStart, "industry switch handler must exist");
const helperSource = html.slice(helperStart, helperEnd);
const switchSource = html.slice(switchStart, switchEnd);
const chooseStart = workspaceCode.indexOf("async function chooseIndustryWorkspace(slug){");
const chooseEnd = workspaceCode.indexOf("\nasync function sfIndustryHub(){", chooseStart);
assert.ok(chooseStart >= 0 && chooseEnd > chooseStart, "industry workspace picker must exist");
const chooseSource = workspaceCode.slice(chooseStart, chooseEnd);

function harness({ profile, response = { data: { company_id: "company-1", primary_industry_slug: "logistics-transport" }, error: null }, manager = true } = {}) {
  const calls = { payload: null, scope: null, alert: [], reload: 0, selector: 0, nav: 0, draw: 0 };
  const button = { disabled: false };
  const sandbox = {
    INDUSTRY_PROFILE: profile ?? { primary_industry_slug: "hospitality-tourism", secondary_industry_slugs: ["property-management-facilities", "logistics-transport", "property-management-facilities"] },
    INDUSTRIES: [{ slug: "logistics-transport" }, { slug: "workshops" }],
    me: { company_id: "company-1" },
    $: (id) => id === "industryQuickAccessBtn" ? button : null,
    isMgr: () => manager,
    confirm: () => true,
    cur: "dash",
    alert: (message) => calls.alert.push(message),
    loadIndustryProfile: async () => { calls.reload++; },
    renderIndustrySelector: () => { calls.selector++; },
    buildNav: () => { calls.nav++; },
    draw: () => { calls.draw++; },
    sb: {
      from: (table) => {
        assert.equal(table, "company_industry_profiles");
        return {
          update: (payload) => {
            calls.payload = payload;
            return {
              eq: (column, value) => {
                calls.scope = { column, value };
                return {
                  select: (columns) => {
                    calls.columns = columns;
                    return { maybeSingle: async () => response };
                  }
                };
              }
            };
          }
        };
      }
    }
  };
  vm.runInNewContext(`${helperSource}\n${switchSource}\n${chooseSource}\nglobalThis.__build = buildIndustrySwitchSecondaries; globalThis.__save = savePrimaryIndustry; globalThis.__choose = chooseIndustryWorkspace;`, sandbox);
  return { calls, button, save: sandbox.__save, build: sandbox.__build, choose: sandbox.__choose, sandbox };
}

test("industry switch retains previous primary and other secondary activities without duplicates", async () => {
  const h = harness();
  await h.save("logistics-transport");
  assert.deepEqual(Array.from(h.calls.payload.secondary_industry_slugs), ["property-management-facilities", "hospitality-tourism"]);
  assert.equal(h.calls.payload.primary_industry_slug, "logistics-transport");
  assert.deepEqual(h.calls.scope, { column: "company_id", value: "company-1" });
  assert.equal(h.calls.draw, 1);
  assert.equal(h.button.disabled, false);
  assert.deepEqual(h.calls.alert, []);
});

test("switching to an existing secondary removes it and retains the old primary", () => {
  assert.deepEqual(
    Array.from(harness().build("workshops", "property-management-facilities", ["property-management-facilities", "logistics-transport", "logistics-transport"])),
    ["logistics-transport", "workshops"]
  );
});

test("secondary list never exceeds the database limit of eight", () => {
  const existing = ["a", "b", "c", "d", "e", "f", "g", "h"];
  assert.equal(harness().build("hospitality-tourism", "workshops", existing).length, 8);
});

test("database errors report failure, reload the saved profile and re-enable the selector", async () => {
  const h = harness({ response: { data: null, error: { message: "permission denied" } } });
  await h.save("logistics-transport");
  assert.match(h.calls.alert[0], /permission denied/);
  assert.equal(h.calls.reload, 1);
  assert.equal(h.calls.selector, 1);
  assert.equal(h.calls.draw, 0);
  assert.equal(h.button.disabled, false);
});

test("missing company profile row does not report a false successful switch", async () => {
  const h = harness({ response: { data: null, error: null } });
  await h.save("logistics-transport");
  assert.match(h.calls.alert[0], /No company profile row was updated/);
  assert.equal(h.calls.draw, 0);
  assert.equal(h.button.disabled, false);
});

test("non-managers and unsupported industry slugs cannot write a profile", async () => {
  const denied = harness({ manager: false });
  await denied.save("logistics-transport");
  assert.equal(denied.calls.payload, null);
  const invalid = harness();
  await invalid.save("purple-everything");
  assert.equal(invalid.calls.payload, null);
});


test("Quick Access industry selection uses the same activity-preserving company-scoped save path", async () => {
  const h = harness();
  await h.choose("logistics-transport");
  assert.equal(h.calls.payload.primary_industry_slug, "logistics-transport");
  assert.deepEqual(Array.from(h.calls.payload.secondary_industry_slugs), ["property-management-facilities", "hospitality-tourism"]);
  assert.deepEqual(h.calls.scope, { column: "company_id", value: "company-1" });
  assert.equal(h.sandbox.cur, "industry_workspace");
  assert.equal(h.calls.draw, 2);
});

test("Quick Access cancellation leaves the company industry unchanged", async () => {
  const h = harness();
  h.sandbox.confirm = () => false;
  await h.choose("logistics-transport");
  assert.equal(h.calls.payload, null);
  assert.equal(h.sandbox.cur, "dash");
});
