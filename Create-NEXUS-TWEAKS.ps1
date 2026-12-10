# NEXUS TWEAKS - Project Generator
# Creates a secure Electron desktop app with a small set of real, reversible Windows tweaks.
# Run from PowerShell. Requires Node.js LTS (https://nodejs.org/) and npm.

$ErrorActionPreference = "Stop"
$Project = Join-Path (Get-Location) "NEXUS-TWEAKS"
New-Item -ItemType Directory -Force -Path $Project | Out-Null
New-Item -ItemType Directory -Force -Path (Join-Path $Project "assets") | Out-Null

$files = @{}

$files["package.json"] = @'
{
  "name": "nexus-tweaks",
  "version": "1.0.0",
  "description": "NEXUS TWEAKS Windows optimization utility",
  "main": "main.js",
  "scripts": {
    "start": "electron .",
    "dist": "electron-builder --win nsis"
  },
  "devDependencies": {
    "electron": "^41.0.0",
    "electron-builder": "^26.0.0"
  },
  "build": {
    "appId": "com.nexustweaks.desktop",
    "productName": "NEXUS TWEAKS",
    "win": { "target": "nsis" },
    "nsis": {
      "oneClick": false,
      "perMachine": false,
      "allowToChangeInstallationDirectory": true,
      "createDesktopShortcut": true,
      "createStartMenuShortcut": true
    }
  }
}
'@

$files["main.js"] = @'
const { app, BrowserWindow, ipcMain, shell } = require("electron");
const path = require("path");
const os = require("os");
const { execFile } = require("child_process");
const fs = require("fs");

let win;
let previousPowerScheme = null;

function runPowerShell(script, args = []) {
  return new Promise((resolve, reject) => {
    execFile("powershell.exe", [
      "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass",
      "-Command", script, ...args
    ], { windowsHide: true, timeout: 60000, maxBuffer: 2 * 1024 * 1024 }, (error, stdout, stderr) => {
      if (error) return reject(new Error((stderr || stdout || error.message).trim()));
      resolve((stdout || "").trim());
    });
  });
}

function createWindow() {
  win = new BrowserWindow({
    width: 1440, height: 920, minWidth: 1050, minHeight: 700,
    backgroundColor: "#08090c",
    webPreferences: {
      preload: path.join(__dirname, "preload.js"),
      contextIsolation: true,
      nodeIntegration: false,
      sandbox: true
    }
  });
  win.loadFile("index.html");
}

app.whenReady().then(() => {
  createWindow();
  app.on("activate", () => { if (BrowserWindow.getAllWindows().length === 0) createWindow(); });
});
app.on("window-all-closed", () => { if (process.platform !== "darwin") app.quit(); });

ipcMain.handle("system:info", async () => {
  const ps = [
    "$cpu = (Get-CimInstance Win32_Processor | Select-Object -First 1 -ExpandProperty Name)",
    "$gpu = (Get-CimInstance Win32_VideoController | Select-Object -First 1 -ExpandProperty Name)",
    "$ram = [math]::Round((Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory / 1GB, 1)",
    "$os = (Get-CimInstance Win32_OperatingSystem).Caption",
    "$procs = (Get-Process).Count",
    "[pscustomobject]@{cpu=$cpu;gpu=$gpu;ram=$ram;os=$os;processes=$procs} | ConvertTo-Json -Compress"
  ].join("; ");
  const raw = await runPowerShell(ps);
  return JSON.parse(raw);
});

ipcMain.handle("system:processes", async () => {
  const raw = await runPowerShell(
    "Get-Process | Sort-Object CPU -Descending | Select-Object -First 35 ProcessName,Id,CPU,WorkingSet64 | ConvertTo-Json -Compress"
  );
  if (!raw) return [];
  const data = JSON.parse(raw);
  return (Array.isArray(data) ? data : [data]).map(p => ({
    name: p.ProcessName, pid: p.Id,
    cpuSeconds: Number(p.CPU || 0),
    memoryMB: Math.round(Number(p.WorkingSet64 || 0) / 1048576)
  }));
});

ipcMain.handle("tweak:flushdns", async () => {
  const result = await runPowerShell("ipconfig.exe /flushdns");
  return { message: result || "DNS cache flush command completed." };
});

