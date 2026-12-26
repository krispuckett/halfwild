// Checks your whole setup and says what to fix. Run: npm run doctor
// Add --live to also ask whoever answers whether the key works and the model is there (no reply is
// made, so it costs nothing).
// No CONTRACT.md section of its own: it calls GET health (Core, Health) the way the app does.
import { readFileSync, existsSync } from "node:fs";
import { execFileSync } from "node:child_process";
import { request } from "node:https";
import { request as httpRequest } from "node:http";
import { DatabaseSync } from "node:sqlite";
import { join } from "node:path";
import { agentSettings, file, home, isLocalHost, replyLimit } from "./config.ts";
import { daysLeft, ensureCert, trustLine, RENEW_DAYS } from "./tls.ts";
import { makeAgent, modelLine } from "./agents/index.ts";
import { failure } from "./agents/words.ts";
import { mac } from "./mac.ts";
import { keyFor } from "./guide/choices.ts";
import { savedKey } from "./guide/files.ts";
import { askPlan, planFix, planOf, signInWords, withPlan } from "./guide/plan.ts";

const live = process.argv.includes("--live");
let problems = 0;
const ok = (line: string) => console.log(`  ok    ${line}`);
const fix = (line: string, how: string) => { problems++; console.log(`  fix   ${line}\n        ${how}`); };
const note = (line: string) => console.log(`  note  ${line}`);
const run = (cmd: string, args: string[]) => { try { return execFileSync(cmd, args, { encoding: "utf8", stdio: ["ignore", "pipe", "ignore"] }).trim(); } catch { return ""; } };

console.log("\nTools");
ok(`Node ${process.versions.node}`); // node-check.cjs ran first and stopped anything older than 22.18
if (process.platform === "darwin") {
  const xcode = run("xcodebuild", ["-version"]).split("\n")[0];
  xcode ? ok(xcode) : fix("Xcode not found", "Install Xcode from the App Store and open it once.");
  run("which", ["xcodegen"]) || existsSync(join(home, "..", ".tools/xcodegen/bin/xcodegen")) ? ok("XcodeGen") : fix("XcodeGen not found", "./halfwild setup gets it.");
} else note("The app builds only on a Mac, so Xcode isn't checked here.");

console.log("\nYour agent");
const configFile = file("config.json");
if (!existsSync(configFile)) {
  fix("No config.json yet", "cd server && npm run setup");
  console.log(`\n${problems} thing${problems === 1 ? "" : "s"} to fix.\n`);
  process.exit(1);
}
const config = JSON.parse(readFileSync(configFile, "utf8"));
ok(`${config.name}, reached at ${config.host}`);
existsSync(file("persona.md")) ? ok("persona.md") : fix("No persona.md", "npm run setup writes one.");

const { limit, wrong } = replyLimit(config.dailyReplies);
if (wrong) fix(`"dailyReplies" in config.json isn't a whole number, so the limit is ${limit} replies a day`, 'Set it to one, like "dailyReplies": 50');
const agent = makeAgent(agentSettings(config));
const { model } = agent;
const fake = agent.id === "fake";
const needs = keyFor(agentSettings(config));
if (fake) {
  note(modelLine(agent));
  note(`It's on because of ${process.env.HALFWILD_MODEL ? "HALFWILD_MODEL=fake" : "server/config.json"}. Every reply is scripted, and no key is needed.`);
} else {
  ok(modelLine(agent));
  if (needs) {
    const saved = savedKey(needs.env);
    const key = process.env[needs.env]?.trim() || saved;
    const from = saved && key === saved ? "server/.env" : `your shell (${needs.env})`;
    if (!key) fix(`No ${needs.provider} API key`, "Run npm run setup -- --key and paste it (it doesn't show as you paste).");
    else if (!needs.looks.test(key) || key.length < 20) fix(`The API key in ${from} doesn't look like one from ${needs.provider}`, `Make one at ${needs.page.replace("https://", "")}, then paste it with npm run setup -- --key`);
    else ok(`API key from ${from}, ending ${key.slice(-4)}`);
  }
}

if (withPlan(agentSettings(config))) {
  // Free: no reply is made.
  // Its program may have things to say while it's asked. They don't belong on this page.
  const say = console.log;
  console.log = () => {};
  const answer = await askPlan(agentSettings(config)).finally(() => { console.log = say; });
  if (!answer.ok) fix(...planFix(answer, agentSettings(config)));
  else {
    ok(`${planOf(agentSettings(config)).program} is signed in with your plan`);
    if (answer.signInEnds) note(signInWords(answer.signInEnds));
  }
} else if (live && !fake) {
  const answer = await agent.check(AbortSignal.timeout(20_000));
  if (answer.ok) ok(`${agent.label} can answer`);
  else fix(failure(answer.code, { agent, name: config.name, mac }, answer.variant).message, "Then run this again.");
} else if (!live && !fake) {
  note(`To check ${agent.label} for real (free, no reply made): npm run doctor -- --live`);
}

