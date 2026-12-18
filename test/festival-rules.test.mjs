import { before, after, test } from 'node:test';
import { readFile } from 'node:fs/promises';
import { randomUUID } from 'node:crypto';
import { initializeTestEnvironment, assertFails, assertSucceeds } from '@firebase/rules-unit-testing';
import { doc, getDoc, getDocs, setDoc, deleteDoc, collection, query, where, serverTimestamp, Timestamp } from 'firebase/firestore';

let env;
const run = randomUUID().slice(0, 8);
const fid = `fest-${run}`, draftFid = `draft-${run}`, holder = `holder-${run}`, visitor = `visitor-${run}`, admin = `admin-${run}`;
const inDays = days => Timestamp.fromMillis(Date.now() + days * 86400000);
const features = {
  lineup: { published: true, visibility: 'public' },
  schedule: { published: true, visibility: 'public' },
  info: { published: true, visibility: 'public' },
  updates: { published: true, visibility: 'holders' },
  map: { published: false, visibility: 'public' },
  vendors: { published: true, visibility: 'public' },
};

before(async () => {
  if (!process.env.FIRESTORE_EMULATOR_HOST?.startsWith('127.0.0.1:')) throw new Error('Local rules emulator required');
  env = await initializeTestEnvironment({ projectId: 'demo-pluto-ticketing', firestore: { host: '127.0.0.1', port: Number(process.env.FIRESTORE_EMULATOR_HOST.split(':').pop()), rules: await readFile('firestore.rules', 'utf8') } });
  await env.withSecurityRulesDisabled(async c => {
    const db = c.firestore();
    await setDoc(doc(db, `adminUsers/${admin}`), { role: 'admin' });
    await setDoc(doc(db, `festivals/${fid}`), { name: 'Manafest 2027', status: 'live', archiveAt: inDays(30), eventIds: ['ev'], features });
    await setDoc(doc(db, `festivals/${draftFid}`), { name: 'Draft', status: 'draft', archiveAt: inDays(30), eventIds: [], features });
    await setDoc(doc(db, `festivals/${fid}/artists/a1`), { name: 'Public DJ', isPublished: true });
    await setDoc(doc(db, `festivals/${fid}/artists/a2`), { name: 'Secret DJ', isPublished: false });
    await setDoc(doc(db, `festivals/${fid}/info/i1`), { title: 'What to bring', isPublished: true, holdersOnly: false });
    await setDoc(doc(db, `festivals/${fid}/info/i2`), { title: 'Exact venue', isPublished: true, holdersOnly: true });
    await setDoc(doc(db, `festivals/${fid}/updates/u1`), { title: 'Gates open', isPublished: true });
    await setDoc(doc(db, `festivals/${fid}/mapPins/p1`), { title: 'Main stage', isPublished: true });
    await setDoc(doc(db, `festivals/${fid}/vendors/v1`), { name: 'Taco Truck', isPublished: true });
    await setDoc(doc(db, `festivals/${fid}/vendors/v2`), { name: 'Not yet', isPublished: false });
    await setDoc(doc(db, `festivals/${draftFid}/artists/a1`), { name: 'Draft DJ', isPublished: true });
    await setDoc(doc(db, `festivalAccess/${fid}_${holder}`), { uid: holder, festivalId: fid, sources: { ticket: true } });
  });
});

after(async () => { if (env) await env.cleanup(); });

test('signed-out visitors preview public features of live festivals only', async () => {
  const anon = env.unauthenticatedContext().firestore();
  await assertSucceeds(getDoc(doc(anon, `festivals/${fid}`)));
  await assertSucceeds(getDocs(query(collection(anon, 'festivals'), where('status', '==', 'live'))));
  await assertFails(getDoc(doc(anon, `festivals/${draftFid}`)));
  await assertSucceeds(getDocs(query(collection(anon, `festivals/${fid}/artists`), where('isPublished', '==', true))));
  await assertFails(getDoc(doc(anon, `festivals/${fid}/artists/a2`)));
  await assertFails(getDocs(collection(anon, `festivals/${fid}/artists`)));
  await assertFails(getDocs(query(collection(anon, `festivals/${draftFid}/artists`), where('isPublished', '==', true))));
  await assertSucceeds(getDocs(query(collection(anon, `festivals/${fid}/info`), where('isPublished', '==', true), where('holdersOnly', '==', false))));
  await assertFails(getDoc(doc(anon, `festivals/${fid}/info/i2`)));
  await assertFails(getDoc(doc(anon, `festivals/${fid}/updates/u1`)));
  await assertFails(getDoc(doc(anon, `festivals/${fid}/mapPins/p1`)), 'unpublished feature');
  await assertFails(setDoc(doc(anon, `festivals/${fid}/artists/a3`), { name: 'Forged', isPublished: true }));
  await assertSucceeds(getDocs(query(collection(anon, `festivals/${fid}/vendors`), where('isPublished', '==', true))));
  await assertFails(getDoc(doc(anon, `festivals/${fid}/vendors/v2`)));
  await assertFails(setDoc(doc(anon, `festivals/${fid}/vendors/v3`), { name: 'Forged', isPublished: true }));
});

