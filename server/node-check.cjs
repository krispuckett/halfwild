// Runs before every npm script, in plain JavaScript any Node can read, so an older Node gets a
// clear sentence instead of a crash on the first line of TypeScript.
// The server needs Node 22.18 or newer (23.6 or newer on Node 23): it runs .ts files directly.
// No CONTRACT.md section of its own.
var parts = process.versions.node.split(".").map(Number);
var major = parts[0], minor = parts[1];
var fine = major >= 24 || (major === 23 && minor >= 6) || (major === 22 && minor >= 18);
if (!fine) {
  console.error("\nThis needs Node 22.18 or newer, and this computer has Node " + process.versions.node + ".");
  console.error("Install Node 22.18 or newer: the LTS installer from nodejs.org.\n");
  process.exit(1);
}
