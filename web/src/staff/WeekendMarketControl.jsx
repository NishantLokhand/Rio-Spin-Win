import React, { useEffect, useState } from 'react';
import { DEMO } from '../lib/supabase.js';
import { rpc, friendly } from '../lib/api.js';

export default function WeekendMarketControl({ campaignId, isAdmin = false }) {
  const [status, setStatus] = useState(null);
  const [error, setError] = useState('');
  const [busy, setBusy] = useState(false);
  const [message, setMessage] = useState('');

  async function setTemporary(enabled) {
    if (busy) return;
    setBusy(true); setError(''); setMessage('');
    try {
      const result = await rpc('set_prize_v10_temporary_mix', { p_campaign: campaignId, p_enabled: enabled });
      setStatus((current) => current ? { ...current, temporary_mix: result.temporary_mix } : current);
      setMessage(enabled ? 'Temporary mix is active.' : 'Standard Version 10 distribution is restored.');
    } catch (err) { setError(friendly(err)); }
    finally { setBusy(false); }
  }

  useEffect(() => {
    let current = true;
    setStatus(null);
    setError('');
    if (!DEMO && campaignId) {
      rpc('get_prize_v10_status', { p_campaign: campaignId })
        .then((result) => {
          if (!current) return;
          if (result?.version !== 10 || result?.enabled !== true) {
            setError('Version 10 status is unavailable. Check that the Version 10 database migration is installed.');
          } else setStatus(result);
        })
        .catch((err) => { if (current) setError(friendly(err)); });
    }
    return () => { current = false; };
  }, [campaignId]);

  if (DEMO) return null;

  return (
    <section className="s-note" style={{ margin: '0 0 12px', border: status ? '1px solid #b8860b' : undefined }} aria-live="polite">
      <h3 style={{ margin: '0 0 8px' }}>Version 10 endgame distribution — Uttar Pradesh &amp; Maharashtra</h3>
      {!status && !error && <p style={{ margin: '0 0 8px' }}>Checking Version 10 status…</p>}
      {status && <>
        <p style={{ margin: '0 0 8px' }}><b>Status:</b> Active · all markets in Uttar Pradesh and Maharashtra · previous distribution routes bypassed for this campaign.</p>
        <p style={{ margin: '0 0 8px' }}>
          {status.temporary_mix
            ? <>Temporary mix: <b>35% ₹5 snacks, 20% ₹10 snacks, 20% Rio Shades, 20% Rio Dare Cards, 5% Speakers</b>.</>
            : <>With all five prize stocks available: <b>5% ₹5 snacks, 15% ₹10 snacks, 35% Rio Shades, 30% Rio Dare Cards, 15% Speakers</b>.</>}
          The allocator targets a maximum average cost of <b>₹{Number(status.target_avg_cost).toFixed(2)} per spin</b> where the promoter’s available stocks allow it.
        </p>
        <p style={{ margin: '0 0 8px' }}>
          Only prizes in the promoter’s inventory can be awarded. Missing prizes are excluded and the remaining mix is rebalanced to stay at or below the target where the available prize costs allow it. The target cannot be met when every available prize costs more than ₹78.75. Low-stock alerts are reminders and do not block spins; prize distribution requires available stock.
        </p>
        <p style={{ margin: 0 }}>{status.active_promoters ?? 0} active promoters · {status.promoters_with_stock ?? 0} promoters currently have eligible prize stock.</p>
        {isAdmin && <button type="button" className="s-btn" style={{ marginTop: 10 }} disabled={busy}
          onClick={() => setTemporary(!status.temporary_mix)}>
          {busy ? 'Updating…' : status.temporary_mix ? 'Rollback to standard V10' : 'Use temporary 20% mix'}
        </button>}
      </>}
      {message && <div className="s-ok" style={{ marginTop: 8 }}>{message}</div>}
      {error && <div className="s-err" style={{ marginTop: 8 }}>{error}</div>}
    </section>
  );
}