console.log("\nThe app");
const brandFile = join(home, "..", "app", "Brand.xcconfig");
const brandText = existsSync(brandFile) ? readFileSync(brandFile, "utf8") : "";
const brand = (key: string) => brandText.match(new RegExp(`^${key}[ \\t]*=[ \\t]*(.*)$`, "m"))?.[1].trim() ?? "";
if (!brandText) fix("app/Brand.xcconfig is missing", "It should be in the app folder; download Halfwild again if it's gone.");
else {
  brand("BRAND_NAME") === config.name ? ok(`Named ${config.name} in Brand.xcconfig too`)
    : fix(`The app is called ${brand("BRAND_NAME")}, the server ${config.name}`, "Run ./halfwild setup again (npm run setup on a server without the app).");
  brand("BRAND_URL_SCHEME") === config.scheme ? ok(`Pairing link opens ${config.scheme}://`)
    : fix(`The app opens ${brand("BRAND_URL_SCHEME")}:// links, the QR code makes ${config.scheme}://`, "Run ./halfwild setup again (npm run setup on a server without the app).");
  brand("BRAND_BUNDLE_PREFIX") === "com.example" ? note("Bundle prefix is still com.example: fine for the simulator, ./halfwild phone picks one for your phone.")
    : ok(`Bundle prefix ${brand("BRAND_BUNDLE_PREFIX")}`);
  brand("BRAND_TEAM") ? ok(`Team ${brand("BRAND_TEAM")}`) : note("No Team ID yet: fine for the simulator, ./halfwild phone finds it.");
}

const local = isLocalHost(config.host);
if (local) {
  console.log("\nThe local certificate");
  const tls = file("tls");
  const server = daysLeft(join(tls, "server.crt"));
  const authority = daysLeft(join(tls, "ca.crt"));
  if (server !== null && authority !== null && server >= RENEW_DAYS && authority >= RENEW_DAYS) {
    ok(`Good for ${server} more days`);
  } else {
    const made = ensureCert(tls);
    const why = server === null ? "There was none" : server < 0 ? "It had run out" : `It had ${server} days left`;
    if (made.madeAuthority) fix(`${why}, so doctor made a new one, good for ${made.serverDays} days`, `Trust it on the booted simulator, then restart the server:\n        ${trustLine(tls)}`);
    else fix(`${why}, so doctor made a new one, good for ${made.serverDays} days`, "Restart the server so it uses it: npm start");
  }
}

console.log("\nReaching it");
const health = await new Promise<string>((resolve) => {
  const url = local ? `http://127.0.0.1:${config.port}/app/v1/health` : `https://${config.host}/app/v1/health`;
  const options = { headers: { authorization: `Bearer ${config.macToken ?? config.token}` }, timeout: 8000 };
  const req = (local ? httpRequest : request)(url, options, (res) => {
    let body = ""; res.on("data", (c) => body += c); res.on("end", () => resolve(`${res.statusCode} ${body}`));
  });
  req.on("timeout", () => { req.destroy(); resolve("timeout"); });
  req.on("error", (err: any) => resolve(`error ${err.code || err.message}`));
  req.end();
});
if (health.startsWith("200")) {
  ok(local ? "The server answers on this computer" : `The server answers at ${config.host}`);
  try {
    const running = JSON.parse(health.slice(4));
    const mine = config.agent && ["claude", "codex"].includes(config.agent.id) ? config.agent : undefined;
    const pays = mine && (withPlan(mine) ? mine.auth : "key");
    if (pays && model !== "fake" && (running.agent?.auth ?? "key") !== pays) fix(`The running server doesn't use your ${withPlan(mine) ? planOf(mine).plan : "API key"}, and config.json says it should`, "Restart it: it started before that changed.");
    // Codex and Antigravity name the model they chose only once they've answered.
    else if (running.model !== model && (agentSettings(config).model || !["codex", "antigravity"].includes(agentSettings(config).id))) note(`The running server uses ${running.model}; restart it to use ${model}.`);
    else note(`The running server: ${running.model}`);
  } catch { /* an older server's answer */ }
}
else if (health.startsWith("404")) fix("The server answered, but not to this token", "Restart it with npm start; config.json may have changed while it ran.");
else if (health.includes("ECONNREFUSED")) fix("Nothing is listening", "Start your agent: cd server && npm start");
else if (/CERT|SELF_SIGNED|UNABLE_TO_VERIFY/.test(health)) fix(`The server's certificate wasn't accepted (${health.slice(6, 60)})`, "Restart the server so it uses the certificate doctor checked: npm start");
else fix(`Couldn't reach it (${health.slice(0, 80)})`, local ? "Start it with npm start." : "Run ./halfwild on your Mac, or check that what leads to this address is running (SETUP.md, An address of your own).");
if (local) note("Set up for the simulator. For your phone: ./halfwild --iphone yes, or an address of your own (SETUP.md).");

console.log("\nPush");
if (!config.apns) note("Not set up (optional: SETUP.md, Notifications).");
else {
  existsSync(file(config.apns.keyFile)) ? ok(`Key ${config.apns.keyFile}`) : fix(`${config.apns.keyFile} isn't in server/`, "Download your .p8 key from developer.apple.com, then: ./halfwild setup --apns <path to the .p8 file>");
  const wanted = `${brand("BRAND_BUNDLE_PREFIX")}.agent`;
  config.apns.bundleId === wanted ? ok(`Pushes go to ${wanted}`) : fix(`apns.bundleId is ${config.apns.bundleId}, the app is ${wanted}`, `./halfwild setup --apns server/${config.apns.keyFile} --bundle-id ${wanted}`);
  const devices = existsSync(file("data.db")) ? (new DatabaseSync(file("data.db")).prepare("select count(*) as n from devices").get() as any).n : 0;
  devices ? ok(`${devices} phone${devices === 1 ? "" : "s"} registered`) : note("No phone has registered yet. Open the app on your phone and allow notifications.");
}

console.log(problems ? `\n${problems} thing${problems === 1 ? "" : "s"} to fix.\n` : "\nAll good.\n");
process.exit(problems ? 1 : 0);
