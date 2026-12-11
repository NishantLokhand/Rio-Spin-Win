import React, { useMemo, useState } from 'react';
import { rpc, selectAll, selectPage, friendly } from '../lib/api.js';
import { exportXLSX } from '../lib/exporter.js';
import { istToday } from '../lib/store.js';
import ZeroSpinDownload from './ZeroSpinDownload.jsx';
import { loadReportMarketLookup } from '../lib/reportMarketData.js';
import { useAsync, Panel, Loading, DataTable, Modal, Field, Badge, fmt } from './ui.jsx';
import { allStockMovementExportColumns, buildAllStockMovementExportRows, formatIstDateTime } from './stockMovementExport.js';

const inventoryLogExportColumns = [
  { key: 'movement_id', label: 'Movement ID' }, { key: 'promoter_name', label: 'Promoter' },
  { key: 'market', label: 'Market' }, { key: 'date_time_ist', label: 'Date/time (IST)' },
  { key: 'date_time_utc', label: 'Date/time (UTC)' }, { key: 'prize', label: 'Prize' },
  { key: 'movement_type', label: 'Type' }, { key: 'qty', label: 'Qty' },
  { key: 'on_hand_after', label: 'Stock after' }, { key: 'spin_id', label: 'Spin ID' },
  { key: 'performed_by', label: 'Performed by (user ID)' }, { key: 'reference', label: 'Ref' },
  { key: 'note', label: 'Note' },
];

