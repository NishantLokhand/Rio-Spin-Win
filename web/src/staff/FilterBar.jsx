import React, { useEffect, useMemo, useState } from 'react';
import { rpc } from '../lib/api.js';
import { useAsync } from './ui.jsx';
import { istToday } from '../lib/store.js';
import { reportingExclusions } from '../lib/reportingScope.js';

export const defaultFilters = () => ({ date_from: istToday(), date_to: istToday() });

function daysAgo(n) {
  const d = new Date(Date.now() + 5.5 * 3600 * 1000 - n * 86400000);
  return d.toISOString().slice(0, 10);
}

/** One row of filters above the charts/tables. Cascading: State → Territory → TSE → Outlet */
export default function FilterBar({ data, filters, setFilters, show = 'all', userPerformance = false, userType = '', setUserType, userPeople = [], deferDateChanges = false }) {
  const f = filters;
  const set = (patch) => setFilters({ ...f, ...patch });
  const [dateDraft, setDateDraft] = useState(() => ({ date_from: f.date_from || '', date_to: f.date_to || '' }));
  useEffect(() => {
    setDateDraft({ date_from: f.date_from || '', date_to: f.date_to || '' });
  }, [f.date_from, f.date_to]);
  const m = data.masters;
  const exclusion = useAsync(reportingExclusions, []);
  const reportUsers = data.promoters.filter((u) => exclusion.data && !exclusion.data.has(u.id));
  const territories = useMemo(() => m.territories.filter((t) => !f.state_id || t.state_id === f.state_id), [m, f.state_id]);
  const tses = useMemo(() => m.tses.filter((t) => (!f.territory_id || t.territory_id === f.territory_id)
    && (!f.state_id || territories.some((x) => x.id === t.territory_id))), [m, f.territory_id, f.state_id, territories]);
  const outlets = useMemo(() => m.outlets.filter((o) => (!f.tse_id || o.tse_id === f.tse_id)
    && (!f.territory_id || (o.territory_id ? o.territory_id === f.territory_id : tses.some((t) => t.id === o.tse_id)))
    && (!f.state_id || (o.state_id ? o.state_id === f.state_id : territories.some((x) => x.id === (o.territory_id || tses.find((t) => t.id === o.tse_id)?.territory_id))))),
  [m, f.tse_id, f.territory_id, f.state_id, tses, territories]);
  const areaOptions = useAsync(() => rpc('get_report_areas', { p_state_id: f.state_id || null }), [f.state_id]);
  const areas = areaOptions.data || [...new Set(outlets.map((o) => o.area).filter(Boolean))].sort();
  const areaOutlets = outlets.filter((o) => !f.area || o.area === f.area);
  const cityOptions = useAsync(() => rpc('get_report_cities', { p_state_id: f.state_id || null, p_area: f.area || null }), [f.state_id, f.area]);
  const cities = cityOptions.data || [...new Set(areaOutlets.map((o) => o.city).filter(Boolean))].sort();
  const distributors = useMemo(() => [...new Set((data.outletsFull || []).map((o) => o.distributor).filter(Boolean))].sort(), [data]);

  const preset = (from, to) => {
    if (deferDateChanges) setDateDraft({ date_from: from || '', date_to: to || '' });
    else set({ date_from: from, date_to: to });
  };
  const dateDraftDirty = (dateDraft.date_from || '') !== (f.date_from || '') || (dateDraft.date_to || '') !== (f.date_to || '');
  const dateDraftIncomplete = Boolean(dateDraft.date_from) !== Boolean(dateDraft.date_to);
  const dateDraftInvalid = Boolean(dateDraft.date_from && dateDraft.date_to && dateDraft.date_from > dateDraft.date_to);
  const sel = (key, list, label, getLabel = (x) => x.name, reset = {}) => (
    <select value={f[key] || ''} onChange={(e) => set({ [key]: e.target.value || undefined, ...reset })} aria-label={label}>
      <option value="">{label}: All</option>
      {list.map((x) => <option key={x.id ?? x} value={x.id ?? x}>{getLabel(x)}</option>)}
    </select>
  );

  return (
    <div className="filterbar">
      <div className="fb-dates">
        <input type="date" value={deferDateChanges ? dateDraft.date_from : (f.date_from || '')}
          onChange={(e) => deferDateChanges
            ? setDateDraft((current) => ({ ...current, date_from: e.target.value }))
            : set({ date_from: e.target.value || undefined })} aria-label="From" />
        <span>→</span>
        <input type="date" value={deferDateChanges ? dateDraft.date_to : (f.date_to || '')}
          onChange={(e) => deferDateChanges
            ? setDateDraft((current) => ({ ...current, date_to: e.target.value }))
            : set({ date_to: e.target.value || undefined })} aria-label="To" />
        <div className="fb-presets">
          <button type="button" onClick={() => preset(istToday(), istToday())}>Today</button>
          <button type="button" onClick={() => preset(daysAgo(6), istToday())}>7D</button>
          <button type="button" onClick={() => preset(daysAgo(29), istToday())}>30D</button>
          <button type="button" onClick={() => preset(undefined, undefined)}>All</button>
        </div>
        {deferDateChanges && <>
          <button type="button" className="s-btn sm" disabled={!dateDraftDirty || dateDraftIncomplete || dateDraftInvalid}
            onClick={() => setFilters({ ...f, date_from: dateDraft.date_from || undefined, date_to: dateDraft.date_to || undefined })}>
            Generate report
          </button>
          {dateDraftDirty && <small className="muted" role="status" aria-live="polite">
            {dateDraftIncomplete ? 'Choose both dates, or select All, before generating the report.'
              : dateDraftInvalid ? 'From date must be on or before To date.'
                : 'Dates changed. Click Generate report when ready.'}
          </small>}
        </>}
      </div>
      {show === 'all' && (
        <div className="fb-dims">
          {sel('campaign_id', data.campaigns, 'Campaign')}
          {sel('state_id', m.states, 'State', undefined, { territory_id: undefined, tse_id: undefined, area: undefined, city: undefined, outlet_id: undefined })}
          {sel('territory_id', territories, 'Territory', undefined, { tse_id: undefined, outlet_id: undefined })}
          {sel('tse_id', tses, 'TSE', undefined, { outlet_id: undefined })}
          {sel('area', areas, 'Area', (x) => x, { city: undefined, outlet_id: undefined })}
          {areaOptions.error && <span className="muted">Area list unavailable: {areaOptions.error.message}</span>}
          {sel('city', cities, 'City', (x) => x)}
          {cityOptions.error && <span className="muted">City list unavailable: {cityOptions.error.message}</span>}
          {distributors.length > 0 && sel('distributor', distributors, 'Distributor', (x) => x)}
          {sel('outlet_id', areaOutlets, 'Outlet')}
          {userPerformance && <select aria-label="User Type" value={userType} onChange={(e) => {
            setUserType(e.target.value); set({ promoter_id: undefined, tse_id: undefined });
          }}><option value="">Type: All</option><option value="PROMOTER">Promoter</option><option value="TSE">TSE</option><option value="MER">MER</option></select>}
          {sel('promoter_id', userPerformance && userType
            ? reportUsers.filter((u) => userPeople.some((p) => p.auth_user_id === u.id && p.designation === userType))
            : reportUsers, userPerformance ? 'User' : 'Promoter', (x) => x.full_name)}
          {sel('product_id', m.products, 'SKU')}
          <button className="s-btn ghost sm" onClick={() => { if (userPerformance) setUserType(''); setFilters({ date_from: f.date_from, date_to: f.date_to }); }}>Clear</button>
        </div>
      )}
    </div>
  );
}
