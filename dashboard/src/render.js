'use strict';
/**
 * EJS renders the SHELL only — layout, filter bar, empty containers. No data
 * is ever baked into the HTML: the browser fetches it from /api/*.
 *
 * Precompiled once at module load so page loads never block the event loop on
 * synchronous `fs.readFileSync` or repeat template compilation.
 */
const fs = require('fs');
const path = require('path');
const ejs = require('ejs');
const cfg = require('./config');

const TEMPLATE = path.join(cfg.root, 'templates', 'layout.ejs');
const compiledShell = ejs.compile(fs.readFileSync(TEMPLATE, 'utf8'), { filename: TEMPLATE });

function shell(context = {}) {
  return compiledShell({
    title: context.title || 'DataDonor',
    generated: new Date().toISOString(),
    ...context,
  });
}

module.exports = { shell, TEMPLATE };
