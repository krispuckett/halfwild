// A made-up agent that runs as its own program, the way codex and agy do. It's here to show the
// shape of one, and so the suite and the stand-in program are tested before either is written.
//
// Its program speaks JSON-RPC over stdio:
//   open {session?, rules, tools: {url, token},  answers {session}, or refuses with "no such session"
//         may, never}                              what it may do in its folder, and what it never opens
//   ask {text, pictures}                         answers {} when the reply is finished
//   stop                                         the ask ends early
//   and it says: words {text}, whole {text}, again {}, using {name}
import { AgentError, SessionLost, onStop, type Agent, type AgentEvent, type Code } from "../../agents/agent.ts";
import { childEnv } from "../../agents/env.ts";
import { NEVER_READ, halfwildFolders } from "../../agents/folder.ts";
import { fileWords, photoWords, promptText } from "../../agents/prompt.ts";
import { Events, Program, RpcError } from "../../agents/rpc.ts";
import { steps } from "../../agents/words.ts";
import type { Access } from "../../config.ts";

const CODES: Record<string, Code> = { bad_key: "auth", no_credit: "billing", too_fast: "rate_limit" };

export function example(command: string, { folder, access = "look" }: { folder?: string; access?: Access } = {}): Agent {
  const can = { images: true, pdfs: false, web: true, tools: true };
  let program: Program | undefined;
  let hear: (method: string, params: any) => void = () => {};

  // One program for every turn, started again if it went away. Only the newest turn is heard, to
  // keep this short: a real one runs a turn in each thread side by side.
  const running = (cwd = process.cwd()) => {
    if (program?.running) return program;
    return (program = new Program({
      name: "example", command, args: ["serve"], cwd, env: childEnv({ EXAMPLE_KEY: "one-key", EXAMPLE_COMMANDS_GET_NO_KEY: "1" }),
      onNotice: (method, params) => hear(method, params),
    }));
  };

  return {
    id: "codex", label: "Example", model: "example-1", billing: "free, it's made up", who: { provider: "Example" }, can, ...(folder ? { folder, access } : {}),
    async check(_signal, where) { await running(where).ask("hello", {}, 5000); return { ok: true }; },
    async *run(turn) {
      const p = running(turn.folder);
      const session = await p.ask("open", { session: turn.session, rules: turn.instructions, tools: turn.toolServer,
        may: access === "full" ? ["read", "write", "run"] : ["read"], never: [...NEVER_READ, ...halfwildFolders()] }).catch((err) => {
        throw err instanceof RpcError && turn.session ? new SessionLost() : err;
      });
      yield { type: "session", id: session.session };

      const events = new Events<AgentEvent>();
      hear = (method, params) => {
        if (method === "words") events.add({ type: "text", text: params.text });
        if (method === "whole") events.add({ type: "say", text: params.text });
        if (method === "again") events.add({ type: "restart" });
        if (method === "using") {
          const own = turn.tools.find((t) => t.name === params.name);
          events.add(own ? steps.halfwild(own) : params.name === "search" ? steps.search() : steps.working());
        }
      };
      const extra = [...turn.message.images.map((_, i) => photoWords(turn, i)), ...fileWords(turn.message.files, can)];
      const asked = p.ask("ask", { text: promptText(turn, { resuming: Boolean(turn.session), extra }), pictures: turn.message.images.map((i) => i.path) });
      asked.then(() => events.end(), (err) => events.end(err instanceof RpcError ? new AgentError(CODES[(err.data as any)?.why] ?? "unknown", err.message) : err));
      const over = onStop(turn.signal, () => { p.tell("stop"); void p.endUnless(asked); });
      try { yield* events; } finally { over(); }
    },
    close: () => program?.end(),
  };
}
