'use strict';

const { agentSkillsPlan } = require('../lib/agent-skills');

// Codex discovers skills under ~/.agents/skills/ and reads AGENTS.md from the
// repo root, but only its first 32 KiB. So the skills carry Draft, and AGENTS.md
// is a short pointer to them.
module.exports = {
  id: 'codex',
  label: 'OpenAI Codex',
  aliases: ['codex-cli'],
  defaultScope: 'project',

  plan(ctx) {
    return {
      ...agentSkillsPlan(ctx),
      done: 'Draft skills installed. Start a new Codex session, then ask for $draft-review.',
      notes: [
        'Commit AGENTS.md so your team knows the project uses Draft. Each person installs the skills once.',
        'Codex\'s default sandbox blocks the graph engine. Draft works without it; see "Graph features on Codex" in the README to turn it on.',
      ],
    };
  },
};
