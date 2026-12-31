// See scripts/widget-test.sh.
import { execFileSync } from 'node:child_process';
import { mkdtempSync, readFileSync, readdirSync, writeFileSync } from 'node:fs';
import { createRequire } from 'node:module';
import net from 'node:net';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import tls from 'node:tls';

const { webkit, devices } = createRequire(process.env.CADENCE_PW + '/')('playwright');
const ts = createRequire(process.env.CADENCE_TS + '/')('typescript');
const name = process.argv[2], base = 'https://localhost:8798';

let failed = 0;
const check = (what, ok, seen = '') => {
  console.log(`  ${ok ? 'ok   ' : 'FAIL '} ${what}${ok ? '' : '   ' + JSON.stringify(seen)}`);
  if (!ok) failed += 1;
};
const cadence = (...words) => execFileSync('docker', ['exec', name, 'cadence', ...words], { encoding: 'utf8' });
const list = (which) => JSON.parse(cadence('task', 'list', '--list', which, '--json'));

// What Fly does: HTTPS outside, plain inside.
const front = tls.createServer({
  key: readFileSync(process.env.CADENCE_TS + '/key.pem'), cert: readFileSync(process.env.CADENCE_TS + '/cert.pem'),
}, (outside) => {
  const inside = net.connect(8797, '127.0.0.1');
  outside.pipe(inside).pipe(outside);
  outside.on('error', () => inside.destroy());
  inside.on('error', () => outside.destroy());
}).listen(8798, 'localhost');
for (let i = 0; i < 100; i += 1) {
  try { if ((await fetch(base + '/pair')).ok) break; } catch (_) { await new Promise((r) => setTimeout(r, 100)); }
}

// ---- The page on the phone ----

const browser = await webkit.launch();
const phone = await browser.newContext({ ...devices['iPhone 15'], ignoreHTTPSErrors: true });
const page = await phone.newPage();
await page.goto(base + '/widget');
check('a phone that is not in is asked for a code first', page.url().includes('/pair'), page.url());
await page.fill('#digits', JSON.parse(cadence('device', 'add', '--json')).digits);
await page.click('#go');
await page.waitForURL(base + '/widget');
check('and is brought back to the page', true);
await page.waitForSelector('#connect[aria-disabled="false"]');
const add = await page.getAttribute('#add', 'href'), link = new URL(await page.getAttribute('#connect', 'href'));
await page.screenshot({ path: process.env.CADENCE_SHOTS + '/widget-page.png', fullPage: true });
check('nothing on it is wider than the phone', await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth));

// ---- What Scripting downloads ----

const [from] = JSON.parse(new URL(add).searchParams.get('urls'));
const zip = Buffer.from(await (await fetch(from)).arrayBuffer());
const folder = mkdtempSync(join(tmpdir(), 'cadence-widget-'));
writeFileSync(join(folder, 'Cadence.scripting'), zip);
execFileSync('unzip', ['-q', 'Cadence.scripting', '-d', 'Cadence'], { cwd: folder });
const source = join(folder, 'Cadence');
check('the script unpacks, and says what it is', JSON.parse(readFileSync(join(source, 'script.json'), 'utf8')).name === 'Cadence', readdirSync(source));

