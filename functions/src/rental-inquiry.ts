import { createHash } from 'node:crypto';
import express, { type Request, type RequestHandler } from 'express';
import { FieldValue, Timestamp, type Firestore } from 'firebase-admin/firestore';
import { allowedSiteOrigins, deploymentConfig } from './deployment-config';
import { rentalContactEmail } from './rentals-data';
import { resendKey } from './ticketing/config';

export interface RentalInquiry {
  name: string; email: string; phone: string; eventDate: string; location: string;
  guests: string; gear: string[]; details: string;
}
export interface InquiryResult { status: number; sent: boolean; error: string; values: Partial<RentalInquiry>; }

export class InquiryError extends Error {
  constructor(public status: number, message: string) { super(message); }
}

// Single-line fields drop control characters so they are safe in email headers.
const line = (value: unknown, max: number) => typeof value === 'string' ? value.replace(/[\u0000-\u001f\u007f]+/g, ' ').trim().slice(0, max) : '';

export function readInquiry(body: any): RentalInquiry {
  const gear = (Array.isArray(body?.gear) ? body.gear : [body?.gear]).map((item: unknown) => line(item, 120)).filter(Boolean).slice(0, 30);
  return {
    name: line(body?.name, 100), email: line(body?.email, 254).toLowerCase(), phone: line(body?.phone, 40),
    eventDate: line(body?.eventDate, 10), location: line(body?.location, 160), guests: line(body?.guests, 40), gear,
    details: typeof body?.details === 'string' ? body.details.replace(/\r\n?/g, '\n').replace(/[\u0000-\u0009\u000b-\u001f\u007f]/g, ' ').trim().slice(0, 3000) : '',
  };
}

export function checkInquiry(inquiry: RentalInquiry) {
  if (!inquiry.name) throw new InquiryError(400, 'Add your name so we know who to reply to.');
  if (!/^[^\s@<>",;]+@[^\s@<>",;]+\.[^\s@<>",;]+$/.test(inquiry.email)) throw new InquiryError(400, 'Check your email address.');
  if (inquiry.eventDate && !/^\d{4}-\d{2}-\d{2}$/.test(inquiry.eventDate)) throw new InquiryError(400, 'Check your event date.');
  if (!inquiry.gear.length && !inquiry.details) throw new InquiryError(400, 'Pick some gear or tell us about your event.');
}

export function inquiryEmail(inquiry: RentalInquiry, staging: boolean) {
  const { name, email, phone, eventDate, location, guests, gear, details } = inquiry;
  return {
    subject: `${staging ? '[STAGING] ' : ''}Rental request: ${name}${eventDate ? `, ${eventDate}` : ''}`,
    reply_to: email,
    text: [`Name: ${name}`, `Email: ${email}`, `Phone: ${phone || 'Not given'}`, `Event date: ${eventDate || 'Not given'}`,
      `Location: ${location || 'Not given'}`, `Guests: ${guests || 'Not given'}`, `Gear: ${gear.join(', ') || 'Not picked'}`,
      '', details || 'No other details.', '', 'Reply to this email to answer them directly.'].join('\n'),
  };
}

async function limit(db: Firestore, lane: string, max: number) {
  const hour = Math.floor(Date.now() / 3600000);
  const ref = db.collection('ticketingRateLimits').doc(createHash('sha256').update(`rental-inquiry:${hour}:${lane}`).digest('hex'));
  await db.runTransaction(async tx => {
    const count = (await tx.get(ref)).data()?.count || 0;
    if (count >= max) throw new InquiryError(429, `We're getting a lot of requests right now. Please email ${rentalContactEmail} instead.`);
    tx.set(ref, { count: count + 1, expiresAt: Timestamp.fromMillis((hour + 2) * 3600000) });
  });
}

// Browsers send "Origin: null" on a form post when the page's referrer policy
// hides it, so also trust the browser's own same-origin marker.
function fromThisSite(request: Request) {
  const site = request.get('sec-fetch-site');
  if (site) return site === 'same-origin';
  return allowedSiteOrigins().has(request.get('origin') || '');
}

async function send(id: string, inquiry: RentalInquiry) {
  const response = await fetch('https://api.resend.com/emails', {
    method: 'POST',
    headers: { Authorization: `Bearer ${resendKey.value()}`, 'Content-Type': 'application/json', 'Idempotency-Key': `pluto-rental-${id}` },
    body: JSON.stringify({ from: process.env.TICKETING_EMAIL_FROM || 'Pluto Events <tickets@pluto.events>', to: [rentalContactEmail],
      ...inquiryEmail(inquiry, deploymentConfig().environment === 'staging') }),
    signal: AbortSignal.timeout(15000),
  });
  if (!response.ok) throw new Error(`Email provider returned ${response.status}.`);
}

export const inquiryBody: RequestHandler = express.urlencoded({ extended: false, limit: '20kb', parameterLimit: 60 });

export async function submitInquiry(request: Request, db: Firestore, deliver = send): Promise<InquiryResult> {
  const values = readInquiry(request.body);
  try {
    if (!fromThisSite(request)) throw new InquiryError(403, `Something went wrong and your request wasn't sent. Please try again, or email ${rentalContactEmail}.`);
    // Hidden field that only bots fill in. Look successful so they move on.
    if (line(request.body?.website, 200)) return { status: 200, sent: true, error: '', values: {} };
    checkInquiry(values);
    await limit(db, `email:${values.email}`, 5);
    await limit(db, 'all', 100);
    // Save first so a request is never lost if the email provider is down.
    const ref = db.collection('rentalInquiries').doc();
    await ref.set({ ...values, status: 'new', emailed: false, createdAt: FieldValue.serverTimestamp() });
    await deliver(ref.id, values);
    await ref.update({ emailed: true }).catch(error => console.error('Unable to mark rental inquiry as emailed', error));
    return { status: 200, sent: true, error: '', values: {} };
  } catch (error) {
    if (error instanceof InquiryError) return { status: error.status, sent: false, error: error.message, values };
    console.error('Unable to deliver rental inquiry', error);
    return { status: 503, sent: false, error: `We couldn't send your request. Please email ${rentalContactEmail} instead.`, values };
  }
}
