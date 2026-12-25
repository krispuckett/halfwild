// What setup and the guide write: config.json, .env, persona.md and the app's Brand.xcconfig.
// Only what's asked for changes. The rest of each file stays as the person left it.

import { chmodSync, copyFileSync, existsSync, readdirSync, readFileSync, renameSync, writeFileSync } from "node:fs";
import { randomBytes } from "node:crypto";
import { join } from "node:path";
import { file, home, type Config } from "../config.ts";
import { hide } from "../log.ts";

/** Written whole, then moved into place, so a window closed halfway leaves the old one. */
function put(path: string, text: string, mode = 0o600) {
  const part = `${path}.${randomBytes(4).toString("hex")}.part`;
  writeFileSync(part, text, { mode });
  renameSync(part, path);
}

// MARK: config.json

export const hasConfig = () => existsSync(file("config.json"));

export function writeConfig(config: Config) {
  put(file("config.json"), JSON.stringify(config, null, 2) + "\n");
  hide(config.macToken);
}

/** The link scheme for a name: its plain letters. "René" is "rene". */
export const schemeFor = (name: string) => name.normalize("NFD").toLowerCase().replace(/[^a-z]/g, "") || "agent";

// MARK: .env

const line = (name: string) => new RegExp(`^${name}=(.*)$`, "m");

/** A value saved in server/.env, or nothing. */
export function savedKey(name: string): string | undefined {
  if (!existsSync(file(".env"))) return undefined;
  return readFileSync(file(".env"), "utf8").match(line(name))?.[1].trim().replace(/^["']|["']$/g, "") || undefined;
}

/** Puts a value in server/.env, keeping the other lines there, readable by this account alone. */
export function saveKey(name: string, value: string) {
  hide(value);
  const others = existsSync(file(".env"))
    ? readFileSync(file(".env"), "utf8").split("\n").filter((l) => l.trim() && !l.startsWith(`${name}=`))
    : [];
  put(file(".env"), [`${name}=${value}`, ...others].join("\n") + "\n");
  chmodSync(file(".env"), 0o600);
}

/** What came with a paste that no key holds: spaces, line ends, a terminal's paste marks. */
export const cleanKey = (text: string) => text.replace(/\x1b\[20[01]~/g, "").replace(/[^\x21-\x7e]/g, "");

// MARK: persona.md

/** `you` is empty when nobody has said who they are, and the words still read. */
export function personaText(name: string, you: string, about: string): string {
  const who = you ? `${you}'s` : "the person's";
  return `# ${name}

You are ${name}, ${you ? who : "a"} personal agent. You live on ${who} own computer and talk with them through their phone.
${about ? `\nWhat ${you || "the person"} told you about themselves: ${about}\n` : ""}
- Warm, plain and brief. Two or three short paragraphs at most.
- Say what you think. Ask one question when you need to, never a list of them.
`;
}

/**
 * Writes persona.md from these answers. One that's there already, with different words, is copied
 * to persona.md.bak first (persona.md.bak2, .bak3 when that's taken). Answers that copy's name.
 */
export function writePersona(name: string, you: string, about: string): string | undefined {
  const persona = file("persona.md");
  const text = personaText(name, you, about);
  let saved: string | undefined;
  if (existsSync(persona) && readFileSync(persona, "utf8") !== text) {
    let n = 1;
    const backup = () => `persona.md.bak${n === 1 ? "" : n}`;
    while (existsSync(file(backup()))) n++;
    copyFileSync(persona, file(backup()));
    saved = backup();
  }
  writeFileSync(persona, text, { mode: 0o600 });
  return saved;
}

/**
 * The person's own name, and their line about themselves, where setup wrote them in persona.md. The rest
 * stays as they have it. Answers which of the two found its place.
 */
export function introduceIn(you: string | undefined, about: string | undefined): { you: boolean; about: boolean } {
  const before = readFileSync(file("persona.md"), "utf8");
  const whose = /^(You are .+?), (?:(.+?)'s|a) personal agent\b/m;
  let text = before;
  if (you) {
    text = text.replace(whose, (_, agent) => `${agent}, ${you}'s personal agent`)
      .replace(/^(You are .*\bYou live on ).+?( own computer\b)/m, (_, live, computer) => `${live}${you}'s${computer}`)
      .replace(/^What .+? told you about themselves:/m, () => `What ${you} told you about themselves:`);
  }
  if (about) {
    const said = /^(What .+? told you about themselves:).*$/m;
    text = said.test(text) ? text.replace(said, (_, who) => `${who} ${about}`)
      : text.replace(/^You are .*$/m, (line) => `${line}\n\nWhat ${line.match(whose)?.[2] ?? "the person"} told you about themselves: ${about}`);
  }
  if (text !== before) writeFileSync(file("persona.md"), text);
  return { you: Boolean(you && text.includes(`, ${you}'s personal agent`)), about: Boolean(about && text.includes(`told you about themselves: ${about}`)) };
}

/** A new name in persona.md, in the two spots setup writes it: the title and "You are <name>". */
export function renamePersona(from: string, to: string): boolean {
  const persona = file("persona.md");
  if (!existsSync(persona)) return false;
  const before = readFileSync(persona, "utf8");
  const old = from.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
  const after = before
    .replace(new RegExp(`^# ${old}[ \t]*$`, "m"), () => `# ${to}`)
    .replace(new RegExp(`\\bYou are ${old}(?!\\w)`, "g"), () => `You are ${to}`);
  if (after === before) return false;
  writeFileSync(persona, after);
  return true;
}

// MARK: The app's Brand.xcconfig

const brandFile = join(home, "..", "app", "Brand.xcconfig");
export const hasBrand = () => existsSync(brandFile);

/** A value from app/Brand.xcconfig, or "". */
export const brand = (key: string): string =>
  (hasBrand() ? readFileSync(brandFile, "utf8") : "").match(new RegExp(`^${key}[ \\t]*=[ \\t]*(.*)$`, "m"))?.[1].trim() ?? "";

/** Sets values in app/Brand.xcconfig. False when they were all there already. */
export function setBrand(values: Record<string, string>): boolean {
  if (!hasBrand()) return false;
  const before = readFileSync(brandFile, "utf8");
  let after = before;
  for (const [key, value] of Object.entries(values)) after = after.replace(new RegExp(`^${key}[ \\t]*=.*$`, "m"), () => `${key} = ${value}`);
  if (after === before) return false;
  const old = brand("BRAND_NAME");
  writeFileSync(brandFile, after);
  if (values.BRAND_NAME && values.BRAND_NAME !== old) renamePushes(old, values.BRAND_NAME);
  return true;
}

/** The sample pushes in app/scripts are titled with the agent's name, as its real ones are. */
function renamePushes(from: string, to: string) {
  const folder = join(home, "..", "app", "scripts");
  if (!existsSync(folder)) return;
  for (const name of readdirSync(folder).filter((n) => n.endsWith(".apns"))) {
    const path = join(folder, name), text = readFileSync(path, "utf8");
    writeFileSync(path, text.replace(`"title": ${JSON.stringify(from)}`, () => `"title": ${JSON.stringify(to)}`));
  }
}

/** The most letters in a name. */
export const LONGEST_NAME = 30;
/** A name that can go in a file, a link and on a Home Screen: no line ends, quotes or slashes. */
export const cleanName = (name: string) => name.replace(/[\u0000-\u001f\u007f"\\/$;{}<>]+/g, " ").replace(/\s+/g, " ").trim();
