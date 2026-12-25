// A short mark of the server's own code. The running server answers the one it started with to
// ./halfwild, which starts it again when the files here have moved on: after a git pull, or a change
// of the person's own.

import { createHash } from "node:crypto";
import { readdirSync, readFileSync } from "node:fs";
import { join } from "node:path";
import { serverDir } from "./config.ts";

/** What the server never loads. */
const NOT_ITS = new Set(["node_modules", "test", "guide", "workspace", "logs", "tls"]);

export function codeMark(folder = serverDir): string {
  const hash = createHash("sha256");
  const add = (at: string) => {
    for (const one of readdirSync(at, { withFileTypes: true }).sort((a, b) => (a.name < b.name ? -1 : 1))) {
      if (one.isDirectory()) { if (!NOT_ITS.has(one.name)) add(join(at, one.name)); }
      // Only real files: some editors leave a broken link beside one that's open.
      else if (one.isFile() && /\.ts$|^package-lock\.json$/.test(one.name)) hash.update(one.name).update("\0").update(readFileSync(join(at, one.name)));
    }
  };
  add(folder);
  return hash.digest("hex").slice(0, 12);
}