test('ticket holders unlock holders-only content; access docs are private and server-managed', async () => {
  const own = env.authenticatedContext(holder).firestore(), other = env.authenticatedContext(visitor).firestore();
  await assertSucceeds(getDoc(doc(own, `festivals/${fid}/updates/u1`)));
  await assertSucceeds(getDocs(query(collection(own, `festivals/${fid}/updates`), where('isPublished', '==', true))));
  await assertSucceeds(getDocs(query(collection(own, `festivals/${fid}/info`), where('isPublished', '==', true))));
  await assertFails(getDocs(query(collection(other, `festivals/${fid}/updates`), where('isPublished', '==', true))));
  await assertSucceeds(getDoc(doc(own, `festivalAccess/${fid}_${holder}`)));
  await assertSucceeds(getDocs(query(collection(own, 'festivalAccess'), where('uid', '==', holder))));
  await assertFails(getDoc(doc(other, `festivalAccess/${fid}_${holder}`)));
  await assertFails(setDoc(doc(other, `festivalAccess/${fid}_${visitor}`), { uid: visitor, festivalId: fid, sources: { manual: true } }));
});

test('archived festivals lock again', async () => {
  await env.withSecurityRulesDisabled(c => setDoc(doc(c.firestore(), `festivals/${fid}`), { archiveAt: inDays(-1) }, { merge: true }));
  const own = env.authenticatedContext(holder).firestore();
  await assertFails(getDoc(doc(own, `festivals/${fid}/updates/u1`)));
  await env.withSecurityRulesDisabled(c => setDoc(doc(c.firestore(), `festivals/${fid}`), { archiveAt: inDays(30) }, { merge: true }));
});

test('admins manage everything; manual grants must use the canonical id', async () => {
  const db = env.authenticatedContext(admin).firestore();
  await assertSucceeds(getDoc(doc(db, `festivals/${draftFid}`)));
  await assertSucceeds(getDocs(collection(db, `festivals/${fid}/artists`)));
  await assertSucceeds(setDoc(doc(db, `festivals/${fid}/sets/s1`), { title: 'Opening set', isPublished: true }));
  await assertSucceeds(setDoc(doc(db, `festivalAccess/${fid}_${visitor}`), { uid: visitor, festivalId: fid, sources: { manual: true } }));
  await assertFails(setDoc(doc(db, `festivalAccess/wrong-id`), { uid: visitor, festivalId: fid, sources: { manual: true } }));
  await assertSucceeds(deleteDoc(doc(db, `festivalAccess/${fid}_${visitor}`)));
});

test('people follow live festivals and keep their own schedule stars', async () => {
  const own = env.authenticatedContext(visitor).firestore(), other = env.authenticatedContext(holder).firestore();
  await assertSucceeds(setDoc(doc(own, `festivalFollows/${fid}_${visitor}`), { uid: visitor, festivalId: fid, createdAt: serverTimestamp() }));
  await assertFails(setDoc(doc(own, `festivalFollows/${draftFid}_${visitor}`), { uid: visitor, festivalId: draftFid, createdAt: serverTimestamp() }));
  await assertFails(setDoc(doc(own, `festivalFollows/${fid}_${holder}`), { uid: holder, festivalId: fid, createdAt: serverTimestamp() }));
  await assertSucceeds(getDocs(query(collection(own, 'festivalFollows'), where('uid', '==', visitor))));
  await assertFails(getDoc(doc(other, `festivalFollows/${fid}_${visitor}`)));
  await assertSucceeds(deleteDoc(doc(own, `festivalFollows/${fid}_${visitor}`)));
  await assertSucceeds(setDoc(doc(own, `festivalFavorites/${fid}_${visitor}`), { uid: visitor, festivalId: fid, setIds: ['s1'], updatedAt: serverTimestamp() }));
  await assertFails(setDoc(doc(own, `festivalFavorites/${fid}_${visitor}`), { uid: visitor, festivalId: fid, setIds: Array.from({ length: 301 }, (_, i) => `s${i}`), updatedAt: serverTimestamp() }));
  await assertFails(getDoc(doc(other, `festivalFavorites/${fid}_${visitor}`)));
});

test('push tokens: people save their own device token, never read or take others', async () => {
  const own = env.authenticatedContext(holder).firestore(), other = env.authenticatedContext(visitor).firestore();
  const anon = env.unauthenticatedContext().firestore();
  const token = `token-${run}-`.padEnd(64, 'x');
  const key = `device-${run}`;
  const row = uid => ({ uid, token, platform: 'android', updatedAt: serverTimestamp() });
  await assertFails(setDoc(doc(anon, `pushTokens/${key}`), row('nobody')));
  await assertFails(setDoc(doc(own, `pushTokens/${key}`), row(visitor)), 'cannot save as someone else');
  await assertFails(setDoc(doc(own, `pushTokens/${key}`), { ...row(holder), platform: 'fridge' }));
  await assertFails(setDoc(doc(own, `pushTokens/${key}`), { ...row(holder), extra: true }));
  await assertSucceeds(setDoc(doc(own, `pushTokens/${key}`), row(holder)));
  await assertSucceeds(getDoc(doc(own, `pushTokens/${key}`)));
  await assertFails(getDoc(doc(other, `pushTokens/${key}`)));
  await assertFails(getDocs(collection(other, 'pushTokens')));
  await assertFails(deleteDoc(doc(other, `pushTokens/${key}`)));
  // The next person to sign in on the same device takes the token over.
  await assertSucceeds(setDoc(doc(other, `pushTokens/${key}`), row(visitor)));
  await assertSucceeds(deleteDoc(doc(other, `pushTokens/${key}`)));
});

test('admin connector data is server-only, even for Pluto admins', async () => {
  const adminDb = env.authenticatedContext(admin).firestore();
  for (const path of ['mcpAdmins', 'mcpTokens', 'mcpGrants', 'mcpOAuthClients', 'mcpAuthRequests', 'mcpAuthCodes', 'mcpChanges', 'mcpAuditLog', 'mcpRateLimits']) {
    await assertFails(getDoc(doc(adminDb, `${path}/x`)), `${path} read`);
    await assertFails(setDoc(doc(adminDb, `${path}/${admin}`), { enabled: true }), `${path} write`);
  }
});
