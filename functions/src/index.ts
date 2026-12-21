import { readFileSync } from "node:fs";
import { join } from "node:path";
import compression from "compression";
import express, { type Request, type Response } from "express";
import { getApps, initializeApp } from "firebase-admin/app";
import { getFirestore } from "firebase-admin/firestore";
import { onRequest } from "firebase-functions/v2/https";
import nunjucks from "nunjucks";
import { waiverRouter } from "./waiver/routes";
import { ticketingRouter } from './ticketing/routes';
import { ticketingSecrets, resendWebhookSecrets } from './ticketing/config';
import { walletSecrets } from './ticketing/digital-wallet';
import { configureTrustedProxy } from './ticketing/client-identity';
import { deploymentConfig } from './deployment-config';
import { androidLinkStatements } from './android-links';
import { iosLinkAssociation } from './ios-links';
export { accountDeletionWorker, accountDeletionMaintenance } from './account-deletion-workers';
export { festivalTicketAccessWorker, festivalOrderAccessWorker, festivalPlanAccessWorker, festivalAccessBackfillWorker } from './festival-access';
export { festivalUpdatePushWorker, festivalSetReminderWorker, festivalSetChangePushWorker } from './festival-push';
export { ticketingPlanPushWorker } from './ticketing/plan-push';
export { adminMcp } from './admin-mcp';
import { legalRouter } from './legal-pages';
export { ticketingFinancialWorker, ticketingFinancialBackfillWorker, ticketingMaintenance, ticketingCheckoutExpiry, ticketingWebhookWorker, ticketingEmailWorker, ticketingCampaignWorker, ticketingRecoveryRequestWorker, ticketingCommunicationMaintenance, ticketingEmailMaintenance, ticketingHealthMaintenance } from './ticketing/workers';
import { normalizeRental, groupRentals, sortRentals, rentalContactEmail, type PublicRental } from './rentals-data';
import { seedRentals } from './rentals-seed';
import { inquiryBody, submitInquiry, type InquiryResult } from './rental-inquiry';
import { securityHeaders } from './security-headers';
import { loadFestivalCalendar, parseSetIds } from './festival-calendar';
import { loadHomepageEvents } from './public-events';
import {
  docsForLinks,
  fallbackEvents,
  homepageEvents,
  mergeLinks,
  publicHtmlCacheControl,
  serializeJsonLd,
  type PublicEvent,
  type PublicLink,
} from "./public-data";

if (!getApps().some((app) => app.name === '[DEFAULT]')) initializeApp();

const db = getFirestore();
const appStores = {
  googlePlay: 'https://play.google.com/store/apps/details?id=events.pluto.app&pcampaignid=web_share',
  appStore: 'https://apps.apple.com/us/app/pluto-events/id6821441318',
};
const runtimeRoot = __dirname;
const templates = join(runtimeRoot, "templates");
const manaFest = JSON.parse(
  readFileSync(join(runtimeRoot, "content/manafest.json"), "utf8"),
) as Record<string, unknown>;
const manaFestArchive = manaFest.archive as {
  description: string;
  highlights: { src: string }[];
};
const initialRentals = JSON.parse(readFileSync(join(runtimeRoot, 'content/initial-inventory.json'), 'utf8')) as Array<Record<string, unknown>>;
let rentalsInitialized: Promise<unknown> | undefined;

async function ensureRentalsInitialized() {
  // Import once, using the same transaction marker as the admin editor.
  rentalsInitialized ??= seedRentals(db, initialRentals);
  try { await rentalsInitialized; }
  catch (error) { rentalsInitialized = undefined; throw error; }
}

const app = express();
configureTrustedProxy(app);
app.use(compression());
app.use(securityHeaders);
const env = nunjucks.configure(templates, { autoescape: true, noCache: true });
env.express(app);
app.set('nunjucksEnv', env);
app.set("view engine", "njk");