// As much of Scripting as the script uses, from its documentation. A name or a
// property that is not here is a mistake, or something to look up and add.
writeFileSync(join(source, 'scripting.d.ts'), `
declare namespace JSX {
  type Element = any
  interface ElementChildrenAttribute { children: {} }
  interface IntrinsicAttributes { key?: string | number }
}
declare const h: any
declare module "scripting" {
  type Color = "label" | "secondaryLabel" | "tertiaryLabel" | "white" | "accentColor" | "systemOrange" | "systemBlue" | "systemRed" | \`#\${string}\`
  type Edges = number | true | { [edge in "horizontal" | "vertical" | "leading" | "trailing" | "top" | "bottom"]?: number | true }
  type Alignment = "topLeading" | "bottomLeading" | "leading" | "center" | "trailing"
  type Frame = { width?: number; height?: number; alignment?: Alignment }
    | { alignment?: Alignment; minWidth?: number; minHeight?: number; maxWidth?: number | "infinity"; maxHeight?: number | "infinity" }
  type View = {
    children?: any; font?: number; fontWeight?: "medium" | "semibold" | "bold"; foregroundStyle?: Color; lineLimit?: number
    frame?: Frame; padding?: Edges; opacity?: number; buttonStyle?: "plain"; widgetURL?: string
    widgetBackground?: Color | { light: Color; dark: Color }; navigationTitle?: string; toolbar?: { cancellationAction?: any }
  }
  type Of<P = {}> = (props: View & P) => any
  export const VStack: Of<{ alignment?: "leading" | "center" | "trailing"; spacing?: number }>
  export const HStack: Of<{ alignment?: "top" | "center" | "bottom"; spacing?: number }>
  export const ZStack: Of, List: Of, NavigationStack: Of, Text: Of, AccessoryWidgetBackground: Of
  export const Section: Of<{ header?: any; footer?: any }>
  export const Spacer: Of<{ minLength?: number }>
  export const Image: Of<{ systemName: string }>
  export const Link: Of<{ url: string }>
  export const Button: Of<{ title?: string; role?: "destructive" | "cancel"; action?: () => void; intent?: AppIntent }>
  export type AppIntent = { name: string; params: any }
  export const AppIntentProtocol: { AppIntent: 0 }
  export const AppIntentManager: {
    register<T>(options: { name: string; protocol: 0; perform: (params: T) => Promise<void> }): (params: T) => AppIntent
  }
  export type WidgetFamily = "systemSmall" | "systemMedium" | "systemLarge" | "systemExtraLarge" | "accessoryRectangular" | "accessoryCircular" | "accessoryInline"
  export const Widget: {
    family: WidgetFamily; displaySize: { width: number; height: number }; parameter: string
    present(view: any, policy?: { policy: "atEnd" } | { policy: "after"; date: Date }): void
    preview(options?: { family?: WidgetFamily }): Promise<void>
    reloadAll(): void
  }
  export const Script: { queryParameters: Record<string, any>; exit(result?: any): void }
  export const Navigation: { present(options: { element: any }): Promise<any>; useDismiss(): (result?: any) => void }
  export function useState<T>(initial: T): [T, (value: T) => void]
}
declare const Keychain: { get(key: string): string | null; set(key: string, value: string): boolean; remove(key: string): boolean }
declare const Storage: { get<T>(key: string): T | null; set(key: string, value: any): boolean; remove(key: string): void }
interface Response { ok: boolean; status: number; json(): Promise<any> }
declare function fetch(url: string, init?: {
  method?: string; headers?: Record<string, string>; body?: string; timeout?: number
}): Promise<Response>
`);
const options = {
  strict: true, noEmit: true, noUnusedLocals: true, target: ts.ScriptTarget.ES2022, module: ts.ModuleKind.ESNext,
  moduleResolution: ts.ModuleResolutionKind.Bundler, moduleDetection: ts.ModuleDetectionKind.Force,
  jsx: ts.JsxEmit.React, jsxFactory: 'h', lib: ['lib.es2022.d.ts'], types: [],
};
const program = ts.createProgram(readdirSync(source).filter((f) => /\.tsx?$/.test(f)).map((f) => join(source, f)), options);
const wrong = ts.getPreEmitDiagnostics(program)
  .map((d) => (d.file ? d.file.fileName.split('/').pop() + ':' + (d.file.getLineAndCharacterOfPosition(d.start).line + 1) + ' ' : '') + ts.flattenDiagnosticMessageText(d.messageText, ' '));
check('it uses Scripting as its documentation says', wrong.length === 0, wrong.slice(0, 8));

// ---- A stand-in for the phone ----

const kept = new Map(), stored = new Map(), intents = new Map();
let offline = false, reloads = 0, failing = () => {};
process.on('unhandledRejection', (why) => failing(why));
const flat = (children) => children.flat(Infinity).filter((child) => child !== null && child !== undefined && child !== false);
const h = (type, props, ...children) => (typeof type === 'function'
  ? type({ ...props, children: flat(children) })
  : { type, props: props || {}, children: flat(children) });

