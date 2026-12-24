// The made-up program agent passes the suite, through a real child process and the real tool endpoint.
import { suite } from "./suite.ts";
import { example } from "./example.ts";
import { fixturePath, standIn } from "./play.ts";

suite({
  name: "example",
  codes: ["auth", "billing", "rate_limit"],
  folder: {
    onlyFull: ['"write"', '"run"'],
    key: "one-key",
    keepsKey: ["EXAMPLE_COMMANDS_GET_NO_KEY"],
    open(folder, access) {
      const program = standIn(fixturePath("example", "append"));
      return { agent: example(program.command, { folder, access }), asked: () => program.turns("ask"), given: program.given };
    },
  },
  open(name) {
    const program = standIn(fixturePath("example", name));
    return { agent: example(program.command), asked: () => program.turns("ask") };
  },
});
