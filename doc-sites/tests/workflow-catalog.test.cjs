const {test} = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const ts = require('typescript');

const root = path.resolve(__dirname, '..');

function loadSiteModule(file) {
  const source = fs.readFileSync(path.join(root, file), 'utf8');
  const compiled = ts.transpileModule(source, {compilerOptions: {module: ts.ModuleKind.CommonJS}}).outputText;
  const context = {exports: {}, require(name) {
    assert.equal(name, '@docusaurus/Translate');
    return {translate: ({message}) => message};
  }};
  vm.runInNewContext(compiled, context);
  return context.exports;
}

const {workflows} = loadSiteModule('src/components/GuideWorkspace/workflows.ts');

test('workflow exercises cover registered plugins and resolve both language references and example assets', () => {
  const plugins = Object.keys(JSON.parse(fs.readFileSync(path.join(root, '../hosts/catalog.json'))).plugins);
  assert.deepEqual([...new Set(Array.from(workflows, (w) => w.plugin))].sort(), plugins.sort());
  assert.equal(new Set(workflows.map((w) => w.id)).size, workflows.length);
  for (const workflow of workflows) {
    for (const field of ['title', 'summary', 'prompt', 'result', 'check', 'output']) {
      assert.ok(workflow[field]?.trim(), `${workflow.id}: missing ${field}`);
    }
    assert.ok(workflow.guide.startsWith('/docs/'));
    const [route, fragment] = workflow.guide.slice('/docs/'.length).split('#');
    const relative = route.replace(/\/$/, '');
    for (const locale of ['docs', 'i18n/ko/docusaurus-plugin-content-docs/current']) {
      // Docusaurus removes the duplicate terminal segment for commands/commands.
      const candidates = [relative + '.md', relative + '.mdx', `${relative}/${path.basename(relative)}.md`];
      const file = candidates.map((f) => path.join(root, locale, f)).find((f) => fs.existsSync(f));
      assert.ok(file, `${workflow.id}: ${locale}/${relative}`);
      if (fragment) assert.ok(fs.readFileSync(file, 'utf8').includes(`{#${fragment}}`), workflow.guide);
    }
    for (const asset of [workflow.image, workflow.demo].filter(Boolean)) {
      assert.ok(asset.startsWith('/img/') || asset.startsWith('/demos/'));
      assert.ok(fs.existsSync(path.join(root, 'static', asset)), asset);
    }
    if (workflow.demo) assert.ok(workflow.image, `${workflow.id}: preview needs a visible entry point`);
  }
});

test('source skills and commands have a hands-on workflow', () => {
  const pluginsRoot = path.resolve(root, '../plugins');
  const {plugins} = JSON.parse(fs.readFileSync(path.join(root, '../hosts/catalog.json')));
  const missing = [];
  for (const plugin of Object.keys(plugins)) {
    const entries = new Set();
    for (const workflow of workflows.filter((w) => w.plugin === plugin)) {
      // A multi-mode skill can appear as "co-agent review" or "co-agent:setup".
      const name = workflow.skill.split(':').at(-1);
      entries.add(name.split(' ')[0]);
    }
    for (const kind of ['skills', 'commands']) {
      const directory = path.join(pluginsRoot, plugin, kind);
      if (!fs.existsSync(directory)) continue;
      for (const item of fs.readdirSync(directory, {withFileTypes: true})) {
        const isEntry = kind === 'skills'
          ? item.isDirectory() && fs.existsSync(path.join(directory, item.name, 'SKILL.md'))
          : item.isFile() && item.name.endsWith('.md');
        if (isEntry && !entries.has(path.basename(item.name, '.md'))) {
          missing.push([plugin, kind, item.name].join('/'));
        }
      }
    }
  }
  assert.deepEqual(missing, []);
});

test('every public reference page is reachable from a sidebar', () => {
  const sidebars = loadSiteModule('sidebars.ts').default;
  const ids = new Set();
  function visit(items) {
    for (const item of items) {
      if (typeof item === 'string') ids.add(item);
      else if (item.type === 'category') visit(item.items);
      else if (item.type === 'doc') ids.add(item.id);
    }
  }
  Object.values(sidebars).forEach(visit);
  const files = fs.readdirSync(path.join(root, 'docs'), {recursive: true});
  const missing = files.filter((file) => /\.mdx?$/.test(file))
    .map((file) => file.split(path.sep).join('/').replace(/\.mdx?$/, ''))
    .filter((id) => !ids.has(id));
  assert.deepEqual(missing, []);
});
