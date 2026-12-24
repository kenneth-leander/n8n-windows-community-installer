// Which n8n was the last one to run on this data? Setup asks that before it starts an n8n on data that is there, because an
// older n8n must not run on the data of a newer one. This runs inside an image of n8n, and nothing can be changed:
//   docker run --rm -i --network none -v <volume>:<folder>:ro --entrypoint node <image> - <folder>/database.sqlite < data-version.js
// It prints one line:
//   3.6.8     the version. n8n writes it into the database when it starts (since 2.17.0).
//   2 or 1    older data, from an n8n v2 or an n8n v1
//   none      no data of n8n
// When it cannot read the data, it says why on the error output and ends with code 1.
const fs = require('fs');
const { createRequire } = require('module');

const place = process.argv[2];
// n8n v1 does not have this step in the list of the changes that were made to the database.
const stepOfN8n2 = 'ActivateExecuteWorkflowTriggerWorkflows1763048000000';

// SQLite keeps the newest changes in the file -wal and reads that with the help of the file -shm, or in -journal what has to
// be undone. It cannot make or change these files here, so then it gets a copy.
function open(sqlite, done) {
  const there = (end) => fs.existsSync(place + end);
  if (there('-journal') || (there('-wal') && !there('-shm'))) {
    const copy = '/tmp/database.sqlite';
    for (const end of ['', '-wal', '-journal']) if (there(end)) fs.copyFileSync(place + end, copy + end);
    return new sqlite.Database(copy, sqlite.OPEN_READWRITE, done);
  }
  const address = `file:${place}${there('-wal') ? '' : '?immutable=1'}`;
  return new sqlite.Database(address, sqlite.OPEN_READONLY | sqlite.OPEN_URI, done);
}

async function main() {
  if (!fs.existsSync(place)) return 'none';
  const n8n = createRequire('/usr/local/lib/node_modules/n8n/package.json');
  const sqlite = createRequire(n8n.resolve('@n8n/db'))('sqlite3');
  const data = await new Promise((resolve, reject) => {
    const opened = open(sqlite, (e) => (e ? reject(e) : resolve(opened)));
  });
  const ask = (sql) => new Promise((resolve, reject) => data.all(sql, (e, rows) => (e ? reject(e) : resolve(rows))));

  // A setting of n8n (DB_TABLE_PREFIX) puts something in front of the names of all tables.
  const tables = (await ask("SELECT name FROM sqlite_master WHERE type = 'table'")).map((row) => row.name);
  const steps = tables.find((name) => name.endsWith('migrations') && tables.includes(name.slice(0, -10) + 'workflow_entity'));
  if (!steps) return 'none';
  const prefix = steps.slice(0, -10);

  if (tables.includes(`${prefix}instance_version_history`)) {
    const [last] = await ask(`SELECT major, minor, patch FROM "${prefix}instance_version_history" ORDER BY id DESC LIMIT 1`);
    if (last) return `${last.major}.${last.minor}.${last.patch}`;
    // An n8n that made this table was cut off before it had started. Without a workflow and a saved password there is
    // nothing to lose yet.
    const [made] = await ask(`SELECT (SELECT count(*) FROM "${prefix}workflow_entity") + (SELECT count(*) FROM "${prefix}credentials_entity") AS n`);
    if (made.n === 0) return 'none';
  }
  const found = await ask(`SELECT name FROM "${steps}" WHERE name = '${stepOfN8n2}'`);
  return found.length ? '2' : '1';
}

main().then(
  (answer) => console.log(answer),
  (e) => {
    console.error(e.message);
    process.exitCode = 1;
  },
);
