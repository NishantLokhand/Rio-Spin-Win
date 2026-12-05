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
      // Do not show stale prize percentages if the corresponding SQL migration
      // has not been installed yet.
      rpc('get_prize_weekend_market_status', { p_campaign: campaignId })
        .then((result) => {
          if (!current) return;
          if (!Array.isArray(result?.states)) {
            setStatus(null);
            setError('The statewide prize status is unavailable. Refresh the page or check the database migration.');
          } else if (result?.mix_version !== 2) {
            // Keep the existing End control available during a rolling deploy.
            setStatus({ ...result, mix_version: 1 });
            setError('The new prize mix SQL is not installed yet. The previous rule remains in effect; you can still end it here.');
          } else setStatus(result);
        })
        .catch((err) => {
          if (!current) return;
          if (/could not find the function|does not exist/i.test(err.message || '')) {
            setError('The statewide prize status is unavailable. Refresh the page or check the database migration.');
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
        {status.mix_version === 2 ? <>
        <p style={{ margin: '0 0 8px' }}>
          Mapped UP/Maharashtra users with no available Rio Dare Card stock use: <b>40% sunglasses, 30% ₹5 snacks, 20% ₹10 snacks, 10% speakers</b>.
          Rio Dare Cards are not part of this mix.
        </p>
        <p style={{ margin: '0 0 8px' }}>
          Maharashtra users in Thane/Mumbai with available Rio Dare Card stock use: <b>30% sunglasses, 30% Rio Dare Cards, 15% ₹5 snacks, 15% ₹10 snacks, 10% speakers</b>.
          Thane/Mumbai users without available card stock use the first mix. Card-stock users elsewhere in UP/Maharashtra stay on the current statewide rule. These new mixes replace the fixed Version 8 speaker spin for covered users, whether or not they are selected for Version 8.
        </p>
        <p style={{ margin: '0 0 8px' }}>
          Each prize is inventory-gated. If a prize is unavailable, its share is redistributed proportionally among the available prizes for that draw. Allocation is balanced separately for each group and stock profile; percentages describe the group over time, not a guarantee on each user’s next spin.
          Users outside these two groups retain their current rules. Ending this rule restores the prior V6/V7/V8 paths for future draws; completed spins and stock movements remain recorded.
        </p>
        </> : <p style={{ margin: '0 0 8px' }}>
          The database is still using the previous statewide mix: <b>30% sunglasses, 50% ₹5 snacks, 20% ₹10 snacks</b>, with the previous fixed Version 8 speaker spin. Apply the new SQL migration before expecting the updated mixes.
        </p>}
        {status.starts_at && <p style={{ margin: '0 0 8px' }}><b>Started:</b> {formatIst(status.starts_at)}</p>}
        <p style={{ margin: '0 0 8px' }}>
          {status.state_users ?? status.market_users ?? 0} active users in these states{status.mix_version === 2 && <> · {status.state_without_cards_users ?? 0} on the statewide no-card mix ·
          {' '}{status.thane_mumbai_cards_users ?? 0} Thane/Mumbai users with card stock · {status.other_state_card_users ?? 0} card-stock users elsewhere on current rules ·
          {' '}{status.speakers_awarded_today ?? 0} speakers awarded through the new mixes today.</>}
        </p>
        {Number(status.v8_selected_other_or_unmapped_users) > 0 && <p className="muted" style={{ margin: '0 0 8px' }}>
          {status.v8_selected_other_or_unmapped_users} active selected Version 8 users have no supported state recorded or are outside these states; they keep the existing spin-10 schedule. Check their profile state if any should be included.
        </p>}
        {isAdmin && (active || enabled) ? (
          <button type="button" className="s-btn danger" disabled={busy} onClick={() => setEnabled(false)}>
            {busy ? 'Ending rule…' : 'End statewide rule now'}
          </button>
        ) : isAdmin && status.mix_version === 2 ? (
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
