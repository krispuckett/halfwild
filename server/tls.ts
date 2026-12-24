// The local certificate for testing on the simulator: a small certificate authority that only
// this Mac and its simulators trust, and the server's certificate signed by it.
// CONTRACT.md section: How it works (every call is HTTPS).
//
// The authority lasts ten years, so the simulator trusts it once. The server's certificate lasts
// 825 days, the longest iOS accepts. Setup and doctor make new ones when fewer than 7 days are left.

import { existsSync, mkdirSync, readFileSync, writeFileSync, rmSync } from "node:fs";
import { X509Certificate } from "node:crypto";
import { execFileSync } from "node:child_process";
import { join } from "node:path";

export const RENEW_DAYS = 7;

/** Days until the certificate at `path` runs out (negative once it has), or null when there's none. */
export function daysLeft(path: string): number | null {
  if (!existsSync(path)) return null;
  try {
    const cert = new X509Certificate(readFileSync(path));
    return Math.floor((Date.parse(cert.validTo) - Date.now()) / 86_400_000);
  } catch {
    return null;
  }
}

export type CertResult = { madeAuthority: boolean; madeServer: boolean; authorityDays: number; serverDays: number };

/**
 * Makes whatever is missing or close to running out in `dir` (server/tls). A new authority
 * means the simulator has to trust it again: `madeAuthority` says so.
 */
export function ensureCert(dir: string): CertResult {
  mkdirSync(dir, { recursive: true });
  const run = (args: string[]) => execFileSync("openssl", args, { cwd: dir, stdio: "ignore" });
  const ca = join(dir, "ca.crt");
  const server = join(dir, "server.crt");

  const caDays = daysLeft(ca);
  const madeAuthority = caDays === null || caDays < RENEW_DAYS || !existsSync(join(dir, "ca.key"));
  if (madeAuthority) {
    run(["req", "-x509", "-newkey", "rsa:2048", "-nodes", "-keyout", "ca.key", "-out", "ca.crt", "-days", "3650",
      "-subj", "/CN=Local test", "-addext", "basicConstraints=critical,CA:TRUE", "-addext", "keyUsage=critical,keyCertSign,cRLSign"]);
  }

  const serverDays = daysLeft(server);
  const madeServer = madeAuthority || serverDays === null || serverDays < RENEW_DAYS || !existsSync(join(dir, "server.key"));
  if (madeServer) {
    run(["req", "-newkey", "rsa:2048", "-nodes", "-keyout", "server.key", "-out", "server.csr", "-subj", "/CN=localhost"]);
    writeFileSync(join(dir, "ext.cnf"), "subjectAltName=DNS:localhost,IP:127.0.0.1\nextendedKeyUsage=serverAuth\nbasicConstraints=CA:FALSE\n");
    run(["x509", "-req", "-in", "server.csr", "-CA", "ca.crt", "-CAkey", "ca.key", "-CAcreateserial", "-out", "server.crt", "-days", "825", "-extfile", "ext.cnf"]);
    rmSync(join(dir, "server.csr"), { force: true });
  }

  return { madeAuthority, madeServer, authorityDays: daysLeft(ca) ?? 0, serverDays: daysLeft(server) ?? 0 };
}

/** The line that makes the booted simulator trust the authority. */
export const trustLine = (dir: string) => `xcrun simctl keychain booted add-root-cert "${join(dir, "ca.crt")}"`;
