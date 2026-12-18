const test = require('node:test');
const assert = require('node:assert');
const sharp = require('sharp');
const { processProfilePhoto } = require('../lib/profile-photo');

const photo = async (width, height, orientation) => {
  // Left half red, right half blue, so the crop position is visible in the output.
  const left = await sharp({ create: { width: Math.floor(width / 2), height, channels: 3, background: '#ff0000' } }).png().toBuffer();
  let image = sharp({ create: { width, height, channels: 3, background: '#0000ff' } }).composite([{ input: left, left: 0, top: 0 }]).jpeg();
  if (orientation) image = image.withMetadata({ orientation });
  return (await image.toBuffer()).toString('base64');
};
const pixel = async dataUrl => {
  const { data } = await sharp(Buffer.from(dataUrl.split(',')[1], 'base64')).raw().toBuffer({ resolveWithObject: true });
  return [data[0], data[1], data[2]];
};

test('profile photos come back as a small 512px square WebP', async () => {
  const result = await processProfilePhoto(await photo(3000, 2000), null);
  assert.match(result.dataUrl, /^data:image\/webp;base64,/);
  const meta = await sharp(Buffer.from(result.dataUrl.split(',')[1], 'base64')).metadata();
  assert.equal(meta.width, 512); assert.equal(meta.height, 512); assert.equal(meta.exif, undefined);
  assert.ok(result.bytes < 60000);
});

test('the crop square picks the chosen part of the photo', async () => {
  const image = await photo(3000, 2000);
  const left = await processProfilePhoto(image, { x: 0, y: 0, size: 0.4 });
  const right = await processProfilePhoto(image, { x: 0.6, y: 0, size: 0.4 });
  const [r1, , b1] = await pixel(left.dataUrl), [r2, , b2] = await pixel(right.dataUrl);
  assert.ok(r1 > 200 && b1 < 60, 'left crop is red'); assert.ok(b2 > 200 && r2 < 60, 'right crop is blue');
  // Out-of-range squares are clamped inside the photo.
  await processProfilePhoto(image, { x: 0.9, y: 0.9, size: 1 });
  await assert.rejects(processProfilePhoto(image, { x: -1, y: 0, size: 0.5 }), /Check the photo crop/);
});

test('rejects files that are not pictures or are too large', async () => {
  await assert.rejects(processProfilePhoto(Buffer.from('not an image').toString('base64'), null), /could not be read/);
  await assert.rejects(processProfilePhoto('', null), /Choose a photo/);
  await assert.rejects(processProfilePhoto(Buffer.alloc(16 * 1024 * 1024, 1).toString('base64'), null), /smaller than 15 MB/);
});
