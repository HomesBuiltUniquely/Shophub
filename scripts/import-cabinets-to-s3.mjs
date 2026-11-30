#!/usr/bin/env node
/**
 * Download cabinet .skp + preview from Google Drive, upload to S3,
 * and publish a SketchUp catalog manifest.
 *
 * Usage:
 *   node scripts/import-cabinets-to-s3.mjs --category "BASE UNIT TPE 2"
 *   node scripts/import-cabinets-to-s3.mjs --all
 *   node scripts/import-cabinets-to-s3.mjs --category "KITCHEN" --limit 20
 */
import fs from 'fs';
import path from 'path';
import { spawnSync } from 'child_process';
import { fileURLToPath } from 'url';
import { S3Client, PutObjectCommand, GetObjectCommand } from '@aws-sdk/client-s3';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const ROOT = path.resolve(__dirname, '..');
const PLUGIN = path.join(ROOT, 'sketchup-plugin');
const INDEX = path.join(PLUGIN, '_cabinet_library', 'cabinets_index.json');
const WORK = path.join(PLUGIN, '_cabinet_library', 'work');
const VENV_PYTHON = path.join(PLUGIN, '.venv', 'bin', 'python');

function loadEnv() {
  const envPath = path.join(ROOT, '.env.local');
  const out = { ...process.env };
  if (!fs.existsSync(envPath)) return out;
  for (const line of fs.readFileSync(envPath, 'utf8').split(/\r?\n/)) {
    if (!line || line.trim().startsWith('#') || !line.includes('=')) continue;
    const i = line.indexOf('=');
    const k = line.slice(0, i).trim();
    const v = line.slice(i + 1).trim().replace(/^"|"$/g, '');
    if (!(k in out) || !out[k]) out[k] = v;
  }
  return out;
}

function parseArgs(argv) {
  const args = { category: null, all: false, limit: 0, resume: true };
  for (let i = 2; i < argv.length; i++) {
    const a = argv[i];
    if (a === '--all') args.all = true;
    else if (a === '--category') args.category = argv[++i];
    else if (a === '--limit') args.limit = Number(argv[++i] || 0);
    else if (a === '--no-resume') args.resume = false;
  }
  return args;
}

function slugify(input) {
  return String(input || '')
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, '-')
    .replace(/^-+|-+$/g, '')
    .slice(0, 80);
}

function gdown(fileId, dest) {
  fs.mkdirSync(path.dirname(dest), { recursive: true });
  if (fs.existsSync(dest) && fs.statSync(dest).size > 0) return true;
  const py = fs.existsSync(VENV_PYTHON) ? VENV_PYTHON : 'python3';
  const r = spawnSync(
    py,
    ['-m', 'gdown', `https://drive.google.com/uc?id=${fileId}`, '-O', dest, '--quiet'],
    { stdio: 'pipe', encoding: 'utf8' }
  );
  if (r.status !== 0) {
    const err = (r.stderr || r.stdout || '').trim();
    throw new Error(`gdown failed for ${fileId}: ${err || r.status}`);
  }
  return true;
}

async function streamToBuffer(stream) {
  const chunks = [];
  for await (const chunk of stream) chunks.push(chunk);
  return Buffer.concat(chunks);
}

