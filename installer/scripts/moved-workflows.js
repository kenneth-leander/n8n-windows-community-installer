// The addresses and folders of this computer in the workflows that "Move to Docker" has migrated. Setup runs this inside the new container.
//
//   docker exec -i <container> node - <port that n8n had> [wsl] < moved-workflows.js
// finds them. It prints lines, with a tab between the parts of a line:
//   workflows=14      how many there are
//   credentials=6     how many credentials. n8n exports them encrypted, and only their IDs are read here
//   change <id> <workflow> <address> <new address> <A or B>      A: n8n opens this address itself. B: it is in another text
//   look <workflow> <kinds> <what it uses>                       what a person has to change. The kinds are file, folder (one that n8n
//                                                                watches) and command
//
// With the line  const chosen = [["<id>", "<address>", "<new address>"], ...];  in front of the script, it changes these addresses. n8n takes
// a workflow offline when it imports it, so each published one is changed and published again before the next one:
//   at=3 <how many> <workflow>        the workflow that is being changed
//   done <id> <workflow>              it has the new addresses, and it is published again when it was before
//   left <id> <workflow> <why>        it is as it was before
//   offline <id> <workflow> <why>     the same, but it is not published any more
// The last line about a workflow is the one that counts.
//
//   docker exec -i <container> node - finish < moved-workflows.js
// completes the workflow that such a run was changing when it was cut off, and prints one of these lines about it. The next change does that too,
// before it begins.
//
// When n8n does not export its workflows, all of them print problem=<why> and end with 1.
'use strict';
const { spawnSync } = require('node:child_process');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { isDeepStrictEqual } = require('node:util');

const [, , oldPort = '5678', system = ''] = process.argv;
const portInDocker = '5678';
const oneLine = (text) => String(text).replace(/\s+/g, ' ').trim();
const say = (...parts) => console.log(parts.map(oneLine).join('\t').trimEnd());
process.stdout.on('error', () => {});                      // when Setup is closed, the work goes on

// ---------------------------------------------------------------------------
// n8n's commands
// ---------------------------------------------------------------------------

const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'n8n-export-'));