ipcMain.handle("tweak:temp-clean", async () => {
  // Only removes files in the current user's TEMP directory that are older than 7 days.
  // Locked files and folders are skipped. No Windows system folders are touched.
  const ps = [
    "$root = [IO.Path]::GetTempPath()",
    "$cutoff = (Get-Date).AddDays(-7)",
    "$items = Get-ChildItem -LiteralPath $root -File -Recurse -Force -ErrorAction SilentlyContinue | Where-Object { $_.LastWriteTime -lt $cutoff }",
    "$count = 0; $bytes = 0",
    "foreach ($item in $items) { try { $bytes += $item.Length; Remove-Item -LiteralPath $item.FullName -Force -ErrorAction Stop; $count++ } catch {} }",
    "[pscustomobject]@{files=$count;mb=[math]::Round($bytes/1MB,1);folder=$root} | ConvertTo-Json -Compress"
  ].join("; ");
  const raw = await runPowerShell(ps);
  return JSON.parse(raw);
});

ipcMain.handle("tweak:power-high", async () => {
  const current = await runPowerShell("(powercfg.exe /getactivescheme) -join ''");
  const match = current.match(/[0-9a-fA-F-]{36}/);
  if (match) previousPowerScheme = match[0];
  // Windows built-in High Performance plan. Windows may report it unavailable on some devices.
  await runPowerShell("powercfg.exe /setactive SCHEME_MIN");
  const active = await runPowerShell("(powercfg.exe /getactivescheme) -join ''");
  return { previousSaved: !!previousPowerScheme, active };
});

ipcMain.handle("tweak:power-restore", async () => {
  if (!previousPowerScheme) throw new Error("No previous power plan was saved in this app session.");
  await runPowerShell("powercfg.exe /setactive " + previousPowerScheme);
  const active = await runPowerShell("(powercfg.exe /getactivescheme) -join ''");
  previousPowerScheme = null;
  return { active };
});

ipcMain.handle("app:open-external", async (_event, url) => {
  if (typeof url === "string" && /^https:\/\/(nodejs\.org|www\.nodejs\.org)\//i.test(url)) {
    await shell.openExternal(url);
  }
});
'@

$files["preload.js"] = @'
const { contextBridge, ipcRenderer } = require("electron");
contextBridge.exposeInMainWorld("nexus", {
  getSystemInfo: () => ipcRenderer.invoke("system:info"),
  getProcesses: () => ipcRenderer.invoke("system:processes"),
  flushDns: () => ipcRenderer.invoke("tweak:flushdns"),
  cleanTemp: () => ipcRenderer.invoke("tweak:temp-clean"),
  setHighPerformance: () => ipcRenderer.invoke("tweak:power-high"),
  restorePowerPlan: () => ipcRenderer.invoke("tweak:power-restore")
});
'@

