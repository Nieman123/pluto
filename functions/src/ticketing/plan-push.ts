import { onDocumentCreated } from 'firebase-functions/v2/firestore';
import { getFirestore, type Firestore } from 'firebase-admin/firestore';
import { deliver, fcmSender, type PushMessage, type PushSender } from '../festival-push';
import { workerPolicy } from './cost-policy';

// Payment plan and ticket credit emails also go out as push alerts to every
// device the buyer is signed in on (iOS and Android through FCM/APNs).
const money = (cents: number) => new Intl.NumberFormat('en-US', { style: 'currency', currency: 'usd' }).format((cents || 0) / 100);

export function planPushMessage(type: string, context: { eventTitle: string; amount?: number }): PushMessage | null {
  const title = context.eventTitle || 'Pluto';
  const message = (heading: string, body: string): PushMessage => ({ title: heading, body, route: '/tickets', data: { kind: type } });
  switch (type) {
    case 'plan-reminder': return message('Payment coming up', `Your next ${title} payment${context.amount ? ` of ${money(context.amount)}` : ''} is in a few days.`);
    case 'plan-failed': return message('Payment didn’t go through', `Update your card or pay now to keep your ${title} tickets.`);
    case 'plan-final-notice': return message('Last chance to keep your tickets', `Your ${title} payment plan is past due. Pay now to keep your tickets.`);
    case 'plan-cancelled': return message('Payment plan cancelled', context.amount ? `${money(context.amount)} is now Pluto ticket credit on your account.` : `Your ${title} payment plan was cancelled.`);
    case 'plan-card-expiring': return message('Your card expires soon', `Update the card on your ${title} payment plan before your next payments.`);
    case 'refund-plan': return message('Refund on its way', `Your ${title} payment plan refund was processed.`);
    case 'credit-expiring': return message('Your ticket credit expires soon', `You have ${money(context.amount || 0)} in Pluto ticket credit. Use it on any Pluto event.`);
    case 'plan-paid-off': return message('Your tickets are ready', `Your ${title} payment plan is paid off. Your tickets are in the app.`);
    default: return null;
  }
}

/** Sends the push that matches a new email job, if it is a plan or credit message. */
export async function pushForEmailJob(db: Firestore, job: any, send: PushSender = fcmSender) {
  if (!job) return 0;
  let uid = '', eventTitle = '', type = job.type as string, amount = job.amount as number | undefined;
  if (job.planId && type !== 'receipt') {
    const plan = (await db.collection('ticketingPlans').doc(job.planId).get()).data();
    if (!plan) return 0;
    uid = plan.ownerUid; eventTitle = plan.eventTitle;
    if (type === 'plan-reminder' && amount === undefined) amount = plan.schedule?.find((e: any) => e.paid < e.amount)?.amount;
    if (type === 'plan-cancelled' && amount === undefined && plan.creditId) amount = (await db.collection('ticketingCredits').doc(plan.creditId).get()).data()?.amount;
  } else if (job.creditId) {
    const credit = (await db.collection('ticketingCredits').doc(job.creditId).get()).data();
    if (!credit) return 0;
    uid = credit.ownerUid; amount = (credit.remaining || 0) - (credit.held || 0);
  } else if (type === 'receipt' && job.orderId) {
    const order = (await db.collection('ticketingOrders').doc(job.orderId).get()).data();
    if (!order || order.method !== 'plan' || !order.ownerUid) return 0;
    uid = order.ownerUid; eventTitle = order.eventTitle; type = 'plan-paid-off';
  }
  if (!uid || uid.startsWith('deleted_')) return 0;
  const message = planPushMessage(type, { eventTitle, amount });
  return message ? deliver(db, [uid], message, send) : 0;
}

export const ticketingPlanPushWorker = onDocumentCreated(
  { ...workerPolicy().serial, document: 'ticketingEmailJobs/{jobId}' },
  async event => { await pushForEmailJob(getFirestore(), event.data?.data()); },
);
