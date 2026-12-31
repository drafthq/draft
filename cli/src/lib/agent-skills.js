'use strict';

const fs = require('fs');
const path = require('path');
const { asset } = require('./paths');
const fsx = require('./fsx');

// Skills link to ../../core/ and call scripts/tools/, so these ship beside skills/.
const RUNTIME = ['core', 'bin', 'scripts/tools', 'scripts/fetch-memory-engine.sh'];

// Install every skill as `draft-<name>`. Codex lists skills by name only, so a
// bare `review` or `init` says nothing about Draft and can clash with another
// pack. The folder is renamed too: hosts expect it to match the skill's name.
function installAgentSkills(root) {
  // Older versions put unprefixed skills directly in this Draft-owned folder.
  fs.rmSync(root, { recursive: true, force: true });
  for (const item of RUNTIME) {
    fs.cpSync(asset(item), path.join(root, item), { recursive: true });
  }
  for (const entry of fs.readdirSync(asset('skills'), { withFileTypes: true })) {
    if (!entry.isDirectory()) continue;
    const name = entry.name === 'draft' ? 'draft' : `draft-${entry.name}`;
    const dest = path.join(root, 'skills', name);
    fsx.copyTree(asset('skills', entry.name), dest);
    const file = path.join(dest, 'SKILL.md');
    fs.writeFileSync(file, fs.readFileSync(file, 'utf8').replace(/^name: .*$/m, `name: ${name}`));
  }
}

// The install plan Codex and opencode share: a short AGENTS.md pointer in the
// project, and the skills themselves in the folder both hosts scan.
function agentSkillsPlan(ctx) {
  const root = path.join(ctx.home, '.agents', 'skills', 'draft');
  const pointer = path.join(ctx.cwd, 'AGENTS.md');
  return {
    targetSummary: `${pointer} + ${root}`,
    actions: [
      {
        kind: 'copyFile',
        src: asset('integrations', 'agents', 'AGENTS.md'),
        dest: pointer,
        label: 'AGENTS.md',
        guard: true,
      },
      {
        kind: 'agentSkills',
        src: asset('skills'),
        dest: root,
        label: '~/.agents/skills/draft/',
      },
    ],
    graph: true,
    pluginRoot: root,
  };
}

module.exports = { agentSkillsPlan, installAgentSkills };