export default function Promoters({ data }) {
  const today = istToday();
  const movementMonths = Array.from({ length: 12 }, (_, index) => {
    const date = new Date(`${today.slice(0, 7)}-01T12:00:00+05:30`);
    date.setMonth(date.getMonth() - index);
    const key = new Intl.DateTimeFormat('en-CA', { timeZone: 'Asia/Kolkata', year: 'numeric', month: '2-digit' }).format(date);
    return { key, label: new Intl.DateTimeFormat('en-IN', { timeZone: 'Asia/Kolkata', month: 'long', year: 'numeric' }).format(date) };
  });
  const st = useAsync(async () => {
    const [promoters, users, inv, sessions, pending, activity, configItems, market] = await Promise.all([
      selectAll('promoters', '*'),
      // Historical data stays queryable elsewhere, but inactive/deleted users
      // must not appear in the live stock management roster.
      selectAll('app_users', 'id,full_name,login_id,is_active,role', (q) => q.eq('role', 'promoter').eq('is_active', true).order('full_name')),
      selectAll('promoter_inventory', '*'),
      selectAll('promoter_sessions', '*', (q) => q.eq('work_date', today)),
      selectAll('spins', 'id,spin_code,promoter_id,prize_name,created_at,sale_id', (q) => q.eq('redemption_status', 'pending')),
      rpc('report_summary', { p_group: 'promoter', p_filters: { date_from: today, date_to: today } }),
      selectAll('prize_config_items', 'config_id,prize_id,quantity,prize_configs!inner(is_active,state_id)', (q) => q.eq('prize_configs.is_active', true)),
      loadReportMarketLookup(),
    ]);
    return { promoters, users, inv, sessions, pending, activity, configItems, market };
  }, []);
  const [modal, setModal] = useState(null);
  const [stockExportBusy, setStockExportBusy] = useState(false);
  const [movementExportBusy, setMovementExportBusy] = useState(false);
  const [movementExportMessage, setMovementExportMessage] = useState('');
  const [movementMonth, setMovementMonth] = useState(movementMonths[0].key);
  const prizes = data.masters.prizes;
  const users = Object.fromEntries((st.data?.users || data.promoters).map((u) => [u.id, u]));
  const outlets = Object.fromEntries(data.outletsFull.map((o) => [o.id, o]));

  const rows = useMemo(() => {
    if (!st.data) return [];
    const { promoters, inv, sessions, pending, activity } = st.data;
    const promoterProfiles = Object.fromEntries(promoters.map((p) => [p.user_id, p]));
    return Object.values(users).filter((u) => u.role === 'promoter').map((u) => {
      const p = promoterProfiles[u.id] || {};
      const s = sessions.find((x) => x.promoter_id === u.id);
      const stock = Object.fromEntries(prizes.map((pr) => {
        const i = inv.find((x) => x.promoter_id === u.id && x.prize_id === pr.id);
        return [pr.id, i ? i.on_hand : 0];
      }));
      const activityUserId = p.user_id || u.id;
      const userActivity = activity.find((x) => x.key === activityUserId) || {};
      return { id: u.id, name: u.full_name, code: p.promoter_code || `PROMOTER-${u.id.slice(0, 8)}`, type: p.promoter_type || 'temporary', active: u.is_active,
        market: st.data.market(u.id, { ...u, ...p }), outlet: s ? outlets[s.outlet_id]?.name : null, spins: userActivity.spins || 0, cost: userActivity.giveaway_cost || 0, avg: userActivity.avg_cost,
        pending: pending.filter((x) => x.promoter_id === u.id), stock };
    });
  }, [st.data, prizes, users, outlets]);

  const stockExportColumns = useMemo(() => [
    { key: 'promoter', label: 'Promoter' }, { key: 'promoter_code', label: 'User code' },
    { key: 'login_id', label: 'Login ID' }, { key: 'type', label: 'Account type' },
    { key: 'account_status', label: 'Account status' }, { key: 'market', label: 'Market' },
    { key: 'current_outlet', label: 'Current outlet' }, { key: 'spins_today', label: 'Spins today' },
    { key: 'giveaway_cost_today', label: 'Giveaway cost today' },
    { key: 'pending_handovers', label: 'Pending handovers' },
    ...prizes.flatMap((pr) => [
      { key: `on_hand_${pr.id}`, label: `${pr.short_name} — on hand` },
      { key: `reserved_${pr.id}`, label: `${pr.short_name} — reserved` },
      { key: `available_${pr.id}`, label: `${pr.short_name} — available` },
    ]),
  ], [prizes]);

  const stockExportRows = useMemo(() => {
    if (!st.data) return [];
    const inventory = new Map(st.data.inv.map((item) => [`${item.promoter_id}:${item.prize_id}`, item]));
    return rows.map((r) => {
      const user = users[r.id] || {};
      const out = {
        promoter: r.name, promoter_code: r.code, login_id: user.login_id || '', type: r.type,
        account_status: user.is_active === false ? 'Disabled' : 'Active', market: r.market,
        current_outlet: r.outlet || '', spins_today: r.spins, giveaway_cost_today: r.cost,
        pending_handovers: r.pending.length,
      };
      for (const prize of prizes) {
        const balance = inventory.get(`${r.id}:${prize.id}`);
        const onHand = Number(balance?.on_hand || 0);
        const reserved = Number(balance?.reserved || 0);
        out[`on_hand_${prize.id}`] = onHand;
        out[`reserved_${prize.id}`] = reserved;
        out[`available_${prize.id}`] = Math.max(0, onHand - reserved);
      }
      return out;
    });
  }, [st.data, rows, users, prizes]);

  async function downloadAllStock() {
    if (stockExportBusy || !stockExportRows.length) return;
    setStockExportBusy(true);
    try { await exportXLSX(stockExportRows, stockExportColumns, `all_promoters_stock_${today}`); }
    finally { setStockExportBusy(false); }
  }

  async function downloadStockMovements(month) {
    if (movementExportBusy) return;
    const selectedMonth = movementMonths.find((item) => item.key === month);
    if (!selectedMonth) return;
    setMovementExportBusy(true);
    setMovementExportMessage(`Loading ${selectedMonth.label} stock logs…`);
    try {
      const [year, monthNumber] = month.split('-').map(Number);
      const start = new Date(Date.UTC(year, monthNumber - 1, 1) - (5.5 * 60 * 60 * 1000));
      const end = new Date(Date.UTC(year, monthNumber, 1) - (5.5 * 60 * 60 * 1000));
      const pageSize = 1000;
      const movements = [];
      let lastMovement = null;
      for (;;) {
        const page = await selectPage(
          'inventory_movements',
          'id,promoter_id,prize_id,movement_type,qty,on_hand_after,spin_id,performed_by,reference,note,created_at',
          (q) => {
            let query = q.gte('created_at', start.toISOString()).lt('created_at', end.toISOString());
            if (lastMovement) {
              query = query.or(`created_at.gt.${lastMovement.created_at},and(created_at.eq.${lastMovement.created_at},id.gt.${lastMovement.id})`);
            }
            return query.order('created_at', { ascending: true }).order('id', { ascending: true }).limit(pageSize);
          },
        );
        movements.push(...page);
        setMovementExportMessage(`Loaded ${fmt.num(movements.length)} ${selectedMonth.label} stock log rows…`);
        if (page.length < pageSize) break;
        lastMovement = page[page.length - 1];
      }
      const allUsers = await selectAll('app_users', 'id,full_name,login_id,role,is_active');
      const exportRows = buildAllStockMovementExportRows({
        movements, users: allUsers, promoters: st.data.promoters, prizes,
        marketForUser: st.data.market,
      });
      if (!exportRows.length) {
        setMovementExportMessage(`No stock movement records were found for ${selectedMonth.label}.`);
        return;
      }
      await exportXLSX(exportRows, allStockMovementExportColumns, `stock_movement_logs_${month}`);
      setMovementExportMessage(`Downloaded ${fmt.num(exportRows.length)} stock movement records for ${selectedMonth.label}.`);
    } catch (error) {
      setMovementExportMessage(`Could not download stock movement logs: ${friendly(error)}`);
    } finally {
      setMovementExportBusy(false);
    }
  }

  if (!st.data) return <div className="s-page"><Loading state={st} /></div>;
  const defaultKit = Object.fromEntries(st.data.configItems.filter((c) => !c.prize_configs.state_id).map((c) => [c.prize_id, c.quantity]));

  return (
    <div className="s-page">
      <Panel title={`Promoters — today ${fmt.date(today)}`} actions={<div className="row-actions">
        <ZeroSpinDownload users={st.data.users} dates={{ date_from: today, date_to: today }} snapshot={st.data} />
        <button className="s-btn sm" disabled={stockExportBusy || !stockExportRows.length} onClick={downloadAllStock}>
          {stockExportBusy ? 'Preparing stock Excel…' : 'Download all promoters’ stock'}
        </button>
        <select aria-label="Choose stock log month" value={movementMonth} disabled={movementExportBusy} onChange={(event) => setMovementMonth(event.target.value)}>
          {movementMonths.map((month) => <option key={month.key} value={month.key}>{month.label}</option>)}
        </select>
        <button className="s-btn ghost sm" disabled={movementExportBusy} onClick={() => downloadStockMovements(movementMonth)}>
          {movementExportBusy ? 'Loading month…' : `Download ${movementMonths.find((month) => month.key === movementMonth)?.label} logs`}
        </button>
        <button className="s-btn ghost sm" onClick={st.reload}>↻ Refresh</button></div>}>
        {movementExportMessage && <p className={movementExportMessage.startsWith('Could not') ? 's-err' : 'muted'} role="status">{movementExportMessage}</p>}
        <DataTable rows={rows} exportName="promoter_stock" exportRows={stockExportRows} exportColumns={stockExportColumns} columns={[
          { key: 'name', label: 'Promoter', render: (r) => <><b>{r.name}</b><br /><small className="muted">{r.code} · {r.type}</small>{!r.active && <> <Badge tone="red">disabled</Badge></>}</> },
          { key: 'market', label: 'Market' },
          { key: 'outlet', label: 'Current outlet', fmt: (v) => v || <span className="muted">not started</span> },
          { key: 'spins', label: 'Spins today', align: 'r' },
          { key: 'cost', label: 'Cost', align: 'r', fmt: fmt.inr },
          ...prizes.map((pr) => ({ key: `stock_${pr.id}`, label: pr.short_name, align: 'r', noExport: true,
            render: (r) => <span className={r.stock[pr.id] <= 1 ? 'txt-bad' : ''}>{r.stock[pr.id]}</span> })),
          { key: 'pending', label: 'Pending', noExport: true, render: (r) => r.pending.length
              ? <button className="s-btn sm warn" onClick={() => setModal({ kind: 'pending', row: r })}>{r.pending.length} pending</button> : '—' },
          { key: 'act', label: '', noExport: true, render: (r) => (
            <div className="row-actions">
              <button className="s-btn sm" onClick={() => setModal({ kind: 'stock', row: r })}>Stock</button>
              <button className="s-btn ghost sm" onClick={() => setModal({ kind: 'log', row: r })}>Log</button>
              <button className="s-btn ghost sm" onClick={() => setModal({ kind: 'flag', row: r })}>Flag</button>
            </div>) },
        ]} />
      </Panel>

      {modal?.kind === 'stock' && <StockModal row={modal.row} prizes={prizes} kit={defaultKit} role={data.role}
        onClose={(changed) => { setModal(null); if (changed) st.reload(); }} />}
      {modal?.kind === 'log' && <LogModal row={modal.row} prizes={prizes} onClose={() => setModal(null)} />}
      {modal?.kind === 'pending' && <PendingModal row={modal.row} onClose={(c) => { setModal(null); if (c) st.reload(); }} />}
      {modal?.kind === 'flag' && <FlagModal row={modal.row} onClose={() => setModal(null)} />}
    </div>
  );
}

