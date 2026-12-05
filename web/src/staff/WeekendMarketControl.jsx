import React, { useEffect, useState } from 'react';
import { DEMO } from '../lib/supabase.js';
import { rpc, friendly } from '../lib/api.js';

function formatIst(value) {
  if (!value) return 'not started';
  const date = new Date(value);
  if (Number.isNaN(date.getTime())) return 'unknown';
  return new Intl.DateTimeFormat('en-IN', {
    dateStyle: 'medium', timeStyle: 'short', timeZone: 'Asia/Kolkata',
  }).format(date) + ' IST';
}

export default function WeekendMarketControl({ campaignId, isAdmin }) {
  const [status, setStatus] = useState(null);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  const [message, setMessage] = useState('');

  useEffect(() => {
    let current = true;
    setStatus(null);
    setError('');
    setMessage('');
    if (!DEMO && campaignId) {
      // Fail closed if the old backend is still returning Thane/Mumbai-only status.
      // This avoids showing a statewide rule before the database migration is applied.
      rpc('get_prize_weekend_market_status', { p_campaign: campaignId })
        .then((result) => {
          if (!current) return;
          if (!Array.isArray(result?.states)) {
            setStatus(null);
            setError('The statewide rule migration is not installed in the database yet. Apply the supplied SQL migration, then refresh this page.');
          } else setStatus(result);
        })
        .catch((err) => {
          if (!current) return;
          if (/could not find the function|does not exist/i.test(err.message || '')) {
            setError('The statewide rule migration is not installed in the database yet. Apply the supplied SQL migration, then refresh this page.');
          } else setError(friendly(err));
        });
    }
    return () => { current = false; };
  }, [campaignId]);

  async function setEnabled(enabled) {
    if (!isAdmin || busy) return;
    if (!enabled && status?.effective && typeof window !== 'undefined'
      && !window.confirm('End the statewide rule now? Future Uttar Pradesh and Maharashtra draws will return to the existing V6/V7/V8 rules. Completed spins and stock records stay unchanged.')) return;
    setBusy(true);
    setError('');
    setMessage('');
    try {
      const result = await rpc('set_prize_weekend_market_enabled', {
        p_campaign: campaignId,
        p_enabled: enabled,
      });
      setStatus(result);
      setMessage(enabled
        ? 'Statewide rule is active. New eligible draws use these settings.'
        : 'Statewide rule has ended. New draws use the existing rules.');
    } catch (err) {
      setError(friendly(err));
    } finally {
      setBusy(false);
    }
  }

  if (DEMO) return null;

  const active = Boolean(status?.effective);
  const enabled = Boolean(status?.enabled);

  return (
    <section className="s-note" style={{ margin: '0 0 12px', border: active ? '1px solid #b8860b' : undefined }} aria-live="polite">
      <h3 style={{ margin: '0 0 8px' }}>Statewide prize rule — Uttar Pradesh &amp; Maharashtra</h3>
      {!status && !error && <p style={{ margin: '0 0 8px' }}>Checking statewide rule status…</p>}
      {status && <>
        <p style={{ margin: '0 0 8px' }}>
          <b>Status:</b> {active ? 'Active' : enabled ? 'Enabled but not currently effective' : 'Off'}
          {' · '}<b>States:</b> Uttar Pradesh and Maharashtra
          {' · '}<b>Ends:</b> {status.ends_at ? formatIst(status.ends_at) : 'When ended by an admin'}
        </p>
        <p style={{ margin: '0 0 8px' }}>
          Ordinary prizes: <b>50% ₹5 snacks, 20% ₹10 snacks, 30% sunglasses</b> when sunglasses are in stock;
          without sunglasses stock, the existing <b>75% / 25%</b> snack fallback applies. The 50/20/30 balancing is shared across eligible spins in both states when sunglasses are in stock.
        </p>
        <p style={{ margin: '0 0 8px' }}>
          While the regular Version 8 switch is enabled, existing Version 8 selected users in these states get one speaker on daily spin 8 when available.
          The speaker is a separate Version 8 award, outside the 50/20/30 ordinary-prize mix. That spin uses the speaker instead of an ordinary prize; no later speaker is scheduled that day.
          Other selected users outside these states keep the existing spin-10 rule. Completed spins and stock movements are retained when this rule ends.
        </p>
        {status.starts_at && <p style={{ margin: '0 0 8px' }}><b>Started:</b> {formatIst(status.starts_at)}</p>}
        <p style={{ margin: '0 0 8px' }}>
          {status.state_users ?? 0} active users in these states · {status.v8_selected_state_users ?? 0} selected Version 8 users ·
          {' '}{status.speakers_awarded_today ?? 0} Version 8 speakers awarded today.
        </p>
        {Number(status.v8_selected_other_or_unmapped_users) > 0 && <p className="muted" style={{ margin: '0 0 8px' }}>
          {status.v8_selected_other_or_unmapped_users} active selected Version 8 users have no supported state recorded or are outside these states; they keep the existing spin-10 schedule. Check their profile state if any should be included.
        </p>}
        {isAdmin && (active || enabled) ? (
          <button type="button" className="s-btn danger" disabled={busy} onClick={() => setEnabled(false)}>
            {busy ? 'Ending rule…' : 'End statewide rule now'}
          </button>
        ) : isAdmin ? (
          <button type="button" className="s-btn" disabled={busy || !status} onClick={() => setEnabled(true)}>
            {busy ? 'Starting rule…' : 'Start statewide rule now'}
          </button>
        ) : null}
      </>}
      {message && <div className="s-ok" style={{ marginTop: 8 }}>{message}</div>}
      {error && <div className="s-err" style={{ marginTop: 8 }}>{error}</div>}
      {!isAdmin && status && <p className="muted" style={{ margin: '8px 0 0' }}>Only an administrator can start or end this rule.</p>}
    </section>
  );
}
