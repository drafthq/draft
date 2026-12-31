'use strict';

const { agentSkillsPlan } = require('../lib/agent-skills');

// opencode discovers skills under ~/.agents/skills/ and reads AGENTS.md from the
// repo root.
module.exports = {
  id: 'opencode',
  label: 'opencode',
  aliases: ['open-code'],
  defaultScope: 'project',

  plan(ctx) {
    return {
      ...agentSkillsPlan(ctx),
      done: 'Draft skills installed. Start a new opencode session, then ask for draft-review.',
    };
  },
};