function StockModal({ row, prizes, kit, role, onClose }) {
  const [type, setType] = useState('issue');
  const [qty, setQty] = useState({});
  const [note, setNote] = useState('');
  const [busy, setBusy] = useState(false);
  const [err, setErr] = useState('');

  async function save() {
    setBusy(true); setErr('');
    try {
      const items = Object.entries(qty).filter(([, v]) => Number(v));
      if (!items.length) throw new Error('Enter at least one quantity');
      for (const [prize, v] of items) {
        await rpc('adjust_stock', { p_promoter: row.id, p_prize: prize, p_type: type, p_qty: Number(v), p_note: note || null, p_reference: null });
      }
      onClose(true);
    } catch (e) { setErr(friendly(e)); setBusy(false); }
  }

  return (
    <Modal title={`Prize stock — ${row.name}`} onClose={() => onClose(false)}>
      <div className="s-form">
        <Field label="Movement">
          <select value={type} onChange={(e) => setType(e.target.value)}>
            <option value="issue">Issue / replenish (+)</option>
            <option value="return">Returned by promoter (−)</option>
            <option value="damaged">Damaged (−)</option>
            <option value="missing">Missing (−)</option>
            {role === 'admin' && <option value="adjustment">Adjustment (± admin)</option>}
          </select>
        </Field>
        {type === 'issue' && Object.keys(kit).length > 0 && (
          <button className="s-btn ghost sm" onClick={() => setQty(kit)}>Fill one standard pool kit</button>
        )}
        <table className="mini">
          <thead><tr><th>Prize</th><th className="r">Current</th><th className="r">Quantity</th></tr></thead>
          <tbody>{prizes.map((p) => (
            <tr key={p.id}><td>{p.short_name}</td><td className="r">{row.stock[p.id]}</td>
              <td className="r"><input type="number" className="num" value={qty[p.id] ?? ''} onChange={(e) => setQty({ ...qty, [p.id]: e.target.value })} /></td></tr>
          ))}</tbody>
        </table>
        <Field label="Note / reference"><input value={note} onChange={(e) => setNote(e.target.value)} placeholder="e.g. Kit #12, returned at day end" /></Field>
        {err && <div className="s-err">{err}</div>}
        <div className="s-actions"><button className="s-btn ghost" onClick={() => onClose(false)}>Cancel</button>
          <button className="s-btn" disabled={busy} onClick={save}>{busy ? 'Saving…' : 'Save movement'}</button></div>
      </div>
    </Modal>
  );
}