async function loadEvents(): Promise<PublicEvent[]> {
  if (process.env.PUBLIC_SITE_PREVIEW === "true") return fallbackEvents;
  try {
    return await loadHomepageEvents(db, deploymentConfig().baseUrl);
  } catch (error) {
    console.error("Unable to load homepage events", error);
    return fallbackEvents;
  }
}

async function loadLinks(): Promise<PublicLink[]> {
  if (process.env.PUBLIC_SITE_PREVIEW === "true") return mergeLinks([]);
  try {
    const snapshot = await db.collection("linksPageItems").get();
    return mergeLinks(docsForLinks(snapshot.docs));
  } catch (error) {
    console.error("Unable to load linksPageItems", error);
    return mergeLinks([]);
  }
}

function pageMeta(path: string) {
  if (path === '/download') {
    return {
      title: 'Get the Pluto Events App | Pluto Events',
      description: 'Discover Pluto events, keep tickets and RSVPs on your phone, and earn Pluto Points. Get the free Pluto Events app.',
      canonical: 'https://pluto.events/download',
      image: 'https://pluto.events/assets/images/pluto-preview.jpg',
    };
  }
  if (path === '/rentals') {
    return {
      title: 'Sound System, Laser & Generator Rentals in Asheville | Pluto Events',
      description: 'Rent a BASSBOSS sound system, stage lasers, DJ gear, string lights or a 16kW generator in Asheville and Western North Carolina. Get a quote from Pluto Events.',
      canonical: 'https://pluto.events/rentals',
      image: 'https://pluto.events/gallery/manafest-2026/manafest-2026-forest-dance-floor.webp',
    };
  }
  if (path === "/manafest") {
    return {
      title: manaFest.status === "archived" ? "ManaFest 2026 Memories | Pluto Events" : "ManaFest 2026 | Pluto Events",
      description: manaFest.status === "archived" ? manaFestArchive.description : manaFest.description,
      canonical: "https://pluto.events/manafest",
      image: manaFest.status === "archived" ? `https://pluto.events/gallery/manafest-2026/${manaFestArchive.highlights[0].src}` : "https://pluto.events/assets/images/manafest-flyer.webp",
    };
  }
  if (path === "/links") {
    return {
      title: "Pluto Events Links",
      description: "Tickets, social channels, artists, and official Pluto Events links.",
      canonical: "https://pluto.events/links",
      image: "https://pluto.events/assets/images/pluto-preview.jpg",
    };
  }
  return {
    title: "Pluto Events | Underground Events in Asheville",
    description: "Underground parties, camping festivals, and special events from Pluto Events.",
    canonical: "https://pluto.events/",
    image: "https://pluto.events/assets/images/pluto-preview.jpg",
  };
}

function commonContext(path: string) {
  const deployment = deploymentConfig();
  const googleAnalyticsId = deployment.web.measurementId || '';
  const [firestoreHost, firestorePort] = (process.env.FIRESTORE_EMULATOR_HOST || "").split(":");
  const firebaseConfig = {
    ...deployment.web,
    ...(deployment.appCheckSiteKey ? { appCheckSiteKey: deployment.appCheckSiteKey } : {}),
    ...(process.env.FIREBASE_AUTH_EMULATOR_HOST ? { authEmulatorUrl: `http://${process.env.FIREBASE_AUTH_EMULATOR_HOST}` } : {}),
    ...(firestoreHost ? { firestoreEmulator: { host: firestoreHost, port: Number(firestorePort) } } : {}),
  };
  return {
    path,
    appStores,
    assetVersion: deployment.revision,
    meta: Object.fromEntries(Object.entries(pageMeta(path)).map(([key, value]) => [key, typeof value === 'string' ? value.replaceAll('https://pluto.events', deployment.baseUrl) : value])),
    googleAnalyticsId,
    firebaseConfigJson: serializeJsonLd(firebaseConfig),
  };
}

