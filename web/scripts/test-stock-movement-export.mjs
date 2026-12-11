import assert from 'node:assert/strict';
import test from 'node:test';
import { allStockMovementExportColumns, buildAllStockMovementExportRows, formatIstDateTime } from '../src/staff/stockMovementExport.js';

test('export retains every movement and resolves disabled promoters and actors', () => {
  const movements = [
    { id: 'move-2', promoter_id: 'user-1', prize_id: 'prize-1', movement_type: 'award', qty: -1, on_hand_after: 9, spin_id: 'spin-2', performed_by: 'admin-1', reference: 'SPN-002', note: 'Handed over', created_at: '2026-01-01T00:00:00Z' },
    { id: 'move-1', promoter_id: 'user-2', prize_id: 'old-prize', movement_type: 'issue', qty: 5, on_hand_after: 5, spin_id: null, performed_by: null, reference: 'Kit #5', note: null, created_at: '2025-12-31T00:00:00Z' },
  ];
  const users = [
    { id: 'user-1', full_name: 'Former Promoter', login_id: '9000000001', role: 'promoter', is_active: false },
    { id: 'user-2', full_name: 'Current Promoter', login_id: '9000000002', role: 'promoter', is_active: true },
    { id: 'admin-1', full_name: 'Campaign Admin', login_id: 'admin', role: 'admin', is_active: true },
  ];
  const rows = buildAllStockMovementExportRows({
    movements,
    users,
    promoters: [{ user_id: 'user-1', promoter_code: 'PROMOTER-1' }],
    prizes: [{ id: 'prize-1', short_name: '₹5 Snack' }],
    marketForUser: (id) => id === 'user-1' ? 'Mumbai' : 'Pune',
  });

  assert.equal(rows.length, movements.length);
  assert.equal(rows[0].promoter_name, 'Former Promoter');
  assert.equal(rows[0].account_status, 'Disabled');
  assert.equal(rows[0].promoter_code, 'PROMOTER-1');
  assert.equal(rows[0].market, 'Mumbai');
  assert.equal(rows[0].prize, '₹5 Snack');
  assert.equal(rows[0].performed_by_name, 'Campaign Admin');
  assert.equal(rows[0].reference, 'SPN-002');
  assert.equal(rows[1].prize, 'old-prize');
  assert.equal(rows[1].performed_by_name, '');
});

test('export columns include user filters and movement audit fields', () => {
  const keys = allStockMovementExportColumns.map((column) => column.key);
  for (const key of ['promoter_name', 'promoter_code', 'login_id', 'market', 'date_time_ist', 'prize', 'movement_type', 'qty', 'on_hand_after', 'reference']) {
    assert.ok(keys.includes(key), `Missing export column: ${key}`);
  }
});

test('IST timestamp conversion is explicit and preserves invalid source text', () => {
  assert.match(formatIstDateTime('2026-01-01T00:00:00Z'), /2026/);
  assert.equal(formatIstDateTime('not-a-date'), 'not-a-date');
});