function LogModal({ row, prizes, onClose }) {
  const log = useAsync(async () => {
    return selectAll('inventory_movements', '*', (q) => q.eq('promoter_id', row.id)
      .order('created_at', { ascending: false }).order('id', { ascending: false }));
  }, [row.id]);
  const pz = Object.fromEntries(prizes.map((p) => [p.id, p.short_name]));
  return (
    <Modal title={`Inventory movements — ${row.name}`} onClose={onClose} wide>
      {!log.data ? <Loading state={log} /> : (
        <>
        <p className="muted">All {fmt.num(log.data.length)} inventory movements are loaded. CSV and Excel include the complete history and recorded movement details.</p>
        <DataTable rows={log.data.map((m) => ({ ...m, market: row.market, prize: pz[m.prize_id] || m.prize_id || '', promoter_name: row.name }))}
          exportRows={log.data.map((m) => ({ ...m, market: row.market, prize: pz[m.prize_id] || m.prize_id || '', promoter_name: row.name,
            date_time_ist: formatIstDateTime(m.created_at), date_time_utc: m.created_at || '' }))}
          exportColumns={inventoryLogExportColumns} exportName={`inventory_${row.code}`} maxHeight="60vh" columns={[
          { key: 'market', label: 'Market' },
          { key: 'created_at', label: 'Date/time', fmt: fmt.dt }, { key: 'prize', label: 'Prize' },
          { key: 'movement_type', label: 'Type' }, { key: 'qty', label: 'Qty', align: 'r' },
          { key: 'on_hand_after', label: 'Stock after', align: 'r' }, { key: 'reference', label: 'Ref' }, { key: 'note', label: 'Note' },
        ]} />
        </>
      )}
    </Modal>
  );
}

