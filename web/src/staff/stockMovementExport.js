export const allStockMovementExportColumns = [
  { key: 'movement_id', label: 'Movement ID' },
  { key: 'promoter_name', label: 'Promoter' },
  { key: 'promoter_code', label: 'User code' },
  { key: 'login_id', label: 'Login ID' },
  { key: 'account_status', label: 'Account status' },
  { key: 'market', label: 'Market' },
  { key: 'date_time_ist', label: 'Date/time (IST)' },
  { key: 'date_time_utc', label: 'Date/time (UTC)' },
  { key: 'prize', label: 'Prize' },
  { key: 'movement_type', label: 'Type' },
  { key: 'qty', label: 'Qty' },
  { key: 'on_hand_after', label: 'Stock after' },
  { key: 'spin_id', label: 'Spin record ID' },
  { key: 'performed_by_name', label: 'Performed by' },
  { key: 'performed_by_login', label: 'Performed by login' },
  { key: 'performed_by_id', label: 'Performed by user ID' },
  { key: 'reference', label: 'Reference / spin code' },
  { key: 'note', label: 'Note' },
];

export function formatIstDateTime(value) {
  if (!value) return '';
  const date = new Date(value);
  return Number.isNaN(date.getTime()) ? String(value) : new Intl.DateTimeFormat('en-IN', {
    timeZone: 'Asia/Kolkata', year: 'numeric', month: '2-digit', day: '2-digit',
    hour: '2-digit', minute: '2-digit', second: '2-digit', hour12: true,
  }).format(date);
}

export function buildAllStockMovementExportRows({ movements = [], users = [], promoters = [], prizes = [], marketForUser = () => '' }) {
  const usersById = new Map(users.map((user) => [user.id, user]));
  const promotersById = new Map(promoters.map((promoter) => [promoter.user_id, promoter]));
  const prizesById = new Map(prizes.map((prize) => [prize.id, prize.short_name || prize.name]));

  const rows = movements.map((movement) => {
    const promoter = usersById.get(movement.promoter_id);
    const promoterProfile = promotersById.get(movement.promoter_id);
    const actor = usersById.get(movement.performed_by);
    return {
      movement_id: movement.id,
      promoter_name: promoter?.full_name || `Profile unavailable (${movement.promoter_id})`,
      promoter_code: promoterProfile?.promoter_code || '',
      login_id: promoter?.login_id || '',
      account_status: promoter ? (promoter.is_active ? 'Active' : 'Disabled') : 'Profile unavailable',
      market: marketForUser(movement.promoter_id) || '',
      date_time_ist: formatIstDateTime(movement.created_at),
      date_time_utc: movement.created_at || '',
      prize: prizesById.get(movement.prize_id) || movement.prize_id || '',
      movement_type: movement.movement_type || '',
      qty: movement.qty,
      on_hand_after: movement.on_hand_after,
      spin_id: movement.spin_id || '',
      performed_by_name: actor?.full_name || '',
      performed_by_login: actor?.login_id || '',
      performed_by_id: movement.performed_by || '',
      reference: movement.reference || '',
      note: movement.note || '',
    };
  });
  return rows.sort((a, b) => {
    const aTime = Date.parse(a.date_time_utc || '') || 0;
    const bTime = Date.parse(b.date_time_utc || '') || 0;
    return bTime - aTime || String(b.movement_id || '').localeCompare(String(a.movement_id || ''));
  });
}
