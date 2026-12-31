// See scripts/mcp-test.sh.
import { execFileSync } from 'node:child_process';
import { mkdirSync, readFileSync } from 'node:fs';
import http from 'node:http';
import { createRequire } from 'node:module';
import net from 'node:net';
import tls from 'node:tls';

const { webkit, devices } = createRequire(process.env.CADENCE_PW + '/')('playwright');
const library = createRequire(process.env.CADENCE_MCP + '/');
const next = library('@modelcontextprotocol/client');
const old = {
  ...library('@modelcontextprotocol/sdk/client/index.js'),
  ...library('@modelcontextprotocol/sdk/client/streamableHttp.js'),
};
const name = process.argv[2], base = 'https://localhost:8794', shots = process.env.CADENCE_SHOTS;
mkdirSync(shots, { recursive: true });

let failed = 0;
const check = (what, ok, seen = '') => {
  console.log(`  ${ok ? 'ok   ' : 'FAIL '} ${what}${ok ? '' : '   ' + JSON.stringify(seen)}`);
  if (!ok) failed += 1;
};
const cadence = (...words) => execFileSync('docker', ['exec', name, 'cadence', ...words], { encoding: 'utf8' });

// What Fly does: HTTPS outside, plain inside.
const front = tls.createServer({
  key: readFileSync(process.env.CADENCE_MCP + '/key.pem'), cert: readFileSync(process.env.CADENCE_MCP + '/cert.pem'),
}, (outside) => {
  const inside = net.connect(8795, '127.0.0.1');
  outside.pipe(inside).pipe(outside);
  outside.on('error', () => inside.destroy());
  inside.on('error', () => outside.destroy());
}).listen(8794, 'localhost');

// Somebody else's site: where the AI's user starts, and is sent back to.
let returned;
const elsewhere = http.createServer((request, response) => {
  const url = new URL(request.url, 'http://127.0.0.1:8796');
  response.setHeader('Content-Type', 'text/html');
  if (url.pathname === '/callback') { returned = url.searchParams; return response.end('<p>Back where it began</p>'); }
  response.end(`<a id="go" href="${(url.searchParams.get('to') || '').replace(/&/g, '&amp;').replace(/"/g, '&quot;')}">Connect</a>`);
}).listen(8796, '127.0.0.1');

for (let i = 0; i < 100; i += 1) {
  try { if ((await fetch(base + '/pair')).ok) break; } catch (_) { await new Promise((r) => setTimeout(r, 100)); }
}

/// What a program that connects to a server remembers.
class Memory {
  redirectUrl = 'http://127.0.0.1:8796/callback';
  constructor(called) { this.called = called; }
  get clientMetadata() { return { client_name: this.called, redirect_uris: [this.redirectUrl], token_endpoint_auth_method: 'none' }; }
  state() { return 'st&te'; }
  clientInformation() { return this.client; }
  saveClientInformation(client) { this.client = client; }
  tokens() { return this.kept; }
  saveTokens(tokens) { this.kept = tokens; }
  redirectToAuthorization(url) { this.sentTo = url; }
  saveCodeVerifier(verifier) { this.verifier = verifier; }
  codeVerifier() { return this.verifier; }
}

const browser = await webkit.launch();
const phone = await browser.newContext({ ...devices['iPhone 15'], ignoreHTTPSErrors: true, colorScheme: 'dark' });
const page = await phone.newPage();
const noise = [];
page.on('console', (message) => { if (message.type() === 'error') noise.push(message.text()); });
page.on('pageerror', (error) => noise.push(String(error)));

