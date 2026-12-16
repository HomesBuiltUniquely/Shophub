import { NextRequest, NextResponse } from 'next/server';
import { getSessionFromRequest } from '@/lib/auth/account';
import { ensureAuthSchema } from '@/lib/auth/ensure';
import { getHomesMerryDbPool } from '@/lib/db/homesmerry';

export const runtime = 'nodejs';
export const dynamic = 'force-dynamic';

type CatalogItem = {
  id: string;
  sku: string;
  name: string;
  category: string;
  path: string;
  price: number;
  image: string;
  width_mm: number;
  depth_mm: number;
  height_mm: number;
  skp_url: string;
  cabinet_type: string;
};

function cmToMm(cm: unknown, fallbackMm: number) {
  const n = Number(cm);
  if (!Number.isFinite(n) || n <= 0) return fallbackMm;
  return Math.round(n * 10);
}

function inferCabinetType(name: string, heightMm: number) {
  const n = name.toLowerCase();
  if (n.includes('wall') || n.includes('upper') || n.includes('hood')) return 'wall';
  if (n.includes('wardrobe') || n.includes('tall') || n.includes('pantry') || heightMm >= 1800) return 'tall';
  return 'base';
}

function mapRow(row: any): CatalogItem {
  const name = String(row.offering_name || row.name || 'Cabinet').trim();
  const widthMm = cmToMm(row.width_cm, 600);
  const depthMm = cmToMm(row.length_cm, 580);
  const heightMm = cmToMm(row.height_cm, 720);
  const draw = String(row.upload_draw || '').trim();
  const skpUrl = /\.skp(\?|$)/i.test(draw) ? draw : '';
  const sku = String(row.sku_id || row.sku || row.prod_id || '').trim();
  const id = String(row.prod_id || sku || name).trim();

  return {
    id,
    sku,
    name,
    category: String(row.category || row.room_type || row.room || 'Cabinetry').trim() || 'Cabinetry',
    path: String(row.path || '').trim(),
    price: Number(row.unit_price ?? row.price ?? 0) || 0,
    image: String(row.primary_image || row.image_url || '').trim(),
    width_mm: widthMm,
    depth_mm: depthMm,
    height_mm: heightMm,
    skp_url: skpUrl,
    cabinet_type: inferCabinetType(name, heightMm),
  };
}

function manifestUrl() {
  const configured = process.env.CABINET_MANIFEST_URL?.trim();
  if (configured) return configured;
  const bucket = process.env.S3_BUCKET_NAME?.trim();
  const region = process.env.AWS_REGION || 'ap-south-2';
  const prefix = (process.env.S3_KEY_PREFIX || 'shophub').replace(/^\/+|\/+$/g, '');
  const base =
    process.env.S3_PUBLIC_BASE_URL?.replace(/\/+$/, '') ||
    (bucket ? `https://${bucket}.s3.${region}.amazonaws.com` : '');
  if (!base) return '';
  return `${base}/${prefix}/cabinets/manifest.json`;
}

async function loadS3Cabinets(): Promise<CatalogItem[]> {
  const url = manifestUrl();
  if (!url) return [];
  try {
    const res = await fetch(url, { cache: 'no-store' });
    if (!res.ok) return [];
    const json = await res.json();
    const items = Array.isArray(json?.items) ? json.items : [];
    return items
      .map((row: any): CatalogItem => ({
        id: String(row.id || row.sku || row.name || '').trim(),
        sku: String(row.sku || '').trim(),
        name: String(row.name || 'Cabinet').trim(),
        category: String(row.category || 'Cabinetry').trim() || 'Cabinetry',
        path: String(row.path || '').trim(),
        price: Number(row.price ?? 0) || 0,
        image: String(row.image || '').trim(),
        width_mm: Number(row.width_mm ?? 600) || 600,
        depth_mm: Number(row.depth_mm ?? 580) || 580,
        height_mm: Number(row.height_mm ?? 720) || 720,
        skp_url: String(row.skp_url || '').trim(),
        cabinet_type: String(row.cabinet_type || inferCabinetType(String(row.name || ''), Number(row.height_mm) || 720)),
      }))
      .filter((item: CatalogItem) => item.id && item.name && item.skp_url);
  } catch (error) {
    console.warn('[API /api/sketchup/catalog] S3 manifest skipped:', (error as Error)?.message || error);
    return [];
  }
}

async function loadDbCabinets(request: NextRequest): Promise<CatalogItem[]> {
  try {
    await ensureAuthSchema();
    const session = getSessionFromRequest(request);
    if (!session) return [];

    const pool = getHomesMerryDbPool();
    const [rows]: any = await pool.query(
      `SELECT prod_id, sku_id, offering_name, category, selling_price, primary_image,
              length_cm, width_cm, height_cm, is_published, approval_status,
              publishing_status, offering_type
       FROM product
       WHERE CAST(is_published AS UNSIGNED) = 1
         AND (approval_status IS NULL OR approval_status = 'APPROVED' OR approval_status = '')
         AND (publishing_status IS NULL OR publishing_status IN ('PUBLISHED', ''))
       ORDER BY prod_id DESC
       LIMIT 300`
    );

    return (Array.isArray(rows) ? rows : [])
      .map((row: any) =>
        mapRow({
          ...row,
          unit_price: row.selling_price,
          upload_draw: row.upload_draw || '',
        })
      )
      .filter((item: CatalogItem) => {
        const n = `${item.name} ${item.category}`.toLowerCase();
        return !n.includes('service') && !n.includes('consultation') && !n.includes('warranty');
      });
  } catch (error) {
    console.warn('[API /api/sketchup/catalog] DB catalog skipped:', (error as Error)?.message || error);
    return [];
  }
}

export async function GET(request: NextRequest) {
  try {
    const { searchParams } = request.nextUrl;
    const q = String(searchParams.get('q') || '').trim().toLowerCase();

    const [s3Items, dbItems] = await Promise.all([loadS3Cabinets(), loadDbCabinets(request)]);
    const merged = new Map<string, CatalogItem>();
    for (const item of dbItems) merged.set(item.id, item);
    // S3 library wins when both exist (real .skp placement)
    for (const item of s3Items) merged.set(item.id, item);

    let items = Array.from(merged.values());
    if (q) {
      items = items.filter((item) => {
        const hay = `${item.name} ${item.sku} ${item.category}`.toLowerCase();
        return hay.includes(q);
      });
    }

    return NextResponse.json({
      items,
      count: items.length,
      sources: { s3: s3Items.length, db: dbItems.length },
      plugin: 'home-merry-sketchup',
    });
  } catch (error: any) {
    console.error('[API /api/sketchup/catalog]', error);
    return NextResponse.json(
      { error: error?.message || 'Failed to load catalog', items: [] },
      { status: 500 }
    );
  }
}
