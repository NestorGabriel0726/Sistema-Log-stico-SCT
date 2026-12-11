import {test} from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {fileURLToPath} from 'node:url';
import {dirname, join} from 'node:path';

const here = dirname(fileURLToPath(import.meta.url));
const root = join(here, '../..');
const historicalPath = join(here, 'r36e_web_simulation_test.mjs');
const historicalSrc = readFileSync(historicalPath, 'utf8');

// P4 single-source equivalence gate: the Beta branch must keep executing the
// original historical suite (see flutter.yml) and this file fails closed if
// that shared contract surface shrinks. No duplicated behavioral fork.
const requiredHistorical = [
  'R3.6-E worker accepts only fixed same-origin local message',
  'R3.6-E hosted page cannot register simulator',
  'R3.6-E loopback bridge narrow scope and unregister',
];

test('Beta preserves historical R3.6-E web simulation contracts as single source', () => {
  for (const name of requiredHistorical) {
    assert.ok(
      historicalSrc.includes(`test('${name}'`),
      `historical suite missing required contract: ${name}`,
    );
  }
  // Behavioral body must remain the direct file loaders (no Beta-only fork).
  assert.ok(historicalSrc.includes("readFileSync(new URL('../../web/sct-push-simulation/sw.js'"));
  assert.ok(historicalSrc.includes("readFileSync(new URL('../../web/sct_push_simulator.js'"));
  assert.equal(
    (historicalSrc.match(/\btest\(/g) || []).length,
    requiredHistorical.length,
    'historical suite test count drifted from required contracts',
  );
});

test('Beta index.html must not load Push simulator (operational page)', () => {
  const index = readFileSync(join(root, 'web/index.html'), 'utf8');
  assert.equal(index.includes('sct_push_simulator.js'), false);
});