function PendingModal({ row, onClose }) {
  const [note, setNote] = useState('');
  const [err, setErr] = useState('');
  async function resolve(spin, action) {
    try { await rpc('resolve_spin', { p_spin_id: spin.id, p_action: action, p_note: note }); onClose(true); }
    catch (e) { setErr(friendly(e)); }
  }
  return (
    <Modal title={`Pending handovers — ${row.name}`} onClose={() => onClose(false)}>
      <p className="muted">Normally the promoter taps “Prize handed over”. Resolve here only after checking with them. Every resolution is audit-logged.</p>
      <Field label="Note (required)"><input value={note} onChange={(e) => setNote(e.target.value)} /></Field>
      {row.pending.map((s) => (
        <div key={s.id} className="pending-row">
          <div><b>{s.prize_name}</b><br /><small>{s.spin_code} · {fmt.dt(s.created_at)}</small></div>
          <button className="s-btn sm" onClick={() => resolve(s, 'handed_over')}>Handed over</button>
          <button className="s-btn sm danger" onClick={() => resolve(s, 'not_redeemed')}>Not redeemed</button>
        </div>
      ))}
      {err && <div className="s-err">{err}</div>}
    </Modal>
  );
}

function FlagModal({ row, onClose }) {
  const [reason, setReason] = useState('');
  const [sev, setSev] = useState('medium');
  const [err, setErr] = useState('');
  async function save() {
    try { await rpc('raise_flag', { p_promoter: row.id, p_reason: reason, p_severity: sev }); onClose(); }
    catch (e) { setErr(friendly(e)); }
  }
  return (
    <Modal title={`Flag suspicious activity — ${row.name}`} onClose={onClose}>
      <div className="s-form">
        <Field label="Reason"><textarea rows="3" value={reason} onChange={(e) => setReason(e.target.value)} /></Field>
        <Field label="Severity"><select value={sev} onChange={(e) => setSev(e.target.value)}><option>low</option><option>medium</option><option>high</option></select></Field>
        {err && <div className="s-err">{err}</div>}
        <div className="s-actions"><button className="s-btn" disabled={!reason.trim()} onClick={save}>Raise flag</button></div>
      </div>
    </Modal>
  );
}
