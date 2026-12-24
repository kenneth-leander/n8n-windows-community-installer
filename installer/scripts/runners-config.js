// Prints the settings file of n8n's container for Code nodes, changed so that .env says which modules Code nodes may use.
// In the file that n8n ships, these are fixed.
//
// It runs in that container:  docker run --rm -i --network none --entrypoint node <image> - < runners-config.js
// Exit code 3: a name is not where it was, so the file is printed just as n8n made it.
const text = require('fs').readFileSync('/etc/n8n-task-runners.json', 'utf8');
const config = JSON.parse(text);
const names = ['NODE_FUNCTION_ALLOW_BUILTIN', 'NODE_FUNCTION_ALLOW_EXTERNAL', 'N8N_RUNNERS_STDLIB_ALLOW', 'N8N_RUNNERS_EXTERNAL_ALLOW'];

const missing = names.filter((name) => {
  const runner = (config['task-runners'] || []).find((r) => r['env-overrides'] && name in r['env-overrides']);
  if (!runner) return true;
  delete runner['env-overrides'][name];     // the value that n8n fixed
  runner['allowed-env'].push(name);         // the settings that reach the program that runs the code
  return false;
});

if (missing.length) {
  process.stdout.write(text);
  console.error(`Settings not found in n8n-task-runners.json: ${missing.join(', ')}. The file is used without changes.`);
  process.exitCode = 3;
} else {
  process.stdout.write(JSON.stringify(config, null, '\t') + '\n');
}
