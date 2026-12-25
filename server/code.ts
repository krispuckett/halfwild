// A short mark of the server's own code. The running server answers the one it started with to
// ./halfwild, which starts it again when the files here have moved on: after a git pull, or a change
// of the person's own. The app's code has one too, so an app that's built already is built again.

import { createHash } from "node:crypto";
import { readdirSync, readFileSync } from "node:fs";
import { join } from "node:path";
import { serverDir } from "./config.ts";

/** What the server never loads. */
const NOT_ITS = new Set(["node_modules", "test", "guide", "workspace", "logs", "tls"]);

/** What the app isn't built from: what Xcode and the tests make, the pushes setup writes, and its names, which are read one by one. */
const NOT_THE_APPS = new Set(["build", "DerivedData", "Agent.xcodeproj", "AgentTests", "scripts", "Brand.xcconfig"]);

export const codeMark = (folder = serverDir) => markOf(folder, NOT_ITS, /\.ts$|^package-lock\.json$/);
export const appMark = (folder = join(serverDir, "..", "app")) => markOf(folder, NOT_THE_APPS, /^[^.]/);

function markOf(folder: string, leftOut: Set<string>, counts: RegExp): string {
  const hash = createHash("sha256");
  const add = (at: string) => {
    for (const one of readdirSync(at, { withFileTypes: true }).sort((a, b) => (a.name < b.name ? -1 : 1))) {
      if (leftOut.has(one.name)) continue;
      if (one.isDirectory()) add(join(at, one.name));
      // Only real files: some editors leave a broken link beside one that's open.
      else if (one.isFile() && counts.test(one.name)) hash.update(one.name).update("\0").update(readFileSync(join(at, one.name)));
    }
  };
  add(folder);
  return hash.digest("hex").slice(0, 12);
}