async function main() {
  const env = loadEnv();
  const args = parseArgs(process.argv);
  if (!args.all && !args.category) {
    console.error('Pass --category "BASE UNIT TPE 2" or --all');
    process.exit(1);
  }
  if (!fs.existsSync(INDEX)) {
    console.error('Missing cabinets_index.json — run Drive inventory first.');
    process.exit(1);
  }

  const region = env.AWS_REGION || 'ap-south-2';
  const bucket = env.S3_BUCKET_NAME;
  const keyPrefix = (env.S3_KEY_PREFIX || 'shophub').replace(/^\/+|\/+$/g, '');
  const publicBase =
    (env.S3_PUBLIC_BASE_URL || '').replace(/\/+$/, '') ||
    `https://${bucket}.s3.${region}.amazonaws.com`;

  const client = new S3Client({
    region,
    credentials: {
      accessKeyId: env.AWS_ACCESS_KEY_ID,
      secretAccessKey: env.AWS_SECRET_ACCESS_KEY,
    },
  });

  const index = JSON.parse(fs.readFileSync(INDEX, 'utf8'));
  let cabinets = index.cabinets || [];
  if (!args.all) {
    cabinets = cabinets.filter((c) => c.category === args.category);
  }
  if (args.limit > 0) cabinets = cabinets.slice(0, args.limit);

  const manifestKey = `${keyPrefix}/cabinets/manifest.json`;
  let existing = { items: [], updated_at: null };
  if (args.resume) {
    try {
      const got = await client.send(new GetObjectCommand({ Bucket: bucket, Key: manifestKey }));
      existing = JSON.parse((await streamToBuffer(got.Body)).toString('utf8'));
    } catch {
      existing = { items: [] };
    }
  }
  const byId = new Map((existing.items || []).map((i) => [i.id, i]));

  console.log(`Importing ${cabinets.length} cabinets → s3://${bucket}/${keyPrefix}/cabinets/`);
  let ok = 0;
  let fail = 0;

  for (let i = 0; i < cabinets.length; i++) {
    const c = cabinets[i];
    const id = `cab_${c.folder_id}`;
    if (byId.has(id) && byId.get(id).skp_url) {
      ok += 1;
      continue;
    }

    const dims = c.dims || {};
    const width = dims.width_mm || 600;
    const depth = dims.depth_mm || 580;
    const height = dims.height_mm || 720;
    const catSlug = slugify(c.category);
    const nameSlug = slugify(c.name) || `cabinet-${i + 1}`;
    const baseFolder = `cabinets/${catSlug}/${nameSlug}-${c.folder_id.slice(0, 8)}`;

    process.stdout.write(`[${i + 1}/${cabinets.length}] ${c.name} ... `);

    try {
      const skpLocal = path.join(WORK, c.folder_id, c.skp.name);
      gdown(c.skp.id, skpLocal);
      const skpBody = fs.readFileSync(skpLocal);
      const skpKey = `${keyPrefix}/${baseFolder}/${slugify(c.skp.name)}.skp`.replace(/\.skp\.skp$/, '.skp');
      await client.send(
        new PutObjectCommand({
          Bucket: bucket,
          Key: skpKey,
          Body: skpBody,
          ContentType: 'application/octet-stream',
          CacheControl: 'public, max-age=31536000, immutable',
        })
      );
      const skpUrl = `${publicBase}/${skpKey}`;

      let imageUrl = '';
      if (c.preview?.id) {
        const imgLocal = path.join(WORK, c.folder_id, c.preview.name);
        gdown(c.preview.id, imgLocal);
        const imgBody = fs.readFileSync(imgLocal);
        const ext = path.extname(c.preview.name).toLowerCase() || '.png';
        const imgKey = `${keyPrefix}/${baseFolder}/preview${ext}`;
        await client.send(
          new PutObjectCommand({
            Bucket: bucket,
            Key: imgKey,
            Body: imgBody,
            ContentType: ext === '.jpg' || ext === '.jpeg' ? 'image/jpeg' : 'image/png',
            CacheControl: 'public, max-age=31536000, immutable',
          })
        );
        imageUrl = `${publicBase}/${imgKey}`;
      }

      byId.set(id, {
        id,
        sku: `HM-${c.folder_id.slice(0, 10).toUpperCase()}`,
        name: c.name,
        category: c.category,
        path: c.path,
        price: 0,
        image: imageUrl,
        width_mm: width,
        depth_mm: depth,
        height_mm: height,
        skp_url: skpUrl,
        cabinet_type: /wall/i.test(c.name)
          ? 'wall'
          : /tall|wardrobe/i.test(c.name) || height >= 1800
            ? 'tall'
            : 'base',
        drive_folder_id: c.folder_id,
      });
      ok += 1;
      console.log('ok');
    } catch (e) {
      fail += 1;
      console.log('FAIL', e.message);
    }

    // Persist manifest every 5 items so crashes don't lose progress
    if ((i + 1) % 5 === 0 || i === cabinets.length - 1) {
      const manifest = {
        plugin: 'home-merry-sketchup',
        updated_at: new Date().toISOString(),
        count: byId.size,
        items: Array.from(byId.values()),
      };
      await client.send(
        new PutObjectCommand({
          Bucket: bucket,
          Key: manifestKey,
          Body: Buffer.from(JSON.stringify(manifest, null, 2)),
          ContentType: 'application/json',
          CacheControl: 'public, max-age=60',
        })
      );
      fs.writeFileSync(
        path.join(PLUGIN, '_cabinet_library', 'manifest.local.json'),
        JSON.stringify(manifest, null, 2)
      );
    }
  }

  console.log(`\nDone. ok=${ok} fail=${fail} manifest=s3://${bucket}/${manifestKey}`);
  console.log(`Public URL: ${publicBase}/${manifestKey}`);
}

main().catch((e) => {
  console.error(e);
  process.exit(1);
});
