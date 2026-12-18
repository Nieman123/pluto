import sharp from 'sharp';
import { fail } from './ticketing/domain';

/** Largest photo accepted from the app, before compression. */
export const profilePhotoMaxBytes = 15 * 1024 * 1024;
/** Final square size. Shown at most ~180 px wide, so 512 covers 3x screens. */
const outputSize = 512;

export interface PhotoCrop { x: number; y: number; size: number }

const fraction = (value: unknown, label: string) => {
  if (typeof value !== 'number' || !Number.isFinite(value) || value < 0 || value > 1) fail(`Check the photo ${label}.`);
  return value as number;
};

/**
 * Turns an uploaded photo into a small square WebP data URL for the profile.
 * The crop is a square given as fractions of the upright photo's width
 * (x, size) and height (y). EXIF rotation is applied first and all metadata
 * (including GPS) is dropped.
 */
export async function processProfilePhoto(rawImage: unknown, rawCrop: unknown) {
  if (typeof rawImage !== 'string' || !rawImage) fail('Choose a photo.');
  const bytes = Buffer.from(rawImage as string, 'base64');
  if (!bytes.length) fail('Choose a photo.');
  if (bytes.length > profilePhotoMaxBytes) fail('Choose a photo smaller than 15 MB.', 413);
  const crop = rawCrop && typeof rawCrop === 'object' ? rawCrop as Record<string, unknown> : null;
  let upright: { data: Buffer; info: { width: number; height: number } };
  try {
    upright = await sharp(bytes, { limitInputPixels: 40_000_000, failOn: 'error' }).rotate().toBuffer({ resolveWithObject: true });
  } catch {
    return fail('That photo could not be read. Try a JPEG, PNG or WebP picture.');
  }
  const { width, height } = upright.info;
  let left = 0, top = 0, side = Math.min(width, height);
  if (crop) {
    const x = fraction(crop.x, 'crop'), y = fraction(crop.y, 'crop'), size = fraction(crop.size, 'crop');
    side = Math.max(1, Math.min(Math.round(size * width), width, height));
    left = Math.min(Math.max(0, Math.round(x * width)), width - side);
    top = Math.min(Math.max(0, Math.round(y * height)), height - side);
  } else {
    left = Math.floor((width - side) / 2); top = Math.floor((height - side) / 2);
  }
  const output = await sharp(upright.data)
    .extract({ left, top, width: side, height: side })
    .resize(outputSize, outputSize, { fit: 'cover', withoutEnlargement: false })
    .webp({ quality: 80, effort: 4 })
    .toBuffer();
  return { dataUrl: `data:image/webp;base64,${output.toString('base64')}`, bytes: output.length };
}
