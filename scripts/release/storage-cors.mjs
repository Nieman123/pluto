// Lets the Flutter web app read festival and event images straight from the
// project's Storage bucket. Without CORS the browser blocks the image bytes,
// so uploaded maps and photos fall back to placeholders on the web.
import { createRequire } from 'node:module';

export function storageCorsRules({ baseUrl, projectId }) {
  const origins = new Set([`https://${projectId}.web.app`, `https://${projectId}.firebaseapp.com`]);
  if (baseUrl) origins.add(new URL(baseUrl).origin);
  return [{ origin: [...origins].sort(), method: ['GET', 'HEAD'], responseHeader: ['Content-Type'], maxAgeSeconds: 3600 }];
}

async function main() {
  const bucketName = process.env.TICKETING_STORAGE_BUCKET, projectId = process.env.DEPLOY_PROJECT_ID;
  if (!bucketName || !projectId) throw new Error('TICKETING_STORAGE_BUCKET and DEPLOY_PROJECT_ID are required.');
  const { Storage } = createRequire(import.meta.url)('../../functions/node_modules/@google-cloud/storage');
  const bucket = new Storage({ projectId }).bucket(bucketName);
  const rules = storageCorsRules({ baseUrl: process.env.TICKETING_BASE_URL, projectId });
  try {
    await bucket.setCorsConfiguration(rules);
    console.log(`Storage CORS set on ${bucketName} for ${rules[0].origin.join(', ')}.`);
  } catch (error) {
    // Missing bucket permission must not block a release; say what to grant.
    console.log(`::warning::Could not set Storage CORS on ${bucketName}: ${error.message}. ` +
      'Grant the deploy service account storage.buckets.update (Storage Admin) on the bucket, or images stay blocked on the web.');
  }
}

if (import.meta.url === `file://${process.argv[1]}`) await main();