$files["index.html"] = @'
<!doctype html>
<html lang="en">
<head>
<meta charset="UTF-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>NEXUS TWEAKS</title>
<link rel="stylesheet" href="style.css">
</head>
<body>
<div class="app">
  <aside class="sidebar">
    <div class="brand"><div class="brandmark">N</div><div><b>NEXUS</b><span>TWEAKS</span></div></div>
    <div class="navlabel">WORKSPACE</div>
    <button class="nav active" data-page="dashboard">▦ <span>Dashboard</span></button>
    <button class="nav" data-page="optimizer">◈ <span>Optimizer</span></button>
    <button class="nav" data-page="processes">▤ <span>Processes</span></button>
    <button class="nav" data-page="network">⌁ <span>Network</span></button>
    <button class="nav" data-page="system">▧ <span>System info</span></button>
    <div class="sidebottom"><div class="statusdot"></div><span>LOCAL PC</span><small>Windows utility</small></div>
  </aside>
  <main class="main">
    <header><div><div class="eyebrow">CONTROL CENTER / <span id="pageName">DASHBOARD</span></div><h1 id="heading">System overview</h1></div><button class="refresh" id="refresh">↻ Refresh</button></header>
    <section id="dashboard" class="page">
      <div class="hero"><div><div class="eyebrow red">NEXUS PERFORMANCE SUITE</div><h2>Take control of<br>your <em>performance.</em></h2><p>Review your PC and apply carefully scoped Windows optimizations.</p><button class="primary" data-goto="optimizer">Open optimizer <b>→</b></button></div><div class="heroart"><div class="ring r1"></div><div class="ring r2"></div><div class="nexusN">N</div><div class="orb"></div></div></div>
      <div class="sectionhead"><div><div class="eyebrow">LIVE HARDWARE</div><h3>System snapshot</h3></div><span class="live"><i></i> LIVE QUERY</span></div>
      <div class="metrics">
        <div class="metric"><span>PROCESSOR</span><b id="cpu">—</b><small>Detected CPU</small></div>
        <div class="metric"><span>GRAPHICS</span><b id="gpu">—</b><small>Detected GPU</small></div>
        <div class="metric"><span>INSTALLED RAM</span><b id="ram">—</b><small>Total physical memory</small></div>
        <div class="metric"><span>RUNNING PROCESSES</span><b id="procCount">—</b><small>Current process count</small></div>
      </div>
      <div class="sectionhead"><div><div class="eyebrow">QUICK ACTIONS</div><h3>Optimization tools</h3></div></div>
      <div class="quickgrid">
        <button class="quick" data-goto="optimizer"><b>⚡</b><strong>Performance</strong><span>Power plan and cleanup</span><i>→</i></button>
        <button class="quick" data-goto="network"><b>⌁</b><strong>Network</strong><span>Flush DNS cache</span><i>→</i></button>
        <button class="quick" data-goto="processes"><b>▤</b><strong>Processes</strong><span>Inspect active processes</span><i>→</i></button>
      </div>
    </section>
    <section id="optimizer" class="page hidden">
      <div class="notice"><b>Before you apply:</b> Each action explains what it changes. Create a Windows restore point before making broader system changes. These tools do not disable security services or Windows components.</div>
      <div class="toolgrid">
        <article class="tool"><div class="toolicon">⚡</div><div class="eyebrow">POWER MANAGEMENT</div><h3>High Performance plan</h3><p>Switches Windows to its built-in High Performance power plan. The previous plan is saved for restore while this app stays open. More power use and heat are possible.</p><button class="primary action" id="power">Apply power plan</button><button class="subaction" id="restorePower">Restore previous plan</button></article>
        <article class="tool"><div class="toolicon">⌁</div><div class="eyebrow">NETWORK</div><h3>Flush DNS cache</h3><p>Clears the local DNS resolver cache. This can help with stale domain lookups; it does not directly lower game ping.</p><button class="primary action" id="dns">Flush DNS cache</button></article>
        <article class="tool"><div class="toolicon">⌫</div><div class="eyebrow">STORAGE CLEANUP</div><h3>Clean old user temp files</h3><p>Removes files older than 7 days from your Windows user TEMP folder. Locked files are skipped. Review the result after running.</p><button class="primary action" id="clean">Clean temp files</button></article>
      </div>
      <div class="result" id="result">Action results will appear here. No changes are made until you click an action.</div>
    </section>
    <section id="processes" class="page hidden">
      <div class="sectionhead"><div><div class="eyebrow">TASK INSPECTION</div><h3>Top running processes</h3><p class="muted">Read-only list sorted by reported CPU time. This page does not terminate processes.</p></div><button class="refresh" id="loadProcesses">↻ Refresh list</button></div>
      <div class="tablewrap"><table><thead><tr><th>PROCESS</th><th>PID</th><th>CPU TIME</th><th>MEMORY</th></tr></thead><tbody id="processRows"><tr><td colspan="4">Loading…</td></tr></tbody></table></div>
    </section>
    <section id="network" class="page hidden">
      <div class="tool single"><div class="toolicon">⌁</div><div class="eyebrow">DNS DIAGNOSTIC</div><h3>Flush DNS cache</h3><p>Clears the Windows DNS client cache. It is safe to run, but websites may take a moment to resolve again as the cache repopulates.</p><button class="primary action" id="dns2">Flush DNS cache</button></div>
      <div class="result" id="networkResult">No network action has been run.</div>
    </section>
    <section id="system" class="page hidden">
      <div class="sectionhead"><div><div class="eyebrow">HARDWARE & OS</div><h3>Detected system</h3></div></div>
      <div class="systemlist" id="systemDetails">Loading system information…</div>
    </section>
    <footer>NEXUS TWEAKS <span>Local tools · No telemetry</span></footer>
  </main>
</div>
<div id="toast" class="toast"></div>
<script src="renderer.js"></script>
</body>
</html>
'@

