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
    price: Number(row.unit_price ?? row.price ?? 0) || 0,
    image: String(row.primary_image || row.image_url || '').trim(),
    width_mm: widthMm,
    depth_mm: depthMm,
    height_mm: heightMm,
    skp_url: skpUrl,
    cabinet_type: inferCabinetType(name, heightMm),
  };
}

export async function GET(request: NextRequest) {
  try {
    await ensureAuthSchema();
    const session = getSessionFromRequest(request);
    if (!session) {
      return NextResponse.json({ error: 'Sign in required.', items: [] }, { status: 401 });
    }

    const { searchParams } = request.nextUrl;
    const q = String(searchParams.get('q') || '').trim().toLowerCase();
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

    let items = (Array.isArray(rows) ? rows : []).map((row: any) =>
      mapRow({
        ...row,
        unit_price: row.selling_price,
        upload_draw: row.upload_draw || '',
      })
    );

    if (q) {
      items = items.filter((item: CatalogItem) => {
        const hay = `${item.name} ${item.sku} ${item.category}`.toLowerCase();
        return hay.includes(q);
      });
    }

    // Prefer furniture-like items; keep services out of cabinet placer
    items = items.filter((item: CatalogItem) => {
      const n = `${item.name} ${item.category}`.toLowerCase();
      return !n.includes('service') && !n.includes('consultation') && !n.includes('warranty');
    });

    return NextResponse.json({
      items,
      count: items.length,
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
