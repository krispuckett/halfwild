// A pretend Apple for the tests: it takes the pushes server.ts sends, and answers as it's told.
// server.ts always calls Apple's own address, so what `env` holds sends that one address here instead.
import { createServer } from "node:http2";
import { generateKeyPairSync } from "node:crypto";
import { writeFileSync } from "node:fs";
import { join } from "node:path";
import type { AddressInfo } from "node:net";

export type Push = { token: string; type: string; topic: string; collapse?: string; payload: any; at: number };
/** How Apple answers one push: its status, and the reason with one that isn't 200. `drop` hangs up without an answer. */
export type Answer = { status?: number; reason?: string; drop?: boolean; after?: number };

/** The settings a server in this folder needs to send pushes, with a key made for the test. */
export function appleKey(home: string) {
  const { privateKey } = generateKeyPairSync("ec", { namedCurve: "P-256" });
  writeFileSync(join(home, "AuthKey_TEST.p8"), privateKey.export({ type: "pkcs8", format: "pem" }));
  return { keyFile: "AuthKey_TEST.p8", keyId: "TEST", teamId: "TEAM", bundleId: "com.example.agent" };
}

/** Starts it. `answer` is asked about each push, with how many came before it. */
export async function pretendApple(answer: (n: number, push: Push) => Answer = () => ({})) {
  const pushes: Push[] = [];
  const server = createServer();
  server.on("stream", (stream, headers) => {
    let body = "";
    stream.on("error", () => {});
    stream.on("data", (c) => (body += c)).on("end", () => {
      const push: Push = { token: String(headers[":path"]).replace("/3/device/", ""), type: String(headers["apns-push-type"]),
        topic: String(headers["apns-topic"]), collapse: headers["apns-collapse-id"] as string | undefined, payload: JSON.parse(body), at: Date.now() };
      const { status = 200, reason, drop, after = 0 } = answer(pushes.push(push) - 1, push);
      setTimeout(() => {
        if (drop) return void stream.session?.destroy();
        stream.respond({ ":status": status });
        stream.end(reason ? JSON.stringify({ reason }) : "");
      }, after);
    });
  });
  await new Promise<void>((resolve) => server.listen(0, "127.0.0.1", resolve));
  const url = `http://127.0.0.1:${(server.address() as AddressInfo).port}`;
  const door = `import http2 from "node:http2"; import { syncBuiltinESMExports } from "node:module"; const real = http2.connect;
    http2.connect = (to, ...rest) => real(/^https:\\/\\/api\\.(sandbox\\.)?push\\.apple\\.com$/.test(to) ? "${url}" : to, ...rest); syncBuiltinESMExports();`;
  return {
    pushes,
    /** Goes into the server's environment. */
    env: { NODE_OPTIONS: `--import data:text/javascript,${encodeURIComponent(door)}` },
    close: () => new Promise<void>((resolve) => server.close(() => resolve())),
  };
}
