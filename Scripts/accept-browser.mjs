// Real Chrome with its own empty profile: add a job in the first page, close Chrome, open the changed page, find the job.
import { spawn } from 'node:child_process'; import { mkdtempSync, rmSync, copyFileSync, writeFileSync } from 'node:fs'; import { tmpdir } from 'node:os';
const S = tmpdir() + '/siri-accept/', profile = mkdtempSync(tmpdir() + '/siri-chrome-'), page = profile + '/index.html', wait = ms => new Promise(r => setTimeout(r, ms));
async function visit(port, script, shot) {
  const chrome = spawn('/Applications/Google Chrome.app/Contents/MacOS/Google Chrome', ['--headless=new', '--remote-debugging-port=' + port, '--user-data-dir=' + profile + '/data', '--no-first-run', '--window-size=1200,860', 'file://' + page], { stdio: 'ignore' });
  let tab; for (let i = 0; i < 60 && !tab; i++) { await wait(200); try { tab = (await (await fetch(`http://127.0.0.1:${port}/json`)).json()).find(t => t.type === 'page' && t.url.startsWith('file')); } catch {} }
  const ws = new WebSocket(tab.webSocketDebuggerUrl); await new Promise(r => ws.onopen = r); let id = 0;
  const send = (method, params = {}) => new Promise(r => { const n = ++id; const on = e => { const m = JSON.parse(e.data); if (m.id === n) { ws.removeEventListener('message', on); r(m.result); } }; ws.addEventListener('message', on); ws.send(JSON.stringify({ id: n, method, params })); });
  await wait(500); const r = await send('Runtime.evaluate', { expression: `(async()=>{${script}})()`, awaitPromise: true, returnByValue: true });
  if (shot) writeFileSync(shot, Buffer.from((await send('Page.captureScreenshot')).data, 'base64'));
  await wait(300); send('Browser.close'); await new Promise(r => chrome.on('exit', r)); return r.result.value ?? JSON.stringify(r);
}
const list = `return [...document.querySelectorAll('#rows tr')].map(r=>[...r.cells].map(c=>c.querySelector('select')?.value??c.textContent).join(' | ')).join(' // ')`;
copyFileSync(S + 'accept-1.html', page);
console.log('added   :', await visit(9341, `for (const n of ['Acme Studio','Blue Harbor']) { const e=[...document.querySelectorAll('#form input,#form textarea')]; e.forEach((x,i)=>{x.value = i===0?n: x.type==='date'?'2027-01-04': x.type==='url'?'https://example.com': x.type==='number'?'5':'Designer'}); document.querySelector('#form button').click(); await new Promise(r=>setTimeout(r,50)); } ${list}`, S + 'accept-1.png'));
console.log('reopened:', await visit(9342, list));
copyFileSync(S + 'accept-2.html', page);
console.log('changed :', await visit(9343, list, S + 'accept-2.png'));
console.log('searched:', await visit(9344, `const s=document.getElementById('search'); s.value='blue'; s.dispatchEvent(new Event('input')); ${list}`));
rmSync(profile, { recursive: true, force: true });
