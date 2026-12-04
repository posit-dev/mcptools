// Is plain R output lost when spawned detached? Compare Rscript.exe vs Rterm.exe directly.
import spawn from "cross-spawn";
import { execSync } from "node:child_process";
import path from "node:path";

const rhome = execSync('Rscript -e "cat(R.home())"').toString().trim();
const rterm = path.join(rhome, "bin", process.platform === "win32" ? "x64/Rterm.exe" : "R");
const code = "x <- readLines(file('stdin'), n = 1); cat('stdout got:', x, '\\n'); message('stderr ok')";
const cases = [
  ["Rscript", ["-e", code]],
  [rterm, ["--no-echo", "--no-restore", "-e", code]],
];

for (const detached of [false, true]) {
  for (const [cmd, args] of cases) {
    const out = await new Promise((resolve) => {
      const child = spawn(cmd, args, { stdio: ["pipe", "pipe", "pipe"], shell: false, detached });
      let so = "", se = "";
      child.stdout.on("data", (c) => (so += c));
      child.stderr.on("data", (c) => (se += c));
      const timer = setTimeout(() => { child.kill(); resolve(`TIMED OUT | stdout: ${JSON.stringify(so)} stderr: ${JSON.stringify(se)}`); }, 15000);
      child.on("exit", (code) => { clearTimeout(timer); setTimeout(() => resolve(`exit ${code} | stdout: ${JSON.stringify(so)} stderr: ${JSON.stringify(se)}`), 200); });
      child.stdin.write("hello\n");
    });
    console.log(`detached=${detached} ${path.basename(cmd)}: ${out}`);
  }
}