/// Runs one of the script's files with nothing left over from the last time,
/// as a widget is, and answers with what it presented.
function run(file, { family = 'systemMedium', parameter = '', size = { width: 338, height: 158 }, query = {} } = {}) {
  return new Promise((resolve, reject) => {
    const loaded = {};
    const scripting = {
      ...Object.fromEntries(['VStack', 'HStack', 'ZStack', 'List', 'NavigationStack', 'Text', 'AccessoryWidgetBackground', 'Section', 'Spacer', 'Image', 'Link', 'Button'].map((n) => [n, n])),
      AppIntentProtocol: { AppIntent: 0 },
      AppIntentManager: { register: ({ name: called, perform }) => { intents.set(called, perform); return (params) => ({ name: called, params }); } },
      Widget: { family, displaySize: size, parameter, present: (view, policy) => resolve({ view, policy }), preview: async () => {}, reloadAll: () => { reloads += 1; } },
      Script: { queryParameters: query, exit: () => {} },
      Navigation: { useDismiss: () => () => {}, present: async ({ element }) => resolve({ view: element }) },
      useState: (initial) => [initial, () => {}],
    };
    const globals = {
      h, Script: scripting.Script,
      Keychain: { get: (k) => kept.get(k) ?? null, set: (k, v) => { kept.set(k, v); return true; }, remove: (k) => kept.delete(k) },
      Storage: { get: (k) => (stored.has(k) ? JSON.parse(stored.get(k)) : null), set: (k, v) => { stored.set(k, JSON.stringify(v)); return true; }, remove: (k) => stored.delete(k) },
      fetch: async (url, { timeout, ...init } = {}) => { if (offline) throw new TypeError('offline'); return fetch(url, init); },
    };
    const load = (path) => {
      const full = ['.tsx', '.ts'].map((e) => join(source, path + e)).find((f) => program.getSourceFile(f));
      if (loaded[full]) return loaded[full];
      const code = ts.transpileModule(readFileSync(full, 'utf8'), { compilerOptions: { ...options, noEmit: false, module: ts.ModuleKind.CommonJS } }).outputText;
      const exports = (loaded[full] = {});
      new Function('exports', 'require', ...Object.keys(globals), code)(
        exports, (id) => (id === 'scripting' ? scripting : load(id.replace('./', ''))), ...Object.values(globals));
      return exports;
    };
    failing = reject;
    load(file);
  });
}
const all = (node, type) => (typeof node === 'object' && node ? [...(node.type === type ? [node] : []), ...node.children.flatMap((c) => all(c, type))] : []);
const words = (node) => (typeof node === 'object' && node ? node.children.flatMap(words) : [String(node)]);
const say = (view) => words(view).join(' | ');
const pictures = {};
const draw = async (label, how) => {
  const { view, policy } = await run('widget', how);
  pictures[label] = { size: how.size ?? { width: 338, height: 158 }, family: how.family, view };
  return { view, policy };
};
const press = async (button) => { await intents.get(button.props.intent.name)(button.props.intent.params); };

// ---- Set up ----

let shown = await run('widget');
check('before it is connected it says how to be', say(shown.view).includes('Open Cadence in Scripting'), say(shown.view));
check('the link opens the script by its name', link.protocol === 'scripting:' && link.href.startsWith('scripting://run/Cadence?'), link.href);
const query = Object.fromEntries(link.searchParams);
shown = await run('index', { query });
check('pressing Connect connects it', say(shown.view).includes('Connected to localhost:8798') && kept.get('key')?.length > 40, say(shown.view));
const key = kept.get('key');
shown = await run('index', { query });
check('the same link again changes nothing', kept.get('key') === key && say(shown.view).includes('no longer does'), say(shown.view));
shown = await run('index', { query: { server: 'https://evil.example', code: 'x' } });
check('a link to somewhere else asks before letting go of this', kept.get('server') === base
  && all(shown.view, 'Button').some((b) => b.props.title === 'Connect to evil.example'), say(shown.view));
for (const server of ['http://localhost:8798', 'https://evil.example/path', 'javascript:alert(1)', 'https://a@evil.example']) {
  shown = await run('index', { query: { server, code: 'x' } });
  if (all(shown.view, 'Button').some((b) => /^Connect to/.test(b.props.title))) check('an address that is not one is ignored', false, server);
}

// ---- Drawn ----

