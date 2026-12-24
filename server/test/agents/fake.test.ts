// The practice agent passes the same suite as a real one. It needs no fixtures: the words sent
// steer it, so this puts each case's trigger in front of the message.
import { suite, REPLY } from "./suite.ts";
import { fake } from "../../agents/fake.ts";
import { fileWords } from "../../agents/prompt.ts";
import { SessionLost, onStop, type Agent, type AgentEvent, type Turn } from "../../agents/agent.ts";

const TRIGGER: Record<string, string> = { crash: "fail:crash", quiet: "fail:empty" };

suite({
  name: "fake",
  codes: ["auth", "billing", "rate_limit", "busy", "model", "offline", "not_installed", "no_folder", "unsafe", "budget",
    "too_long", "too_many_steps", "cut_off", "refused", "bad_request", "unknown"],
  folder: "practice replies open nothing on this Mac",
  open(name) {
    const agent = fake({ id: "fake" });
    const asked: string[] = [];
    let times = 0;
    return {
      asked: () => asked,
      agent: {
        ...agent,
        async *run(turn: Turn): AsyncGenerator<AgentEvent> {
          times++;
          asked.push(JSON.stringify({ ...turn, files: fileWords(turn.message.files, agent.can), tools: undefined, signal: undefined, history: turn.session ? "in the session" : turn.history }));
          if (name === "lost" && turn.session) throw new SessionLost();
          const first = times === 1;
          const trigger = name.startsWith("error-") ? "fail:" + name.slice(6) : first ? TRIGGER[name] ?? "" : "";
          if (first && name === "stop") {
            yield { type: "text", text: "One, two" };
            await new Promise<void>((resolve) => onStop(turn.signal, resolve));
            return;
          }
          const steer = { tool: "remind me to buy bread", preamble: "search" }[name as string] ?? trigger;
          for await (const e of agent.run({ ...turn, message: { ...turn.message, text: steer || "hi" } })) {
            if (e.type === "text") break; // its own words don't matter here
            yield e;
          }
          yield { type: "say", text: name === "tool" ? "Added." : name === "quiet" ? "" : REPLY };
        },
      } as Agent,
    };
  },
});
