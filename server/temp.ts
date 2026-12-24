// Temporary folders that don't stay behind. One goes when whoever made it lets go of it, or when
// its program ends. After a crash nobody is left to do that, so the next program that wants a
// folder by the same name takes the old one away. The number in a folder's name is its program's.

import { mkdtempSync, readdirSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

const mine = new Set<string>();
const swept = new Set<string>();
process.on("exit", () => { for (const folder of mine) letGo(folder); });

const isGone = (pid: number) => { try { process.kill(pid, 0); return false; } catch (err: any) { return err?.code === "ESRCH"; } };

/** Takes away what programs that are gone left under this name. */
export function sweep(name: string) {
  swept.add(name);
  let there: string[] = [];
  try { there = readdirSync(tmpdir()); } catch { /* none to see */ }
  for (const folder of there) {
    const pid = folder.startsWith(`${name}-`) && folder.slice(name.length).match(/^-(\d+)-\w{6}$/)?.[1];
    if (pid && isGone(Number(pid))) letGo(join(tmpdir(), folder));
  }
}

/**
 * A new empty folder, gone when this program ends. With `inUse`, another program may still need it
 * then, so it stays until `letGo`, or for the next one to take away.
 */
export function tempFolder(name: string, { inUse = false } = {}): string {
  if (!swept.has(name)) sweep(name);
  const folder = mkdtempSync(join(tmpdir(), `${name}-${process.pid}-`));
  if (!inUse) mine.add(folder);
  return folder;
}

/** Takes a folder away now. One that can't go is left for the next program to try. */
export function letGo(folder: string) {
  mine.delete(folder);
  try { rmSync(folder, { recursive: true, force: true, maxRetries: 5, retryDelay: 100 }); } catch { /* the next one tries again */ }
}
