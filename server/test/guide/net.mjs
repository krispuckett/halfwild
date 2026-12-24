// Stands in for the internet, and for Claude's own program. Loaded into every Node the pretend Mac
// starts, so a test never makes a real call. A key says how it goes: one with "bad" in it is refused.
import { appendFileSync, existsSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { registerHooks } from "node:module";
import { join } from "node:path";
const mac = process.env.FAKE_MAC;
if (process.argv[1]?.endsWith("/server.ts")) {
  // For the end of the test, which stops the servers that were started here and no others.
  const mark = join(mac, "servers", String(process.pid));
  writeFileSync(mark, "");
  process.on("exit", () => rmSync(mark, { force: true }));
}
const real = globalThis.fetch;
globalThis.fetch = async (url, options = {}) => {
  const at = new URL(String(url?.url ?? url));
  if (at.hostname === "127.0.0.1" && at.port !== "11434" && at.port !== "1234" && at.port !== "8080") return real(url, options);
  if (at.hostname === "127.0.0.1") throw Object.assign(new TypeError("fetch failed"), { cause: { code: "ECONNREFUSED" } });
  appendFileSync(join(mac, "calls"), `fetch ${at.origin}${at.pathname}\n`);
  if (existsSync(join(mac, "state/offline"))) { rmSync(join(mac, "state/offline")); throw Object.assign(new TypeError("fetch failed"), { cause: { code: "ENOTFOUND" } }); }
  if (at.hostname.endsWith(".ts.net")) {
    const { port } = JSON.parse(readFileSync(join(mac, "kit/server/config.json"), "utf8"));
    if (!existsSync(join(mac, "state/served"))) throw new TypeError("fetch failed");
    return real(`http://127.0.0.1:${port}${at.pathname}`, options);
  }
  const headers = new Headers(options.headers);
  const key = headers.get("x-api-key") ?? headers.get("x-goog-api-key") ?? headers.get("authorization") ?? "";
  if (/bad/.test(key)) return Response.json({ error: { type: "authentication_error", code: "invalid_api_key", message: "invalid key" } }, { status: 401 });
  return Response.json({ id: "model", data: [] });
};
const sdk = `
import { existsSync, rmSync } from "node:fs";
export async function* query({ options }) {
  yield { type: "system", subtype: "init", apiKeySource: "ANTHROPIC_API_KEY", session_id: "s1", tools: [], mcp_servers: [], permissionMode: options.permissionMode };
  if (existsSync(${JSON.stringify(join(mac, "state/no-credit"))})) {
    rmSync(${JSON.stringify(join(mac, "state/no-credit"))});
    yield { type: "assistant", error: "billing_error", message: { id: "m0", content: [{ type: "text", text: "Credit balance is too low" }] }, session_id: "s1" };
    yield { type: "result", subtype: "success", is_error: true, api_error_status: 400, result: "Your credit balance is too low", session_id: "s1" };
    return;
  }
  const text = "Hi Sam, I'm here.";
  yield { type: "assistant", message: { id: "m1", content: [{ type: "text", text }] }, session_id: "s1" };
  yield { type: "result", subtype: "success", is_error: false, result: text, session_id: "s1" };
}`;
registerHooks({
  resolve(name, context, next) {
    return name === "@anthropic-ai/claude-agent-sdk" ? { url: `data:text/javascript,${encodeURIComponent(sdk)}`, shortCircuit: true } : next(name, context);
  },
});