// Runs one of them. It prints plain lines then, whatever log settings n8n has.
function n8n(...args) {
  const env = { ...process.env, N8N_LOG_OUTPUT: 'console', N8N_LOG_LEVEL: 'info', N8N_LOG_FORMAT: 'text' };
  const r = spawnSync('n8n', args, { encoding: 'utf8', maxBuffer: 2 ** 28, env });
  const lines = (text) => (text ?? '').split('\n').map(oneLine).filter((line) => line && !/^(?:at |\[license SDK\]|\[?\{)/.test(line));
  const said = [...lines(r.error?.message), ...lines(r.stderr), ...lines(r.stdout)];
  const refused = said.findIndex((line) => /^(?:Cannot|Republishing)\b/.test(line));
  const why = refused >= 0
    ? said.slice(refused).join(' ')
    : said.findLast((line) => /^(?:\w*Error: |Skipped workflow )/.test(line)) ?? said.at(-1) ??
      `n8n ${args[0]} ${r.signal ? `was terminated (${r.signal})` : `failed with exit code ${r.status}`}`;
  return { ok: r.status === 0, out: r.stdout ?? '', said, why: why.replace(/^Error: /, '') };
}

function exported(...which) {
  const file = path.join(dir, 'export.json');
  fs.rmSync(file, { force: true });
  const r = n8n('export:workflow', ...which, `--output=${file}`);
  if (r.ok && fs.existsSync(file)) return JSON.parse(fs.readFileSync(file, 'utf8'));
  if (r.said.some((line) => /^No (?:workflows|published version)\b.*\bfound\b/.test(line))) return [];
  throw new Error(r.why);
}

// The workflows, each with its published version when that is another one than the draft.
function read(which) {
  const drafts = exported(which);
  const differs = (draft) => Boolean(draft.activeVersionId) && draft.activeVersionId !== draft.versionId;
  const published = new Map((drafts.some(differs) ? exported(which, '--published') : []).map((workflow) => [workflow.id, workflow]));
  return drafts
    .map((draft) => ({ id: String(draft.id), name: draft.name, draft, published: differs(draft) ? published.get(draft.id) : undefined }))
    .sort((a, b) => String(a.name).localeCompare(String(b.name)));
}

// The IDs of the credentials. What n8n prints about them stays in here: it is neither in a file nor in a message.
function credentialIds() {
  const r = n8n('export:credentials', '--all');
  const list = r.out.split('\n').find((line) => line.startsWith('[{'));
  if (!list && r.said.some((line) => /^No credentials found\b/.test(line))) return new Set();
  if (!list) throw new Error(r.why);
  try {
    return new Set(JSON.parse(list).map((credential) => credential.id));
  } catch {
    throw new Error('n8n export:credentials did not return a complete list');
  }
}

// How many of these workflows n8n has taken. (What n8n itself keeps in a workflow while it runs is newer in its database than in here.)
function imported(workflows) {
  const file = path.join(dir, 'import.json');
  fs.writeFileSync(file, JSON.stringify(workflows.map(({ staticData, ...workflow }) => workflow)));
  const r = n8n('import:workflow', `--input=${file}`);
  const count = Number(/^Successfully imported (\d+) workflow/m.exec(r.out)?.[1] ?? 0);
  return { count, why: count === workflows.length ? '' : r.why };
}

// ---------------------------------------------------------------------------
// What the workflows name of this computer
// ---------------------------------------------------------------------------

// A \ stands twice in the text of a program and in JSON.
const address = /(?<![\w.-])(?:([a-z][a-z0-9+.-]*):\/\/)?(?:[^\s\/@"'`]+@)?(localhost|127(?:\.\d{1,3}){3}|\[::1\])(?::(\d+))?(?![\w-]|\.\w)/gi;
const windowsPath = /(?<![\w\\\/.])[a-z]:(?:\\|\/(?!\/))[^\r\n"'`<>|]*|(?<![\w\\\/])(?:\\\\[\w.-]{2,}\\(?!\\)|\\{4}[\w.-]{2,}\\\\(?!\\))[^\r\n"'`<>|]+/gi;
const linuxPath = /(?<![\w.\/:}-])\/(?:home|mnt)\/(?!node\/)[^\s"'`<>|,;)]*/g;

// The parameters with an address, from n8n's list of all nodes (n8n export:nodes). These n8n opens itself: the first ones only as a parameter
// of the node, not inside another one, where a name like "url" stands for much more.
const opened = new RegExp('^(?:url|endpoint|endpointUrl|sseEndpoint|host|apiUrl|feedUrl|schemaRegistryUrl|fileUrl|' +
  '(?:image|document|attachments|audio|video)Urls|sourceRepository)$');
const openedInside = /^(?:baseURL|endpointUrl|nextURL|proxy|proxy_grpc|targetRepository|jsCode|pythonCode|functionCode)$/;
// These a web browser opens, and there localhost is this computer as before. So is the "url" of a button or a link in a message.
const browser = /^(?:redirectUrl|redirectURL|successRedirectionURL|failureRedirectionURL|clickUrl|intentUrl|browser_url|cachedResultUrl)$/;
const messenger = /^(?:slack|telegram|discord|mattermost|twist|ciscoWebex|pushover|whatsApp)(?:HitlTool|Tool)?$/;

const typeOf = (node) => String(node.type).replace(/^.*\./, '');

// Gives every text in the parameters of a node to use(text, name, depth), with the name of its parameter, and returns the parameters with what
// that returns. The value of a list or a resource locator has the name of its parameter.
function withTexts(value, use, name = '', depth = 0) {
  if (typeof value === 'string') return use(value, name, depth);
  if (Array.isArray(value)) return value.map((item) => withTexts(item, use, name, depth));
  if (!value || typeof value !== 'object') return value;
  return Object.fromEntries(Object.entries(value).map(([key, item]) =>
    [key, value.__rl && key === 'value' ? withTexts(item, use, name, depth) : withTexts(item, use, key, depth + 1)]));
}

// Returns the workflow with the addresses that wants(address, new address, class) says yes to changed.
function withAddresses(workflow, wants) {
  const nodes = (workflow.nodes ?? []).map((node) => {
    const type = typeOf(node);
    if (['stickyNote', 'executeCommand', 'localFileTrigger'].includes(type)) return node;
    const parameters = withTexts(node.parameters, (text, name, depth) => {
      if (browser.test(name) || (name === 'url' && messenger.test(type))) return text;
      const kind = openedInside.test(name) || (depth === 1 && opened.test(name)) || type === 'code' ? 'A' : 'B';
      return text.replace(address, (found, protocol, host, port) => {
        const isN8n = (port ?? { http: '80', ws: '80', https: '443', wss: '443' }[protocol?.toLowerCase()]) === oldPort;
        // Code runs in the container of the task runner, where localhost is not n8n. What n8n does for it (this.helpers) runs in n8n's own
        // container.
        const outside = name === 'pythonCode' || (name === 'jsCode' && /\brequire\s*\(|\bimport\b/.test(text));
        if (isN8n && !outside && oldPort === portInDocker) return found;
        // The name of n8n in compose.yml works in both containers. With localhost, a later change would take n8n for another program that had
        // port 5678 on this computer.
        const place = isN8n ? `n8n:${portInDocker}` : `host.docker.internal${port ? `:${port}` : ''}`;
        const old = `${host}${port ? `:${port}` : ''}`;
        const before = protocol ? `${protocol}://` : '';
        return wants(before + old, before + place, kind) ? found.slice(0, found.length - old.length) + place : found;
      });
    });
    return { ...node, parameters };
  });
  return { ...workflow, nodes };
}

function lookAt({ id, name, draft, published }) {
  const changes = new Map();
  const kinds = new Set();
  const uses = new Set();
  const add = (kind, use) => { kinds.add(kind); uses.add(oneLine(use)); };
  for (const workflow of [draft, published].filter(Boolean)) {
    withAddresses(workflow, (from, to, kind) => {
      const key = `${from}\t${to}`;
      if (kind === 'A' || !changes.has(key)) changes.set(key, kind);
    });
    for (const node of workflow.nodes ?? []) {
      const type = typeOf(node);
      if (type === 'stickyNote') continue;
      // (There can be a password in a command, so it is not written down.)
      if (type === 'executeCommand') { add('command', `command (${node.name})`); continue; }
      if (type === 'localFileTrigger') { add('folder', node.parameters?.path ?? node.name); continue; }
      withTexts(node.parameters, (text) => {
        for (const [found] of text.matchAll(windowsPath)) add('file', /^(?:[a-z]:|\\\\)\\\\/i.test(found) ? found.replaceAll('\\\\', '\\') : found);
        if (system === 'wsl') for (const [found] of text.matchAll(linuxPath)) add('file', found);
      });
    }
  }
  for (const [change, kind] of changes) say('change', encodeURIComponent(id), name, ...change.split('\t'), kind);
  if (kinds.size) say('look', name, [...kinds].join(' '), [...uses].join(', '));
}

// ---------------------------------------------------------------------------
// Changing them
// ---------------------------------------------------------------------------

// What a cut-off leaves behind: the content before and after of the one workflow that was being changed.
const stateFile = path.join(process.env.N8N_USER_FOLDER || os.homedir(), '.n8n', 'n8n-setup-addresses.json');

// Writes the content of a workflow and publishes it. It has the draft, and when the published version is another one, either that too or the
// ID of the one that is there already.
function write({ id, draft, published, versionId }) {
  let version = versionId;
  if (published) {
    const { why } = imported([published]);
    if (why) throw new Error(why);
    version = exported(`--id=${id}`)[0].versionId;
  }
  const { why } = imported([draft]);
  if (why) throw new Error(why);
  const r = n8n('publish:workflow', `--id=${id}`, ...(version ? [`--versionId=${version}`] : []));
  if (!r.ok) throw new Error(r.why);
}

// Writes the new content. When n8n does not publish it, the earlier one comes back. Returns the line about it.
function writeOrUndo({ id, name, before, after }) {
  let result = ['done', id, name];
  try {
    write(after);
  } catch (error) {
    try {
      write(before);
      result = ['left', id, name, error.message];
    } catch (again) {
      result = ['offline', id, name, again.message];
    }
  }
  fs.rmSync(stateFile, { force: true });
  return result;
}

function change(chosen) {
  const wanted = new Map();
  for (const [id, from, to] of chosen) {
    const key = decodeURIComponent(id);
    wanted.set(key, (wanted.get(key) ?? new Set()).add(`${from}\t${to}`));
  }
  // A workflow with its new addresses, or undefined when it has none of the old ones.
  const changed = (workflow) => {
    let any = false;
    const result = workflow && withAddresses(workflow, (from, to) => {
      const wants = wanted.get(String(workflow.id)).has(`${from}\t${to}`);
      any ||= wants;
      return wants;
    });
    return any ? result : undefined;
  };
  const results = new Map();
  const report = (kind, id, name, why = '') => {
    results.set(id, { kind, why });
    say(kind, encodeURIComponent(id), name, why);
  };

  const all = read('--all').filter(({ id }) => wanted.has(id));
  const drafts = all.filter(({ draft }) => !draft.activeVersionId);
  const live = all.filter(({ draft }) => draft.activeVersionId);
  if (drafts.length) {
    say('at=1', all.length, drafts[0].name);
    const next = drafts.map((workflow) => ({ ...workflow, draft: changed(workflow.draft) }));
    const contents = next.filter(({ draft }) => draft).map(({ draft }) => draft);
    // When n8n refuses one of them, each is imported alone, to know which.
    const together = !contents.length || imported(contents).why === '';
    for (const { id, name, draft } of next) {
      const why = together || !draft ? '' : imported([draft]).why;
      report(why ? 'left' : 'done', id, name, why);
    }
  }
  const keys = live.length ? credentialIds() : new Set();
  for (const [i, { id, name }] of live.entries()) {
    say(`at=${drafts.length + i + 1}`, all.length, name);
    report(...changeOne(id, name, changed, keys));
  }

  // What n8n has now is what counts.
  for (const { id, name, draft, published } of read('--all')) {
    if (!results.has(id)) continue;
    const { kind, why } = results.get(id);
    const isOffline = !draft.activeVersionId && live.some((workflow) => workflow.id === id);
    const actual = isOffline ? 'offline' : changed(draft) || changed(published) ? 'left' : 'done';
    if (actual !== kind) report(actual, id, name, why);
  }
}

// Changes a workflow that is published. Everything that would make n8n refuse to publish it again is looked for before it goes offline.
function changeOne(id, name, changed, keys) {
  const [now] = read(`--id=${id}`);                        // somebody can have changed it in n8n since
  if (!now) return ['done', id, name];
  const { draft, published } = now;
  if (!changed(draft) && !changed(published)) return ['done', id, name];
  if (!draft.activeVersionId) {
    const { why } = imported([changed(draft)]);
    return [why ? 'left' : 'done', id, name, why];
  }
  const differs = draft.activeVersionId !== draft.versionId;
  if (differs && !published) return ['left', id, name, 'No published version found.'];

  const gone = (published ?? draft).nodes.filter((node) => !node.disabled).flatMap((node) => Object.values(node.credentials ?? {}))
    .find((credential) => credential.id && !keys.has(credential.id));
  if (gone) return ['left', id, name, `The credential "${gone.name}" no longer exists.`];
  const check = n8n('publish:workflow', `--id=${id}`, `--versionId=${draft.activeVersionId}`);
  // (Without its publication service n8n cannot do that, and says so.)
  if (!check.ok && !/^Republishing\b.*\bnot supported\b/.test(check.why)) return ['left', id, name, check.why];

  const versionId = differs ? draft.activeVersionId : undefined;
  const work = {
    id, name,
    before: { id, draft, versionId },
    after: { id, draft: changed(draft) ?? draft, published: changed(published), versionId },
  };
  fs.writeFileSync(stateFile, JSON.stringify(work), { mode: 0o600, flush: true });
  return writeOrUndo(work);
}

function finish() {
  let work;
  try {
    work = JSON.parse(fs.readFileSync(stateFile, 'utf8'));
  } catch {
    // There is none, or writing it was cut off, before anything was changed.
    fs.rmSync(stateFile, { force: true });
    return;
  }
  const { id, name, before, after } = work;
  const [now] = read(`--id=${id}`);
  const report = (kind, ...rest) => say(kind, encodeURIComponent(id), name, ...rest);
  const has = (content) => Boolean(content) && isDeepStrictEqual([content.nodes, content.connections], [now.draft.nodes, now.draft.connections]);
  if (now && now.draft.activeVersionId && has(after.draft)) report('done');
  else if (now && [before.draft, after.draft, after.published].some(has)) {
    const [kind, , , why] = writeOrUndo(work);
    report(kind, why ?? '');
  } else if (now && !now.draft.activeVersionId) report('offline', '');            // somebody has changed it since, so it stays as it is
  fs.rmSync(stateFile, { force: true });
}

// ---------------------------------------------------------------------------

try {
  if (typeof chosen !== 'undefined') {
    finish();
    change(chosen);
  } else if (oldPort === 'finish') finish();
  else {
    const workflows = read('--all');
    say(`workflows=${workflows.length}`);
    say(`credentials=${credentialIds().size}`);
    workflows.forEach(lookAt);
  }
} catch (error) {
  say(`problem=${error.message}`);
  process.exitCode = 1;
} finally {
  fs.rmSync(dir, { recursive: true, force: true });
}