const sizes = {
  systemSmall: { width: 158, height: 158 }, systemMedium: { width: 338, height: 158 }, systemLarge: { width: 338, height: 354 },
  accessoryRectangular: { width: 160, height: 72 }, accessoryCircular: { width: 72, height: 72 }, accessoryInline: { width: 234, height: 26 },
};
const today = list('today').count, upcoming = list('upcoming').count;
for (const [family, size] of Object.entries(sizes)) {
  const { view, policy } = await draw(family, { family, size });
  const count = ['systemMedium', 'systemLarge'].includes(family) ? upcoming : today;
  check(`${family} is drawn, with the number the sidebar has`, words(view).some((w) => w.includes(String(count))) && policy.date > Date.now(), say(view));
  const tall = all(view, 'HStack').reduce((sum, row) => sum + (row.props.frame?.height ?? 0), 0) + 28;
  if (family.startsWith('system')) check('  and no more rows than fit', all(view, 'Button').length > 2 && tall <= size.height, { tall, height: size.height });
}
shown = await draw('parameter', { family: 'systemLarge', size: sizes.systemLarge, parameter: ' Today ' });
check('Parameter chooses the list', words(shown.view)[0] === 'Today' && !say(shown.view).includes('Tomorrow'), say(shown.view));
shown = await run('widget', { family: 'systemLarge', size: { width: 338, height: 560 } });
check('the week has its days', ['Past Due', 'Today', 'Tomorrow'].every((d) => words(shown.view).includes(d)), say(shown.view));

// ---- Pressed ----

const row = (view, title) => all(view, 'HStack').find((r) => r.props.frame?.height === 24 && words(r).includes(title));
const dentist = 'Book the dentist';
await press(all(row(shown.view, dentist), 'Button')[0]);
check('a tick is done, and the widget drawn again', reloads > 0 && !JSON.stringify(list('today')).includes(dentist));
shown = await draw('ticked', { family: 'systemLarge', size: sizes.systemLarge });
check('it is still there, filled in', all(row(shown.view, dentist), 'Image')[0].props.systemName === 'checkmark.circle.fill', say(shown.view));
check('and the number went down', words(shown.view).includes(String(upcoming - 1)), say(shown.view));
await press(all(row(shown.view, dentist), 'Button')[0]);
check('pressed again, it is back', JSON.stringify(list('today')).includes(dentist));

const task = all(row(shown.view, dentist), 'Link')[0].props.url;
await page.goto(task);
await page.waitForFunction(() => document.querySelector('#app.detail-open'));
check('pressing its name opens that task', (await page.inputValue('.detail textarea, .detail input').catch(() => '')).includes(dentist)
  || (await page.textContent('.detail')).includes(dentist), task);
check('and leaves the address clean', page.url() === base + '/', page.url());

// ---- When things go wrong ----

offline = true;
shown = await draw('offline', { family: 'systemMedium', size: sizes.systemMedium });
check('with no network it shows the last it had, and from when', say(shown.view).includes('as of ') && all(shown.view, 'Button').length > 2, say(shown.view));
offline = false;

const ask = (path, init = {}) => fetch(base + path, { ...init, headers: { Authorization: 'Bearer ' + key, 'Content-Type': 'application/json', ...init.headers } });
for (const path of ['/api/state', '/api/version', '/api/sync?after=0', '/api/devices', '/js/core.js', '/mcp']) {
  const status = (await ask(path)).status;
  check(`its key does not open ${path}`, status === 401, status);
}
for (const path of ['/api/call', '/api/devices/add', '/api/widget/code', '/api/handoff', '/api/sync', '/mcp']) {
  const status = (await ask(path, { method: 'POST', body: '{}' })).status;
  check(`nor POST ${path}`, status === 401, status);
}
check('nor as a cookie', (await fetch(base + '/api/state', { headers: { Cookie: 'cadence_device=' + key } })).status === 401);

const everybody = JSON.parse(cadence('device', 'list', '--json'));
check('it is in the list of who is in', everybody.widgets.length === 1 && everybody.widgets[0].name === 'iPhone', everybody);
cadence('device', 'remove', everybody.widgets[0].id);
shown = await run('widget');
check('removed, it is out at once', say(shown.view).includes('Open Cadence in Scripting'), say(shown.view));

writeFileSync(process.env.CADENCE_SHOTS + '/widgets.json', JSON.stringify(pictures));
await browser.close();
front.close();
console.log(failed ? `${failed} failed` : 'All passed');
process.exit(failed ? 1 : 0);
