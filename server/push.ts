// Sends a test push to every phone that has paired, so you can check your Apple key works.
// Run: ./halfwild push "Hello from your agent"
// CONTRACT.md section: The reply push (it sends one, with your words).
import { DatabaseSync } from "node:sqlite";
import { nextStep, send, replyPayload } from "./apns.ts";
import { file, home, loadConfig } from "./config.ts";
import { mac } from "./mac.ts";

const config = loadConfig();
if (!config.apns) {
  console.log(`Push isn't set up yet. Add Apple's key with ${mac.command} setup --apns <path to the .p8 file> (SETUP.md, Notifications).`);
  process.exit(1);
}
const text = process.argv.slice(2).join(" ") || `Hello from ${config.name}.`;
const devices = new DatabaseSync(file("data.db")).prepare(`select token from devices`).all() as { token: string }[];
if (!devices.length) {
  console.log("No phone has registered for pushes yet. Open the app on your phone once, allow notifications, then try again.");
  process.exit(1);
}
for (const { token } of devices) {
  const result = await send(config.apns, home + "/", token, replyPayload(config.name, "messages", text));
  if (result.status === 200) { console.log(`Sent to ${token.slice(0, 8)}...`); continue; }
  console.log(`${result.status ? `Apple said ${result.status} ${result.reason ?? ""}` : "Apple couldn't be reached"} for ${token.slice(0, 8)}... ${nextStep(result, config.apns, mac.command)}`);
  process.exitCode = 1;
}