$files["style.css"] = @'
:root{--bg:#08090c;--side:#0d0f14;--panel:#14171e;--line:#252a34;--red:#e12632;--text:#f4f5f7;--muted:#858b98}
*{box-sizing:border-box}body{margin:0;background:var(--bg);color:var(--text);font:14px "Segoe UI",Arial,sans-serif}.app{display:flex;min-height:100vh}.sidebar{width:235px;background:var(--side);border-right:1px solid var(--line);padding:27px 17px;display:flex;flex-direction:column;flex-shrink:0}.brand{display:flex;align-items:center;gap:12px;padding:0 10px 38px}.brandmark{width:38px;height:38px;background:var(--red);display:grid;place-items:center;font-size:22px;font-weight:900;clip-path:polygon(0 0,100% 0,100% 75%,75% 100%,0 100%)}.brand b,.brand span{display:block;letter-spacing:2px}.brand b{font-size:16px}.brand span{font-size:9px;color:var(--red);font-weight:800;margin-top:3px}.navlabel,.eyebrow{font-size:10px;letter-spacing:1.7px;color:var(--muted);font-weight:800}.navlabel{padding:0 11px 12px}.nav{width:100%;border:0;background:none;color:#a7adba;text-align:left;padding:13px 12px;border-radius:7px;margin:2px 0;cursor:pointer;font-size:17px}.nav span{font-size:13px;margin-left:12px}.nav:hover,.nav.active{background:#211419;color:#fff}.nav.active{box-shadow:inset 2px 0 var(--red)}.sidebottom{margin-top:auto;border-top:1px solid var(--line);padding:20px 8px 0;color:#d7d9de;font-size:10px;letter-spacing:1px}.sidebottom small{display:block;color:var(--muted);margin:8px 0 0 17px;letter-spacing:0}.statusdot,.live i{display:inline-block;width:7px;height:7px;border-radius:50%;background:#46c985;margin-right:8px}.main{width:min(1420px,100%);padding:35px 42px 20px;margin:0 auto}header{display:flex;justify-content:space-between;align-items:center;margin-bottom:27px}h1{font-size:27px;margin:7px 0 0;letter-spacing:-.5px}.refresh{background:#191d25;border:1px solid var(--line);color:#dfe1e6;padding:10px 14px;border-radius:6px;cursor:pointer}.refresh:hover{border-color:var(--red)}.page{animation:fade .2s ease}@keyframes fade{from{opacity:.5;transform:translateY(4px)}to{opacity:1;transform:none}}.hidden{display:none!important}.hero{min-height:250px;border:1px solid #392027;border-radius:10px;background:radial-gradient(ellipse at 80% 45%,#48151d 0,#1b1016 36%,#13151b 75%);padding:35px 40px;display:flex;justify-content:space-between;overflow:hidden;position:relative}.red{color:#ff5963}.hero h2{font-size:34px;line-height:1.12;margin:13px 0}.hero h2 em{font-style:normal;color:#ff4b57}.hero p{color:#a7aab3;margin:0 0 22px}.primary{background:var(--red);color:white;border:0;border-radius:5px;padding:12px 16px;font-weight:800;cursor:pointer}.primary:hover{background:#ff3542}.primary:disabled{opacity:.55;cursor:wait}.primary b{margin-left:16px}.heroart{width:330px;position:relative;display:grid;place-items:center}.nexusN{font-size:130px;font-weight:900;color:#ed2635;text-shadow:0 0 50px #ed263588;z-index:1}.ring{position:absolute;border:1px solid #f0445038;border-radius:50%;width:230px;height:230px}.r2{width:290px;height:290px;border-color:#f0445020}.orb{position:absolute;width:9px;height:9px;background:#ff5861;border-radius:50%;top:24px;right:43px;box-shadow:0 0 20px #ff5861}.sectionhead{display:flex;align-items:end;justify-content:space-between;margin:28px 0 14px}.sectionhead h3{margin:6px 0 0;font-size:18px}.live{font-size:9px;letter-spacing:1px;color:#9ca3af}.metrics{display:grid;grid-template-columns:repeat(4,1fr);gap:12px}.metric{background:var(--panel);border:1px solid var(--line);border-radius:7px;padding:17px;min-width:0}.metric span{display:block;color:var(--muted);font-size:9px;letter-spacing:1.2px;font-weight:800}.metric b{display:block;font-size:16px;margin:13px 0 5px;overflow-wrap:anywhere}.metric small{color:var(--muted);font-size:11px}.quickgrid{display:grid;grid-template-columns:repeat(3,1fr);gap:12px}.quick{position:relative;text-align:left;background:var(--panel);border:1px solid var(--line);border-radius:7px;padding:17px;color:white;cursor:pointer}.quick:hover{border-color:#743039}.quick b{display:block;color:#ff5660;font-size:20px;margin-bottom:13px}.quick strong,.quick span{display:block}.quick span{font-size:11px;color:var(--muted);margin-top:5px}.quick i{position:absolute;right:17px;top:20px;color:#ff5660;font-style:normal}.notice{padding:14px 16px;background:#20191a;border:1px solid #513035;border-radius:6px;color:#c5b9bb;line-height:1.6;margin-bottom:18px}.notice b{color:#fff}.toolgrid{display:grid;grid-template-columns:repeat(3,1fr);gap:14px}.tool{background:var(--panel);border:1px solid var(--line);border-radius:8px;padding:22px;min-height:280px}.toolicon{font-size:25px;color:#ff5862;margin-bottom:20px}.tool h3{font-size:18px;margin:9px 0}.tool p{color:#9da3af;line-height:1.6;font-size:12px;min-height:76px}.action{margin-top:10px;width:100%}.subaction{margin-top:10px;background:transparent;border:1px solid var(--line);color:#cbd0d8;padding:10px;border-radius:5px;width:100%;cursor:pointer}.single{max-width:600px;min-height:0}.result{margin-top:17px;background:#101319;border:1px solid var(--line);border-radius:7px;padding:16px;color:#b9c0cb;line-height:1.6;white-space:pre-wrap}.muted{color:var(--muted);font-size:12px}.tablewrap{border:1px solid var(--line);border-radius:7px;overflow:auto;background:var(--panel)}table{width:100%;border-collapse:collapse;text-align:left}th,td{padding:13px 16px;border-bottom:1px solid var(--line);font-size:12px}th{font-size:9px;letter-spacing:1px;color:var(--muted)}td{color:#dce0e7}.systemlist{background:var(--panel);border:1px solid var(--line);border-radius:7px;padding:6px 18px}.sysrow{display:flex;justify-content:space-between;gap:20px;padding:15px 0;border-bottom:1px solid var(--line)}.sysrow:last-child{border:0}.sysrow span{color:var(--muted)}.sysrow b{text-align:right;overflow-wrap:anywhere}footer{border-top:1px solid var(--line);margin-top:35px;padding-top:16px;color:#777e8a;font-size:9px;letter-spacing:1.4px}footer span{float:right;letter-spacing:0}.toast{position:fixed;right:24px;bottom:24px;background:#202630;border:1px solid #3a424e;border-radius:6px;padding:12px 16px;color:white;opacity:0;transform:translateY(8px);transition:.2s;pointer-events:none;max-width:420px}.toast.show{opacity:1;transform:none}
@media(max-width:1150px){.main{padding:25px}.metrics{grid-template-columns:repeat(2,1fr)}.toolgrid{grid-template-columns:1fr}.tool{min-height:0}.tool p{min-height:0}.heroart{width:230px}}@media(max-width:850px){.sidebar{width:180px}.main{padding:22px 18px}.heroart{display:none}.quickgrid{grid-template-columns:1fr}.hero{padding:27px}.metrics{grid-template-columns:repeat(2,1fr)}} 
'@

$files["renderer.js"] = @'
const $ = id => document.getElementById(id);
let toastTimer;
function toast(message){const el=$("toast");el.textContent=message;el.classList.add("show");clearTimeout(toastTimer);toastTimer=setTimeout(()=>el.classList.remove("show"),3200)}
function showResult(message, target="result"){if($(target))$(target).textContent=message}
function busy(button, task){button.disabled=true;const old=button.textContent;button.textContent="Working…";return Promise.resolve().then(task).then(result=>{toast("Action completed");return result}).catch(err=>{toast("Action failed");showResult("Error: "+err.message,targetFor(button));throw err}).finally(()=>{button.disabled=false;button.textContent=old})}
function targetFor(button){return button.id==="dns2"?"networkResult":"result"}
async function loadSystem(){
 try{
  const s=await window.nexus.getSystemInfo();
  $("cpu").textContent=s.cpu||"Not detected";$("gpu").textContent=s.gpu||"Not detected";
  $("ram").textContent=(s.ram??"—")+" GB";$("procCount").textContent=s.processes??"—";
  $("systemDetails").innerHTML="";
  [["Operating system",s.os],["Processor",s.cpu],["Graphics",s.gpu],["Installed RAM",`${s.ram} GB`],["Running processes",s.processes]].forEach(([k,v])=>{
   const row=document.createElement("div");row.className="sysrow";
   const a=document.createElement("span");a.textContent=k;const b=document.createElement("b");b.textContent=v??"Not detected";
   row.append(a,b);$("systemDetails").append(row);
  });
 }catch(e){toast("Could not read system information: "+e.message)}
}
async function loadProcesses(){
 const body=$("processRows");body.innerHTML="<tr><td colspan='4'>Loading…</td></tr>";
 try{
  const list=await window.nexus.getProcesses();body.innerHTML="";
  list.forEach(p=>{const tr=document.createElement("tr");[p.name,p.pid,Number(p.cpuSeconds).toFixed(1)+" s",p.memoryMB+" MB"].forEach(v=>{const td=document.createElement("td");td.textContent=v;tr.append(td)});body.append(tr)});
  if(!list.length)body.innerHTML="<tr><td colspan='4'>No process data returned.</td></tr>";
 }catch(e){body.innerHTML="<tr><td colspan='4'>"+e.message+"</td></tr>"}
}
function navigate(page){
 document.querySelectorAll(".page").forEach(p=>p.classList.toggle("hidden",p.id!==page));
 document.querySelectorAll(".nav").forEach(n=>n.classList.toggle("active",n.dataset.page===page));
 const names={dashboard:"DASHBOARD",optimizer:"OPTIMIZER",processes:"PROCESSES",network:"NETWORK",system:"SYSTEM INFO"};
 const titles={dashboard:"System overview",optimizer:"Windows optimizer",processes:"Process inspector",network:"Network tools",system:"System information"};
 $("pageName").textContent=names[page];$("heading").textContent=titles[page];
 if(page==="processes")loadProcesses();if(page==="system")loadSystem();
}
document.querySelectorAll(".nav").forEach(b=>b.addEventListener("click",()=>navigate(b.dataset.page)));
document.querySelectorAll("[data-goto]").forEach(b=>b.addEventListener("click",()=>navigate(b.dataset.goto)));
$("refresh").addEventListener("click",loadSystem);$("loadProcesses").addEventListener("click",loadProcesses);
$("dns").addEventListener("click",()=>busy($("dns"),async()=>{const r=await window.nexus.flushDns();showResult("DNS cache flushed.\n"+r.message)}));
$("dns2").addEventListener("click",()=>busy($("dns2"),async()=>{const r=await window.nexus.flushDns();showResult("DNS cache flushed.\n"+r.message,"networkResult")}));
$("clean").addEventListener("click",()=>busy($("clean"),async()=>{const r=await window.nexus.cleanTemp();showResult(`Cleanup finished.\nFiles removed: ${r.files}\nApproximate space freed: ${r.mb} MB\nFolder: ${r.folder}\nLocked files were skipped.`)}));
$("power").addEventListener("click",()=>busy($("power"),async()=>{const r=await window.nexus.setHighPerformance();showResult("High Performance power plan activated.\nPrevious plan saved for this app session: "+(r.previousSaved?"yes":"no")+"\n"+r.active+"\nNote: this may increase power use and heat.")}));
$("restorePower").addEventListener("click",()=>busy($("restorePower"),async()=>{const r=await window.nexus.restorePowerPlan();showResult("Previous power plan restored.\n"+r.active)}));
loadSystem();
'@

$files["README.md"] = @'
# NEXUS TWEAKS

## Start
1. Install Node.js LTS from https://nodejs.org/
2. Open PowerShell in this folder.
3. Run `npm install`
4. Run `npm start`

## Build a Windows installer
Run `npm run dist`. The installer will be created in the `dist` folder.

## Included real Windows actions
- Read-only hardware and process information.
- Flush Windows DNS resolver cache.
- Remove files older than 7 days from the current user's TEMP directory (locked files are skipped).
- Switch to the built-in High Performance power plan and restore the previous plan during the same app session.

Some actions may require running NEXUS TWEAKS with appropriate Windows permissions. No administrator elevation is performed automatically.

## Safety and limitations
This app does not promise a specific FPS increase or lower ping. It does not kill Windows processes, disable Defender/firewall/security services, edit undocumented registry values, or run arbitrary commands from the UI. The power-plan restore is kept in memory for the current app session; if the app closes before restoring, choose your preferred plan again in Windows Settings.
'@

$files[".gitignore"] = @'
node_modules/
dist/
out/
'@

foreach ($name in $files.Keys) {
    $path = Join-Path $Project $name
    Set-Content -LiteralPath $path -Value $files[$name] -Encoding UTF8
}

Write-Host ""
Write-Host "NEXUS TWEAKS project created at: $Project" -ForegroundColor Green
Write-Host "Next commands:" -ForegroundColor Cyan
Write-Host "  cd `"$Project`""
Write-Host "  npm install"
Write-Host "  npm start"
Write-Host ""
Write-Host "The app includes real, limited Windows actions. Review the README before using them." -ForegroundColor Yellow
