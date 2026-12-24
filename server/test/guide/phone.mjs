// A pretend iPhone: opens a pairing link the way the app does, and reads the stream to its end.
import { randomUUID } from "node:crypto";
import { readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
const link = new URL(process.argv[2]);
const { port } = JSON.parse(readFileSync(join(process.env.FAKE_MAC, "kit/server/config.json"), "utf8"));
const res = await fetch(`http://127.0.0.1:${port}/app/v1/connect`, {
  method: "POST", headers: { "content-type": "application/json", accept: "text/event-stream" },
  body: JSON.stringify({ code: link.searchParams.get("code"), clientId: randomUUID(), phone: { name: "Sam's iPhone", model: "iPhone18,2", system: "iOS 27.2" } }),
});
writeFileSync(join(process.env.FAKE_MAC, "heard"), await res.text());