app.use((request, response, next) => {
  if (deploymentConfig().environment !== 'production') response.set('X-Robots-Tag', 'noindex, nofollow');
  response.set("Cache-Control", publicHtmlCacheControl);
  response.set("Content-Type", "text/html; charset=utf-8");
  next();
});

app.use(legalRouter(commonContext));
app.use("/manafest-waiver", waiverRouter(commonContext));
app.use(ticketingRouter(commonContext));

app.get('/.well-known/assetlinks.json', (_request, response) => {
  response.type('application/json').set('Cache-Control', 'public, max-age=300')
    .json(androidLinkStatements(deploymentConfig().environment));
});

app.get('/.well-known/apple-app-site-association', (_request, response) => {
  response.type('application/json').set('Cache-Control', 'public, max-age=300')
    .json(iosLinkAssociation(deploymentConfig().environment));
});

app.get('/festival-calendar/:file', async (request: Request, response: Response) => {
  const match = /^([A-Za-z0-9_-]{1,64})\.ics$/.exec(String(request.params.file || ''));
  const ics = match ? await loadFestivalCalendar(db, match[1], parseSetIds(request.query.sets), deploymentConfig().baseUrl) : null;
  if (!ics) {
    response.status(404).type('text/plain').set('Cache-Control', 'no-store').send('This schedule is not available.');
    return;
  }
  response.status(200).type('text/calendar; charset=utf-8')
    .set('Cache-Control', 'public, max-age=300')
    .set('Content-Disposition', `inline; filename="${match![1]}.ics"`)
    .send(ics);
});

app.get("/", async (_request: Request, response: Response) => {
  const events = homepageEvents(await loadEvents(), manaFest.status === "archived");
  const jsonLd = serializeJsonLd([
    {
      "@context": "https://schema.org",
      "@type": "Organization",
      name: "Pluto Events",
      url: "https://pluto.events/",
      logo: "https://pluto.events/assets/images/pluto-logo.webp",
      sameAs: [
        "https://instagram.com/pluto.events.avl/",
        "https://www.facebook.com/people/Pluto-Events/100095100467395/",
        "https://www.tiktok.com/@pluto.events",
      ],
    },
    {
      "@context": "https://schema.org",
      "@type": "WebSite",
      name: "Pluto Events",
      url: "https://pluto.events/",
    },
  ]);
  response.render("home", { ...commonContext("/"), events, jsonLd });
});

app.get("/manafest", (_request: Request, response: Response) => {
  if (manaFest.status === "archived") {
    const jsonLd = serializeJsonLd({
      "@context": "https://schema.org",
      "@type": "WebPage",
      name: "ManaFest 2026 Memories",
      description: manaFestArchive.description,
      url: "https://pluto.events/manafest",
      primaryImageOfPage: `https://pluto.events/gallery/manafest-2026/${manaFestArchive.highlights[0].src}`,
      about: {
        "@type": "MusicEvent",
        name: manaFest.name,
        startDate: manaFest.startDate,
        endDate: manaFest.endDate,
        location: { "@type": "Place", name: manaFest.venue },
      },
    });
    response.render("manafest", { ...commonContext("/manafest"), manaFest, jsonLd });
    return;
  }
  const jsonLd = serializeJsonLd({
    "@context": "https://schema.org",
    "@type": "MusicEvent",
    name: manaFest.name,
    description: manaFest.description,
    startDate: `${manaFest.startDate}T00:00:00-04:00`,
    endDate: `${manaFest.endDate}T23:59:59-04:00`,
    eventAttendanceMode: "https://schema.org/OfflineEventAttendanceMode",
    eventStatus: "https://schema.org/EventScheduled",
    image: ["https://pluto.events/assets/images/manafest-flyer.webp"],
    location: {
      "@type": "Place",
      name: manaFest.venue,
      address: {
        "@type": "PostalAddress",
        addressLocality: manaFest.locality,
        addressRegion: manaFest.region,
        addressCountry: "US",
      },
    },
    offers: {
      "@type": "Offer",
      url: manaFest.ticketUrl,
      availability: "https://schema.org/InStock",
    },
    organizer: {
      "@type": "Organization",
      name: "Pluto Events",
      url: "https://pluto.events/",
    },
  });
  response.render("manafest", { ...commonContext("/manafest"), manaFest, jsonLd });
});

