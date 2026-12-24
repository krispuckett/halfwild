// Halfwild's own tools over MCP (Streamable HTTP), for agents that run as their own program.
//
// It listens on a port of its own, on this Mac only. The tunnel points at the phone's port and
// never at this one. Each thread has a token, and a call reaches the tools of the turn running in
// that thread now, so a card lands under the right reply. Between turns there's nothing to call.
// The token lasts as long as the agent's session. A turn that failed or was stopped ends both, so
// a program still working on it can't reach the next turn's tools.

import { createServer, type IncomingMessage, type Server, type ServerResponse } from "node:http";
import { randomBytes, timingSafeEqual } from "node:crypto";
import type { AddressInfo } from "node:net";
import { z } from "zod";
import type { AgentTool } from "./agent.ts";
import { logError } from "../log.ts";

/** The name every program knows these tools by. */
export const TOOL_SERVER = "halfwild";

const VERSIONS = ["2025-11-25", "2025-06-18", "2025-03-26"];
const LIMIT = 1024 * 1024;
type Rpc = { jsonrpc?: string; id?: string | number | null; method?: string; params?: any };

/** A tool's input as JSON Schema, the way MCP and the model APIs take it. */
export const inputSchema = (tool: AgentTool) => z.toJSONSchema(z.object(tool.shape));

/** Runs one of the tools with arguments as they came, and answers in words whatever happens. */
export function runTool(tools: AgentTool[], name: string, given: unknown): { text: string; failed: boolean } {
  const tool = tools.find((t) => t.name === name);
  if (!tool) return { text: "That tool isn't available right now.", failed: true };
  const args = z.object(tool.shape).safeParse(given ?? {});
  if (!args.success) return { text: z.prettifyError(args.error), failed: true };
  try { return { text: tool.run(args.data), failed: false }; } catch (err) {
    logError(`The tool ${name} failed:`, err);
    return { text: "That didn't work.", failed: true };
  }
}

export class ToolServer {
  private tokens = new Map<string, string>(); // threadId -> the one that works now
  private live = new Map<string, AgentTool[]>(); // threadId -> the tools of the turn running there now
  private server?: Server;
  url = "";

  /**
   * What a turn hands its agent: where the tools are, and the thread's token. The token stays the
   * same while a session goes on, since Codex ignores new settings for a thread it has loaded.
   * `fresh` makes a new one, and the one before stops working.
   */
  address(threadId: string, fresh = false): { url: string; token: string } {
    if (fresh || !this.tokens.has(threadId)) {
      this.tokens.set(threadId, `halfwild_${Buffer.from(threadId).toString("base64url")}.${randomBytes(32).toString("base64url")}`);
    }
    return { url: this.url, token: this.tokens.get(threadId)! };
  }

  /** These are the thread's tools until the answer is called. */
  open(threadId: string, tools: AgentTool[]): () => void {
    this.live.set(threadId, tools);
    return () => { if (this.live.get(threadId) === tools) this.live.delete(threadId); };
  }

  private thread(header: string | undefined): string | undefined {
    const given = header?.match(/^Bearer (.+)$/i)?.[1] ?? "";
    const id = Buffer.from(given.replace(/^halfwild_/, "").split(".")[0], "base64url").toString();
    const a = Buffer.from(given), b = Buffer.from(this.tokens.get(id) ?? "");
    return b.length && a.length === b.length && timingSafeEqual(a, b) ? id : undefined;
  }

  private answer(threadId: string, m: Rpc): object | undefined {
    if (m?.id === undefined || m.id === null) return undefined; // a notification
    const ok = (result: object) => ({ jsonrpc: "2.0", id: m.id, result });
    const tools = this.live.get(threadId) ?? [];
    switch (m.method) {
      case "initialize":
        return ok({
          protocolVersion: VERSIONS.includes(m.params?.protocolVersion) ? m.params.protocolVersion : VERSIONS[0],
          capabilities: { tools: {} }, serverInfo: { name: TOOL_SERVER, version: "1.0.0" },
        });
      case "ping": return ok({});
      case "tools/list":
        return ok({ tools: tools.map((t) => ({
          name: t.name, description: t.description, inputSchema: inputSchema(t),
          annotations: { readOnlyHint: t.name.endsWith("_list"), destructiveHint: false, openWorldHint: false },
          _meta: { "antigravity/alwaysLoad": true },
        })) });
      case "tools/call": {
        const { text, failed } = runTool(tools, String(m.params?.name), m.params?.arguments);
        return ok({ content: [{ type: "text", text }], isError: failed });
      }
      default: return { jsonrpc: "2.0", id: m.id, error: { code: -32601, message: "Method not found" } };
    }
  }

  /** One HTTP call, answered without a socket so it can be tested on its own. */
  handle(method: string, headers: IncomingMessage["headers"], body: string): { status: number; body?: string } {
    // A web page open on this Mac can reach a local port. It can't leave these two headers right.
    if (!/^127\.0\.0\.1(:\d+)?$/.test(headers.host ?? "") || headers.origin) return { status: 403 };
    const thread = this.thread(headers.authorization);
    if (thread === undefined) return { status: 401 };
    if (method !== "POST") return { status: 405 };
    let sent: Rpc | Rpc[];
    try { sent = JSON.parse(body); } catch { return { status: 400 }; }
    const answers = (Array.isArray(sent) ? sent : [sent]).map((m) => this.answer(thread, m)).filter(Boolean);
    if (!answers.length) return { status: 202 };
    return { status: 200, body: JSON.stringify(Array.isArray(sent) ? answers : answers[0]) };
  }

  /** Starts listening on a free port and sets `url`. */
  async listen(): Promise<this> {
    this.server = createServer((req: IncomingMessage, res: ServerResponse) => {
      const chunks: Buffer[] = [];
      let size = 0;
      req.on("data", (c: Buffer) => { size += c.length; if (size > LIMIT) req.destroy(); else chunks.push(c); });
      req.on("error", () => {});
      req.on("end", () => {
        const answer = this.handle(req.method ?? "", req.headers, Buffer.concat(chunks).toString("utf8"));
        res.writeHead(answer.status, { "content-type": "application/json" });
        res.end(answer.body);
      });
    });
    await new Promise<void>((resolve, reject) => this.server!.once("error", reject).listen(0, "127.0.0.1", resolve));
    this.url = `http://127.0.0.1:${(this.server.address() as AddressInfo).port}/mcp`;
    return this;
  }

  close() { this.server?.close(); this.server?.closeAllConnections(); }
}
