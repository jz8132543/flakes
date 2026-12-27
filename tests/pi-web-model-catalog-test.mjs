import assert from "node:assert/strict";
import { execFile } from "node:child_process";
import { once } from "node:events";
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { createServer } from "node:http";
import { tmpdir } from "node:os";
import { promisify } from "node:util";

const [, , extension, refreshScript, port] = process.argv;
let gateway;
(await import(extension)).default({
  registerProvider(id, provider) {
    assert.equal(id, "gateway");
    gateway = provider;
  },
});
assert.equal(gateway.apiKey, "!cat /run/pi/gateway-key");

let response;
globalThis.fetch = async (url, options) => {
  assert.equal(url, "https://api.dora.im/v1/models");
  assert.equal(options.headers.Authorization, "Bearer fixture");
  return response;
};
const context = {
  allowNetwork: true,
  signal: new AbortController().signal,
  credential: { type: "api_key", key: "fixture" },
  stored: { models: [{ id: "retired" }], checkedAt: 1 },
  publish({ persist }) {
    context.stored = persist;
  },
};
const previous = context.stored;
for (response of [
  new Response(null, { status: 503 }),
  Response.json({}),
  Response.json({ data: [] }),
]) {
  await assert.rejects(gateway.refreshModels(context), /Magpie/);
  assert.equal(context.stored, previous);
}
assert.deepEqual(
  await gateway.refreshModels({ ...context, allowNetwork: false }),
  previous.models,
);

// Exercise the installed timer command, including Pi's successful no-op without credentials.
const home = mkdtempSync(`${tmpdir()}/pi-web-test-`);
const store = `${home}/.pi/agent/models-store.json`;
let skipped = true;
const server = createServer(async (req, res) => {
  assert.equal(req.method, "POST");
  assert.equal(req.url, "/api/models/refresh");
  let body = "";
  for await (const chunk of req) body += chunk;
  assert.deepEqual(JSON.parse(body), { provider: "gateway" });
  if (!skipped) {
    await gateway.refreshModels(context);
    writeFileSync(store, JSON.stringify({ gateway: context.stored }));
  }
  res.end(JSON.stringify({ completed: true, changed: !skipped }));
});
try {
  mkdirSync(`${home}/.pi/agent`, { recursive: true });
  writeFileSync(store, JSON.stringify({ gateway: previous }));
  server.listen(Number(port), "127.0.0.1");
  await once(server, "listening");
  const run = () =>
    promisify(execFile)(refreshScript, { env: { ...process.env, HOME: home } });
  await assert.rejects(run(), /did not save a fresh gateway catalog/);
  skipped = false;
  const ids = ["auto/one", "other/one", "nested/group/two"];
  response = Response.json({
    data: [...ids, ids[0], " "].map((id) => ({ id })),
  });
  await run();
  assert.deepEqual(
    context.stored.models.map((m) => m.id),
    ids,
  );
} finally {
  server.close();
  rmSync(home, { recursive: true, force: true });
}