app.get("/links", async (_request: Request, response: Response) => {
  const links = await loadLinks();
  const groupedLinks = links.reduce<Record<string, PublicLink[]>>((groups, link) => {
    const heading = link.sectionHeading || "Pluto online";
    (groups[heading] ??= []).push(link);
    return groups;
  }, {});
  response.render("links", {
    ...commonContext("/links"),
    groupedLinks,
    jsonLd: serializeJsonLd({
      "@context": "https://schema.org",
      "@type": "Organization",
      name: "Pluto Events",
      url: "https://pluto.events/",
    }),
  });
});

app.get('/download', (_request, response) => {
  response.render('download', commonContext('/download'));
});

app.get('/__deployment', (_request, response) => {
  const config = deploymentConfig();
  response.set('Cache-Control', 'no-store').json({ environment: config.environment, projectId: config.web.projectId,
    revision: config.revision, paymentMode: process.env.TICKETING_MODE || 'test',
    ...(config.environment === 'emulator' ? { previewInstance: process.env.PLUTO_CI_PREVIEW_ID || '' } : {}) });
});

async function renderRentals(response: Response, inquiry?: InquiryResult) {
  // The quote form checks Origin, which "no-referrer" would turn into "null".
  response.set('Referrer-Policy', 'same-origin');
  let rentals: PublicRental[] = [];
  let rentalsUnavailable = false;
  try {
    if (process.env.PUBLIC_SITE_PREVIEW === 'true' && !process.env.FIRESTORE_EMULATOR_HOST) {
      rentals = initialRentals.map((item) => normalizeRental(item.id as string, item)).filter((item): item is PublicRental => item !== null);
    } else {
      await ensureRentalsInitialized();
      const snapshot = await db.collection('rentalItems').where('isActive', '==', true).get();
      rentals = snapshot.docs.map((doc) => normalizeRental(doc.id, doc.data())).filter((item): item is PublicRental => item !== null);
    }
  } catch (error) {
    console.error('Unable to load rentalItems', error);
    rentalsUnavailable = true;
    response.status(503).set('Cache-Control', 'no-store');
  }
  response.render('rentals', {
    ...commonContext('/rentals'), rentalContactEmail,
    rentalGroups: groupRentals(rentals), rentalsUnavailable, inquiry,
    rentalTitles: sortRentals(rentals).map(rental => rental.title),
    jsonLd: serializeJsonLd({
      '@context': 'https://schema.org', '@type': 'CollectionPage',
      name: 'Pluto Equipment Rentals', url: 'https://pluto.events/rentals',
      description: pageMeta('/rentals').description,
    }),
  });
}

app.get('/rentals', async (_request: Request, response: Response) => { await renderRentals(response); });
// A plain form post, so requests work without JavaScript and in in-app browsers.
app.post('/rentals', inquiryBody, async (request: Request, response: Response) => {
  const inquiry = await submitInquiry(request, db);
  response.status(inquiry.status).set('Cache-Control', 'private, no-store');
  await renderRentals(response, inquiry);
});

app.use((_request: Request, response: Response) => {
  response.status(404).render("404", {
    ...commonContext("/404"),
    jsonLd: "",
  });
});

export { app };
export const publicSite = onRequest(
  { region: "us-central1", memory: "512MiB", cpu: 1, minInstances: 0, maxInstances: 10, concurrency: 8, secrets: [...ticketingSecrets, ...walletSecrets, ...resendWebhookSecrets] },
  app,
);
