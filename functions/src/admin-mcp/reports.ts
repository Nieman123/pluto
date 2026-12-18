// Read-only ticket sales and check-in numbers. Nothing here writes: it reads
// the same counters the admin console shows (capacity pools, the financial
// summary and admission counts) and never touches orders or tickets.
import type { DocumentData, Firestore } from 'firebase-admin/firestore';
import { eventIdsOf } from '../festival-access';
import { findFestival } from './changes';

const dollars = (cents: unknown) => typeof cents === 'number' && Number.isFinite(cents) ? `$${(cents / 100).toFixed(2)}` : 'n/a';

async function resolveEvents(db: Firestore, festival?: string, event?: string) {
  if (event) {
    const value = String(event).trim();
    if (/^[A-Za-z0-9_-]{1,128}$/.test(value)) {
      const byId = await db.collection('ticketingEvents').doc(value).get();
      if (byId.exists) return [byId];
    }
    const bySlug = await db.collection('ticketingEvents').where('publishedSlug', '==', value.toLowerCase()).limit(2).get();
    if (bySlug.size === 1) return bySlug.docs;
    throw new Error(`No ticketed event "${value}".`);
  }
  if (festival) {
    const festivalDoc = await findFestival(db, festival);
    const ids = eventIdsOf(festivalDoc.data()).slice(0, 10);
    if (!ids.length) throw new Error('That festival has no linked ticketed events.');
    return (await db.getAll(...ids.map(id => db.collection('ticketingEvents').doc(id)))).filter(d => d.exists);
  }
  // Default: events that haven't ended yet, soonest first.
  const all = await db.collection('ticketingEvents').get();
  return all.docs.filter(d => {
    const draft = d.data().liveDraft || d.data().draft;
    return d.data().status !== 'draft' && Date.parse(draft?.endAt) > Date.now() - 86400_000;
  }).sort((a, b) => Date.parse((a.data().liveDraft || a.data().draft).startAt) - Date.parse((b.data().liveDraft || b.data().draft).startAt)).slice(0, 10);
}

export async function ticketReport(db: Firestore, options: { festival?: string; event?: string }) {
  const events = await resolveEvents(db, options.festival, options.event);
  if (!events.length) return { events: [], note: 'No upcoming ticketed events.' };
  return {
    asOf: new Date().toISOString(),
    events: await Promise.all(events.map(async snap => {
      const event = snap.data() as DocumentData, draft = event.liveDraft || event.draft || {};
      const tickets = db.collection('ticketingTickets').where('eventId', '==', snap.id).where('kind', '==', 'admission').where('admission.at', '>', 0);
      const [pools, summary, admitted, admittedRsvp, guests, walkups] = await Promise.all([
        snap.ref.collection('pools').get(),
        db.collection('ticketingFinancialSummaries').doc(snap.id).get(),
        tickets.count().get(), tickets.where('rsvp', '==', true).count().get(),
        snap.ref.collection('guests').where('arrival.at', '>', 0).count().get(),
        snap.ref.collection('door').doc('walkups').get(),
      ]);
      const totals = summary.data()?.ready ? summary.data()!.totals || {} : null;
      const walkupArrivals = Number(walkups.data()?.arrivals) || 0;
      return {
        eventId: snap.id, title: draft.title, startAt: draft.startAt, status: event.status, registrationMode: draft.registrationMode || 'tickets',
        capacity: pools.docs.map(p => {
          const pool = p.data(), capacity = Number(pool.capacity) || 0, sold = Number(pool.sold) || 0, held = Number(pool.held) || 0;
          return { pool: pool.name || p.id, capacity, sold, inCheckouts: held, remaining: Math.max(0, capacity - sold - held) };
        }),
        ticketTypes: (draft.offers || []).map((o: DocumentData) => ({ name: o.name, price: dollars(o.unitAmount), onSale: o.active !== false, salesEnd: o.salesEnd, usesPools: Object.keys(o.pools || {}) })),
        sales: totals ? { paidOrders: totals.paidOrders, ticketsSold: totals.tickets, gross: dollars(totals.gross), refunds: dollars(totals.refunds), comps: totals.comps, cashOrders: totals.cash }
          : 'Sales totals are still being calculated; open the admin console once to refresh them.',
        checkIn: {
          ticketsScanned: admitted.data().count - admittedRsvp.data().count, rsvpsScanned: admittedRsvp.data().count,
          guestListArrived: guests.data().count, walkups: walkupArrivals,
          totalArrived: admitted.data().count + guests.data().count + walkupArrivals,
        },
      };
    })),
  };
}
