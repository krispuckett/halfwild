// Shows the QR code that pairs your phone with your agent. Scan it with the iPhone Camera.
// Also saves it as pair-qr.png, and prints the link for the Paste button.
// CONTRACT.md sections: How it works, Pairing, and Connect (POST connect/code).
//
// The running server makes the code, good for 10 minutes and one phone.
//   --link   only the link, for ./halfwild to open on the simulator
// With nobody at this window (a coding agent, a script), the code opens as a picture on the Mac and
// the link isn't printed, so it doesn't end up in a chat.
import QRCode from "qrcode";
import { execFileSync } from "node:child_process";
import { chmodSync } from "node:fs";
import { file, isLocalHost, loadConfig, pairingHost } from "./config.ts";
import { fromHere } from "./mac.ts";

const config = loadConfig();
const answer = await fetch(`http://127.0.0.1:${config.port}/app/v1/connect/code`, {
  method: "POST", headers: { authorization: `Bearer ${config.macToken ?? ""}`, "content-type": "application/json" }, body: "{}",
  signal: AbortSignal.timeout(10_000),
}).catch(() => undefined);
if (!answer?.ok) {
  console.error(fromHere(answer
    ? `Something answers on port ${config.port}, and it doesn't know this Mac. Restart your agent's server, then ./halfwild pair.`
    : `${config.name}'s server isn't running, and it makes the code. Start it with ./halfwild server in another tab, then ./halfwild pair.`));
  process.exit(1);
}
const { code } = (await answer.json()) as { code: string };
const host = pairingHost(config);
const link = `${config.scheme ?? "halfwild"}://pair?host=${host}&code=${code}`;
if (process.argv.includes("--link")) {
  console.log(link);
  process.exit(0);
}

// An address only this Mac knows: the simulator can use the code, an iPhone can't.
const local = isLocalHost(config.host) || /^[^:/]+\.local(:|$)/i.test(host);
if (local) {
  console.log(`\nThis code works only on the simulator on this Mac: your iPhone can't reach ${host}.`);
  console.log(fromHere("For your iPhone, run ./halfwild --iphone yes. It makes an address your phone can reach."));
}

await QRCode.toFile(file("pair-qr.png"), link, { width: 600, margin: 2 });
chmodSync(file("pair-qr.png"), 0o600);
if (!process.stdout.isTTY) {
  try { execFileSync("open", [file("pair-qr.png")], { stdio: "ignore" }); } catch { /* no screen here; the picture is still saved */ }
  console.log(local
    ? fromHere(`On the simulator, ./halfwild pair --sim opens the link that pairs it with ${config.name}.`)
    : `The code that pairs an iPhone with ${config.name} is open on this Mac's screen, and saved as server/pair-qr.png. Point the iPhone's camera at it, then tap the banner.`);
  console.log(fromHere("It works once, for the next 10 minutes. Run ./halfwild pair again for a new one."));
  process.exit(0);
}

console.log(local ? `\nThe code that pairs the simulator with ${config.name}:\n` : `\nScan this with your iPhone's Camera to pair with ${config.name}:\n`);
console.log(await QRCode.toString(link, { type: "terminal", small: true }));
console.log(fromHere("It works once, for the next 10 minutes. Run ./halfwild pair again for a new one."));
console.log(fromHere("Saved as pair-qr.png. On the simulator, ./halfwild pair --sim opens a link like this, or copy it and tap Paste in the app:\n"));
console.log(link + "\n");
