import assert from 'node:assert/strict';
import { buildVersion10Mix, VERSION10_PRIZES, VERSION10_TARGET_AVG_COST } from '../src/lib/version10Mix.js';

function codesForMask(mask) {
  return VERSION10_PRIZES.filter((_, index) => (mask & (1 << index)) !== 0).map((prize) => prize.code);
}

for (let mask = 0; mask < (1 << VERSION10_PRIZES.length); mask += 1) {
  const available = codesForMask(mask);
  const mix = buildVersion10Mix(available);
  if (available.length === 0) {
    assert.deepEqual(mix.rows, [], 'zero-stock users must have no prize candidates');
    continue;
  }
  assert.equal(mix.rows.length, available.length, `mask ${mask}: every in-stock prize remains eligible`);
  assert.ok(mix.rows.every((row) => available.includes(row.code)), `mask ${mask}: no out-of-stock prize can be awarded`);
  assert.ok(mix.rows.every((row) => row.pct > 0), `mask ${mask}: each in-stock prize retains a positive chance`);
  assert.ok(Math.abs(mix.rows.reduce((sum, row) => sum + row.pct, 0) - 100) < 1e-7, `mask ${mask}: weights sum to 100%`);
  if (!mix.forcedOverTarget) {
    assert.ok(mix.expectedCost <= VERSION10_TARGET_AVG_COST + 1e-7, `mask ${mask}: feasible mix is at or below target`);
  }
}

const allFive = buildVersion10Mix(VERSION10_PRIZES.map((prize) => prize.code));
assert.ok(Math.abs(allFive.expectedCost - 78.75) < 1e-8);
assert.ok(!allFive.forcedOverTarget);

const snacksOnly = buildVersion10Mix(['SNACK5', 'SNACK10']);
assert.ok(Math.abs(snacksOnly.rows.find((row) => row.code === 'SNACK5').pct - (65 / 90 * 100)) < 1e-8);
assert.ok(Math.abs(snacksOnly.rows.find((row) => row.code === 'SNACK10').pct - (25 / 90 * 100)) < 1e-8);

const speakerOnly = buildVersion10Mix(['SPEAKER']);
assert.equal(speakerOnly.rows[0].pct, 100);
assert.equal(speakerOnly.expectedCost, 200);
assert.ok(speakerOnly.forcedOverTarget, 'single-speaker stock is an unavoidable target exception');

const shadesSpeaker = buildVersion10Mix(['SHADES', 'SPEAKER']);
assert.ok(shadesSpeaker.forcedOverTarget, 'shades plus speaker cannot meet ₹78.75 because shades alone costs ₹100');

const dareSpeaker = buildVersion10Mix(['RIODARE', 'SPEAKER']);
assert.ok(Math.abs(dareSpeaker.expectedCost - VERSION10_TARGET_AVG_COST) < 1e-7);

console.log(`PASS: all ${2 ** VERSION10_PRIZES.length} stock masks, stock gating, normalized weights and expected-cost constraints`);
console.log(`All-five: ₹${allFive.expectedCost.toFixed(2)} | snacks-only: ₹${snacksOnly.expectedCost.toFixed(2)} | dare+speaker: ₹${dareSpeaker.expectedCost.toFixed(2)} | forced over-target masks: ${Array.from({ length: 31 }, (_, index) => index + 1).filter((mask) => buildVersion10Mix(codesForMask(mask)).forcedOverTarget).length}`);