const generations = [
  { called: 'Claude', from: next, options: { versionNegotiation: { mode: 'auto' } } },
  { called: 'An older program', from: old, options: {} },
];
for (const [index, { called, from, options }] of generations.entries()) {
  const memory = new Memory(called);
  const open = () => {
    const transport = new from.StreamableHTTPClientTransport(new URL(base + '/mcp'), { authProvider: memory });
    return { transport, client: new from.Client({ name: 'check', version: '1' }, options) };
  };
  let { client, transport } = open();
  await client.connect(transport).catch(() => {});
  check(`${called}: is sent to the page that asks`, memory.sentTo?.origin === base, String(memory.sentTo));

  // From a link on another site, which is the case where no cookie comes.
  await page.goto('http://127.0.0.1:8796/?to=' + encodeURIComponent(memory.sentTo));
  await page.click('#go');
  if (index === 0) {
    await page.waitForURL(/\/pair\?next=/);
    check('a phone that has not been added is asked for a code first', await page.locator('#digits').isVisible());
    await page.fill('#digits', JSON.parse(cadence('device', 'add', '--json')).digits);
    await page.click('#go');
  }
  await page.locator('#allow').waitFor();
  const said = await page.locator('main').innerText();
  check(`${called}: the page says who, and what it could do`, said.includes(called) && said.includes('cannot delete'), said);
  await page.screenshot({ path: `${shots}/allow-${index}.png` });
  await page.click(index === 0 ? '#deny' : '#allow');
  await page.waitForURL(/8796\/callback/);
  if (index === 0) {
    check('saying no lets nothing in', returned.get('error') === 'access_denied' && !returned.has('code'), String(returned));
    await page.goto(String(memory.sentTo));
    await page.click('#allow');
    await page.waitForURL(/8796\/callback\?.*code=/);
  }
  check(`${called}: goes back with what it sent`, returned.get('state') === 'st&te' && returned.get('iss') === base, String(returned));

  await transport.finishAuth(from === next ? returned : returned.get('code'), returned.get('iss'));
  ({ client, transport } = open());
  await client.connect(transport);
  const version = client.getNegotiatedProtocolVersion?.() ?? transport.protocolVersion;
  check(`${called}: is in, speaking ${version}`, version === (from === next ? '2026-07-28' : '2025-11-25'), version);

  const { tools } = await client.listTools();
  check(`${called}: has ${tools.length} tools, none of which deletes`, tools.length === 25 && !tools.some((t) => t.name.endsWith('_rm') && t.name !== 'block_rm'));
  const use = async (tool, args) => {
    const result = await client.callTool({ name: tool, arguments: args });
    if (result.isError) throw new Error(tool + ': ' + result.content[0].text);
    return JSON.parse(result.content[0].text);
  };
  const made = (await use('task_add', { text: `Written by ${called}`, raw: true, at: 'tomorrow 15:00', estimate: '45m' })).task;
  check(`${called}: adds a task at the user's three o'clock`, /T15:00:00[-+]/.test(made.block.startAt) && made.estimateMinutes === 45, made);
  await use('block_move', { id: made.id, to: 'tomorrow 16:30' });
  const listed = await use('agenda', { days: 3 });
  const item = listed.sections.flatMap((s) => s.items).find((i) => i.id === made.id);
  check(`${called}: moves it, and sees it moved`, /T16:30:00/.test(item?.startAt), listed);
  const { slots } = await use('free', { minutes: '30m', from: 'tomorrow 16:00', to: 'tomorrow 18:00', limit: 20 });
  check(`${called}: finds time around it`, slots.length > 0 && slots.every((s) => s.endAt <= item.startAt || s.startAt >= item.endAt), slots);
  await use('task_done', { id: [made.id] });
  check(`${called}: finishes it`, (await use('task_show', { id: made.id })).task.status === 'done');
  const wrong = await client.callTool({ name: 'task_show', arguments: { id: 'nothing' } });
  check(`${called}: is told what it got wrong, in its own terms`, wrong.isError && !wrong.content[0].text.includes('--') && !wrong.content[0].text.includes('`cadence '), wrong.content);

  // A day later, without anybody pressing anything.
  const before = memory.kept.access_token;
  memory.kept = { ...memory.kept, access_token: 'worn-out' };
  ({ client, transport } = open());
  await client.connect(transport);
  await client.listTools();
  check(`${called}: lets itself back in when its token is old`, memory.kept.access_token !== 'worn-out' && memory.kept.access_token !== before);
}

const strange = await (await fetch(base + '/oauth/register', {
  method: 'POST', body: JSON.stringify({ client_name: 'Claude', redirect_uris: ['https://claude.ai.example/x'] }),
})).json();
await page.goto(`${base}/oauth/authorize?` + new URLSearchParams({
  client_id: strange.client_id, redirect_uri: 'https://claude.ai.example/x', response_type: 'code',
  code_challenge: 'x'.repeat(43), code_challenge_method: 'S256',
}));
await page.locator('#allow').waitFor();
const warned = await page.locator('#warning').innerText();
check('one calling itself Claude from somewhere else comes with a warning', warned.includes('claude.ai.example') && warned.includes('does not know'), warned);
await page.screenshot({ path: `${shots}/allow-strange.png` });
await page.goto(`${base}/oauth/authorize?client_id=x`);
await page.getByText('could not be connected').waitFor();
check('one that makes no sense is offered nothing to press', !(await page.locator('#allow').isVisible()));

const inside = JSON.parse(cadence('device', 'list', '--json'));
check('they are both in the list', inside.agents.map((a) => a.name).join() === 'Claude,An older program', inside);
check('and the browser had nothing to complain of', noise.filter((text) => !/status of 401/.test(text)).length === 0, noise);

await browser.close();
front.close();
elsewhere.close();
console.log(failed ? `\n${failed} failed` : '\nAll passed');
process.exit(failed ? 1 : 0);
