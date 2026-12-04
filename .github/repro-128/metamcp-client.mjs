// Mirrors how MetaMCP spawns stdio servers (apps/backend/src/lib/stdio-transport/process-managed-transport.ts)
import spawn from "cross-spawn";

const variant = process.argv[2];
const defaultEnvVars = process.platform === "win32"
  ? ["APPDATA", "HOMEDRIVE", "HOMEPATH", "LOCALAPPDATA", "PATH", "PROCESSOR_ARCHITECTURE",
     "SYSTEMDRIVE", "SYSTEMROOT", "TEMP", "USERNAME", "USERPROFILE", "PROGRAMFILES"]
  : ["HOME", "LOGNAME", "PATH", "SHELL", "TERM", "USER"];
const detached = process.env.REPRO_DETACHED !== "false";
const minimalEnv = process.env.REPRO_ENV !== "full";
let env = {};
if (minimalEnv) {
  for (const k of defaultEnvVars) if (process.env[k] !== undefined) env[k] = process.env[k];
  // setup-r installs packages to a custom library; a MetaMCP user would add this in the server's env
  for (const k of ["R_LIBS_USER", "R_LIBS_SITE", "R_LIBS"]) if (process.env[k] !== undefined) env[k] = process.env[k];
} else {
  env = { ...process.env };
}
const traceFile = `${process.env.RUNNER_TEMP ?? "."}/trace-${variant}-${detached}-${minimalEnv}.txt`;
const serverLog = `${process.env.RUNNER_TEMP ?? "."}/serverlog-${variant}-${detached}-${minimalEnv}.txt`;
env.REPRO_TRACE = traceFile;
env.MCPTOOLS_SERVER_LOG = serverLog;

const child = spawn("Rscript", [".github/repro-128/server.R", variant], {
  env,
  stdio: ["pipe", "pipe", "pipe"],
  shell: false,
  windowsHide: false,
  detached,
});
child.on("exit", (code, signal) => console.log(`child exited: code ${code}, signal ${signal}`));
child.on("error", (e) => console.log(`child error: ${e}`));
child.unref();
let stderr = "";
child.stderr.on("data", (c) => { stderr += c.toString(); });

let buf = "";
const pending = new Map();
child.stdout.on("data", (chunk) => {
  buf += chunk.toString();
  let i;
  while ((i = buf.indexOf("\n")) !== -1) {
    const line = buf.slice(0, i).replace(/\r$/, "");
    buf = buf.slice(i + 1);
    if (!line.trim()) continue;
    const msg = JSON.parse(line);
    pending.get(msg.id)?.(line);
  }
});

let failures = 0;
async function send(id, method, params = {}) {
  const t0 = Date.now();
  const label = `${method} ${params.name ?? ""}`.padEnd(32);
  const reply = new Promise((resolve) => pending.set(id, resolve));
  const timeout = new Promise((resolve) => setTimeout(() => resolve(null), 20000));
  child.stdin.write(JSON.stringify({ jsonrpc: "2.0", id, method, params }) + "\n");
  const line = await Promise.race([reply, timeout]);
  if (line === null) {
    failures++;
    console.log(`${label} TIMED OUT`);
  } else {
    console.log(`${label} OK ${((Date.now() - t0) / 1000).toFixed(2)}s ${String(line.length).padStart(6)} chars | ${line.slice(0, 100)}`);
  }
}

console.log(`==== metamcp-style client, variant: ${variant}, platform: ${process.platform}, detached: ${detached}, minimal env: ${minimalEnv}`);
await send(1, "initialize", { protocolVersion: "2025-06-18", capabilities: {}, clientInfo: { name: "t", version: "1" } });
child.stdin.write(JSON.stringify({ jsonrpc: "2.0", method: "notifications/initialized" }) + "\n");
await send(2, "tools/list");
if (variant === "btw") {
  await send(3, "tools/call", { name: "btw_tool_docs_help_page", arguments: { topic: "lm", package_name: "stats", _intent: "x" } });
} else {
  await send(3, "tools/call", { name: "big", arguments: {} });
  await send(4, "tools/call", { name: "child", arguments: {} });
  await send(5, "tools/call", { name: "child_proc", arguments: {} });
}
console.log("---- server stderr:\n" + stderr);
const fs = await import("node:fs");
for (const f of [traceFile, serverLog]) {
  console.log(`---- ${f}:\n` + (fs.existsSync(f) ? fs.readFileSync(f, "utf8").slice(0, 2000) : "(missing)"));
}
child.kill();
process.exit(failures > 0 ? 1 : 0);
