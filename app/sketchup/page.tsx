'use client';

import React, { useCallback, useEffect, useMemo, useState } from 'react';

type CatalogItem = {
  id: string;
  sku: string;
  name: string;
  category: string;
  path?: string;
  price: number;
  image: string;
  width_mm: number;
  depth_mm: number;
  height_mm: number;
  skp_url: string;
  cabinet_type: string;
};

declare global {
  interface Window {
    sketchup?: {
      place_cabinet?: (payload: string, opts?: { onCompleted?: () => void }) => void;
      resize_cabinet?: (payload: string, opts?: { onCompleted?: () => void }) => void;
      get_selection?: () => void;
      open_external?: (path: string) => void;
      ready?: () => void;
      ping?: () => void;
    };
    __HM_SKETCHUP__?: boolean;
    __hmCabinetSelected?: (payload: PlacedCabinet | null) => void;
  }
}

type PlacedCabinet = {
  pid?: number;
  id?: string;
  sku?: string;
  name?: string;
  image?: string;
  skp_url?: string;
  cabinet_type?: string;
  width_mm: number;
  depth_mm: number;
  height_mm: number;
  placed?: boolean;
}

const ROOM_ORDER = [
  'KITCHEN',
  'GOLA KITCHEN',
  'CIVIL KITCHEN',
  'BASE UNIT TPE 2',
  'BEDROOM',
  'LIVING',
];

function isSketchUp() {
  if (typeof window === 'undefined') return false;
  return Boolean(window.sketchup?.place_cabinet) || Boolean(window.__HM_SKETCHUP__);
}

function titleCase(value: string) {
  return value
    .toLowerCase()
    .split(/\s+/)
    .filter(Boolean)
    .map((w) => w.charAt(0).toUpperCase() + w.slice(1))
    .join(' ');
}

function roomLabel(name: string) {
  const map: Record<string, string> = {
    KITCHEN: 'Kitchen',
    'GOLA KITCHEN': 'Gola Kitchen',
    'CIVIL KITCHEN': 'Civil Kitchen',
    'BASE UNIT TPE 2': 'Base Units (Type 2)',
    BEDROOM: 'Bedroom',
    LIVING: 'Living',
  };
  return map[name] || titleCase(name);
}

function unitTypeOf(item: CatalogItem) {
  const parts = String(item.path || '')
    .split('/')
    .map((p) => p.trim())
    .filter(Boolean);
  if (parts.length >= 2 && parts[1] && parts[1] !== item.name) return parts[1];
  return item.cabinet_type === 'wall' ? 'WALL UNITS' : item.cabinet_type === 'tall' ? 'TALL UNITS' : 'BASE UNITS';
}

function clamp(n: number, min: number, max: number) {
  return Math.min(max, Math.max(min, n));
}

function previewScale(current: number, fallback: number) {
  const base = fallback > 0 ? fallback : 1;
  const value = current > 0 ? current : base;
  return value / base;
}

function parseMm(text: string, fallback: number) {
  const n = Number(text);
  return Number.isFinite(n) && n > 0 ? n : fallback;
}

function digitsOnly(value: string) {
  return value.replace(/[^\d]/g, '').slice(0, 5);
}

export default function SketchUpCatalogPage() {
  const [items, setItems] = useState<CatalogItem[]>([]);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState('');
  const [inSketchUp, setInSketchUp] = useState(false);
  const [roomType, setRoomType] = useState('KITCHEN');
  const [unitType, setUnitType] = useState('ALL');
  const [search, setSearch] = useState('');
  const [selected, setSelected] = useState<CatalogItem | null>(null);
  const [widthText, setWidthText] = useState('600');
  const [depthText, setDepthText] = useState('580');
  const [heightText, setHeightText] = useState('720');
  const [placing, setPlacing] = useState(false);
  const [editingPlaced, setEditingPlaced] = useState(false);
  const [status, setStatus] = useState('');

  useEffect(() => {
    const mark = () => {
      setInSketchUp(isSketchUp());
      try {
        window.sketchup?.get_selection?.();
      } catch {
        // ignore
      }
    };
    mark();
    window.addEventListener('hm-sketchup-ready', mark);
    try {
      window.sketchup?.ready?.();
      window.sketchup?.get_selection?.();
    } catch {
      // ignore
    }
    const t = window.setInterval(mark, 800);
    return () => {
      window.removeEventListener('hm-sketchup-ready', mark);
      window.clearInterval(t);
    };
  }, []);

  useEffect(() => {
    window.__hmCabinetSelected = (payload) => {
      if (!payload) {
        setEditingPlaced((wasEditing) => {
          if (wasEditing) setSelected(null);
          return false;
        });
        return;
      }
      const item: CatalogItem = {
        id: String(payload.pid || payload.id || payload.sku || payload.name || 'placed'),
        sku: String(payload.sku || ''),
        name: String(payload.name || 'Cabinet'),
        category: '',
        price: 0,
        image: String(payload.image || ''),
        width_mm: Number(payload.width_mm) || 600,
        depth_mm: Number(payload.depth_mm) || 580,
        height_mm: Number(payload.height_mm) || 720,
        skp_url: String(payload.skp_url || ''),
        cabinet_type: String(payload.cabinet_type || 'base'),
      };
      setSelected(item);
      setEditingPlaced(true);
      setWidthText(String(item.width_mm));
      setDepthText(String(item.depth_mm));
      setHeightText(String(item.height_mm));
      setStatus('');
    };
    try {
      window.sketchup?.get_selection?.();
    } catch {
      // ignore
    }
    return () => {
      window.__hmCabinetSelected = undefined;
    };
  }, []);

  const load = useCallback(async () => {
    setLoading(true);
    setError('');
    try {
      const res = await fetch('/api/sketchup/catalog', { credentials: 'include', cache: 'no-store' });
      const json = await res.json();
      if (!res.ok && (!json.items || json.items.length === 0)) {
        throw new Error(json?.error || 'Failed to load catalog');
      }
      const list: CatalogItem[] = Array.isArray(json.items) ? json.items : [];
      setItems(list);
      const rooms = Array.from(new Set(list.map((i) => i.category)));
      const preferred = ROOM_ORDER.find((r) => rooms.includes(r)) || rooms[0] || 'KITCHEN';
      setRoomType(preferred);
    } catch (e: any) {
      setError(e?.message || 'Failed to load catalog');
      setItems([]);
    } finally {
      setLoading(false);
    }
  }, []);

  useEffect(() => {
    load();
  }, [load]);

  const rooms = useMemo(() => {
    const set = new Set(items.map((i) => i.category).filter(Boolean));
    return ROOM_ORDER.filter((r) => set.has(r)).concat(
      Array.from(set)
        .filter((r) => !ROOM_ORDER.includes(r))
        .sort()
    );
  }, [items]);

  const unitTypes = useMemo(() => {
    const counts = new Map<string, number>();
    for (const item of items) {
      if (item.category !== roomType) continue;
      const ut = unitTypeOf(item);
      counts.set(ut, (counts.get(ut) || 0) + 1);
    }
    return Array.from(counts.entries())
      .map(([name, count]) => ({ name, count }))
      .sort((a, b) => a.name.localeCompare(b.name));
  }, [items, roomType]);

  useEffect(() => {
    setUnitType('ALL');
    setSelected(null);
    setSearch('');
  }, [roomType]);

  const filtered = useMemo(() => {
    let list = items.filter((i) => i.category === roomType);
    if (unitType !== 'ALL') list = list.filter((i) => unitTypeOf(i) === unitType);
    const q = search.trim().toLowerCase();
    if (q) {
      list = list.filter((i) => `${i.name} ${i.sku} ${unitTypeOf(i)}`.toLowerCase().includes(q));
    }
    return list;
  }, [items, roomType, unitType, search]);

  const openItem = (item: CatalogItem) => {
    setSelected(item);
    setEditingPlaced(false);
    setWidthText(String(item.width_mm || 600));
    setDepthText(String(item.depth_mm || 580));
    setHeightText(String(item.height_mm || 720));
    setStatus('');
  };

  const place = (mode: 'free' | 'left' | 'right' = 'free') => {
    if (!selected) return;
    if (!window.sketchup?.place_cabinet) {
      setStatus('Open this page from the Home & Merry SketchUp plugin to place cabinets.');
      return;
    }
    const payload = JSON.stringify({
      id: selected.id,
      sku: selected.sku,
      name: selected.name,
      width_mm: parseMm(widthText, selected.width_mm),
      depth_mm: parseMm(depthText, selected.depth_mm),
      height_mm: parseMm(heightText, selected.height_mm),
      shelves: selected.cabinet_type === 'tall' ? 4 : 1,
      cabinet_type: selected.cabinet_type,
      skp_url: selected.skp_url || '',
      image: selected.image || '',
      place_mode: mode,
    });
    setPlacing(true);
    setStatus('Click in the SketchUp model to place the cabinet.');
    try {
      window.sketchup.place_cabinet(payload, {
        onCompleted: () => {
          setPlacing(false);
          setStatus(`${selected.name} ready — click in the model.`);
        },
      });
    } catch (e: any) {
      setPlacing(false);
      setStatus(e?.message || 'Place failed');
    }
  };

  const saveChanges = () => {
    if (!selected) return;
    if (!window.sketchup?.resize_cabinet) {
      setStatus('Open this page from the Home & Merry SketchUp plugin to update cabinets.');
      return;
    }
    const payload = JSON.stringify({
      width_mm: parseMm(widthText, selected.width_mm),
      depth_mm: parseMm(depthText, selected.depth_mm),
      height_mm: parseMm(heightText, selected.height_mm),
    });
    setPlacing(true);
    setStatus('Updating cabinet dimensions…');
    try {
      window.sketchup.resize_cabinet(payload, {
        onCompleted: () => {
          setPlacing(false);
          setSelected((prev) =>
            prev
              ? {
                  ...prev,
                  width_mm: parseMm(widthText, prev.width_mm),
                  depth_mm: parseMm(depthText, prev.depth_mm),
                  height_mm: parseMm(heightText, prev.height_mm),
                }
              : prev
          );
          setStatus('Cabinet dimensions updated.');
        },
      });
    } catch (e: any) {
      setPlacing(false);
      setStatus(e?.message || 'Update failed');
    }
  };

  if (selected) {
    const widthMm = parseMm(widthText, selected.width_mm || 600);
    const depthMm = parseMm(depthText, selected.depth_mm || 580);
    const heightMm = parseMm(heightText, selected.height_mm || 720);
    const widthScale = clamp(previewScale(widthMm, selected.width_mm || 600), 0.45, 1.85);
    const heightScale = clamp(previewScale(heightMm, selected.height_mm || 720), 0.45, 1.85);
    const depthScale = clamp(previewScale(depthMm, selected.depth_mm || 580), 0.7, 1.35);

    return (
      <div className="min-h-screen bg-[#f7f7f8] text-[#1f2937]">
        <header className="sticky top-0 z-10 border-b border-black/10 bg-white px-4 py-3">
          <button
            type="button"
            onClick={() => {
              setSelected(null);
              setEditingPlaced(false);
            }}
            className="text-sm font-medium text-[#2563eb]"
          >
            ← From Library
          </button>
          <h1 className="mt-1 text-lg font-semibold tracking-tight">
            {editingPlaced ? 'Choose dimensions' : 'Add component'}
          </h1>
        </header>

        <main className="px-4 py-4 pb-28">
          <div className="overflow-hidden rounded-xl border border-black/10 bg-white">
            <div className="relative flex h-64 items-end justify-center overflow-hidden bg-[#eef1f4] px-4 pb-3 pt-3">
              {selected.image ? (
                // eslint-disable-next-line @next/next/no-img-element
                <img
                  src={selected.image}
                  alt=""
                  className="max-h-[170px] max-w-[62%] origin-bottom object-contain transition-transform duration-150 ease-out"
                  style={{
                    transform: `scale(${widthScale * (0.94 + 0.06 * depthScale)}, ${heightScale})`,
                  }}
                />
              ) : (
                <div className="text-sm text-black/40">No preview</div>
              )}
            </div>
            <div className="border-t border-black/10 px-4 py-3">
              <div className="text-[11px] uppercase tracking-[0.14em] text-black/40">
                {unitTypeOf(selected)}
              </div>
              <div className="mt-1 text-base font-semibold">{selected.name}</div>
              <div className="mt-1 text-[11px] text-black/45">
                {widthMm} × {depthMm} × {heightMm} mm
              </div>
            </div>
          </div>

          <section className="mt-4 rounded-xl border border-black/10 bg-white p-4">
            <h2 className="text-sm font-semibold">Choose dimensions</h2>
            <div className="mt-3 grid grid-cols-1 gap-3">
              {[
                ['Width', widthText, setWidthText, selected.width_mm],
                ['Depth', depthText, setDepthText, selected.depth_mm],
                ['Height', heightText, setHeightText, selected.height_mm],
              ].map(([label, value, setter, fallback]) => (
                <label key={String(label)} className="block text-xs font-medium text-black/55">
                  {label as string}
                  <div className="mt-1 flex items-center gap-2">
                    <input
                      type="text"
                      inputMode="numeric"
                      pattern="[0-9]*"
                      value={String(value)}
                      onChange={(e) => (setter as (n: string) => void)(digitsOnly(e.target.value))}
                      onBlur={() => {
                        const next = String(value).trim();
                        if (!next || Number(next) <= 0) {
                          (setter as (n: string) => void)(String(fallback));
                        }
                      }}
                      className="w-full rounded-lg border border-black/15 bg-white px-3 py-2 text-sm outline-none focus:border-[#2563eb]"
                    />
                    <span className="text-xs text-black/40">mm</span>
                  </div>
                </label>
              ))}
            </div>
          </section>

          {status ? (
            <div className="mt-3 rounded-lg border border-[#2563eb]/25 bg-[#2563eb]/8 px-3 py-2 text-sm text-[#1e3a8a]">
              {status}
            </div>
          ) : null}
        </main>

        <footer className="fixed bottom-0 left-0 right-0 border-t border-black/10 bg-white px-3 py-3">
          {editingPlaced ? (
            <button
              type="button"
              disabled={placing || !inSketchUp}
              onClick={saveChanges}
              className="w-full rounded-lg bg-[#1f4e79] px-2 py-2.5 text-sm font-semibold text-white disabled:opacity-40"
            >
              {placing ? 'Saving…' : 'Save Changes'}
            </button>
          ) : (
            <div className="grid grid-cols-3 gap-2">
              <button
                type="button"
                disabled={placing || !inSketchUp}
                onClick={() => place('left')}
                className="rounded-lg border border-black/15 px-2 py-2.5 text-xs font-semibold disabled:opacity-40"
              >
                On left
              </button>
              <button
                type="button"
                disabled={placing || !inSketchUp}
                onClick={() => place('free')}
                className="rounded-lg bg-[#2563eb] px-2 py-2.5 text-xs font-semibold text-white disabled:opacity-40"
              >
                {placing ? 'Placing…' : 'Place freely'}
              </button>
              <button
                type="button"
                disabled={placing || !inSketchUp}
                onClick={() => place('right')}
                className="rounded-lg border border-black/15 px-2 py-2.5 text-xs font-semibold disabled:opacity-40"
              >
                On right
              </button>
            </div>
          )}
          {!inSketchUp ? (
            <p className="mt-2 text-center text-[11px] text-black/45">Open via the SketchUp plugin to place.</p>
          ) : null}
        </footer>
      </div>
    );
  }

  return (
    <div className="min-h-screen bg-[#f7f7f8] text-[#1f2937]">
      <header className="sticky top-0 z-10 border-b border-black/10 bg-white px-4 py-3">
        <div className="text-[10px] uppercase tracking-[0.18em] text-black/40">From Library</div>
        <h1 className="mt-0.5 text-lg font-semibold tracking-tight">Add component</h1>

        <div className="mt-3 grid grid-cols-1 gap-2">
          <label className="block text-[11px] font-medium text-black/50">
            Room Type
            <select
              value={roomType}
              onChange={(e) => setRoomType(e.target.value)}
              className="mt-1 w-full rounded-lg border border-black/15 bg-white px-3 py-2 text-sm outline-none focus:border-[#2563eb]"
            >
              {rooms.map((room) => (
                <option key={room} value={room}>
                  {roomLabel(room)}
                </option>
              ))}
            </select>
          </label>

          <label className="block text-[11px] font-medium text-black/50">
            Functionality
            <select
              value={unitType}
              onChange={(e) => setUnitType(e.target.value)}
              className="mt-1 w-full rounded-lg border border-black/15 bg-white px-3 py-2 text-sm outline-none focus:border-[#2563eb]"
            >
              <option value="ALL">All unit types</option>
              {unitTypes.map((ut) => (
                <option key={ut.name} value={ut.name}>
                  {titleCase(ut.name)} ({ut.count})
                </option>
              ))}
            </select>
          </label>

          <input
            value={search}
            onChange={(e) => setSearch(e.target.value)}
            placeholder="Search"
            className="w-full rounded-lg border border-black/15 bg-white px-3 py-2 text-sm outline-none placeholder:text-black/35 focus:border-[#2563eb]"
          />
        </div>

        <div className="mt-2 text-[11px] text-black/45">
          Showing {Math.min(filtered.length, 20)}/{filtered.length} results
        </div>
        <div className="mt-1 text-[11px] text-[#2563eb]">
          Click a cabinet in the model to view and edit its dimensions.
        </div>
      </header>

      <main className="px-3 py-3 pb-8">
        {error ? (
          <div className="mb-3 rounded-lg border border-red-300 bg-red-50 px-3 py-2 text-sm text-red-700">{error}</div>
        ) : null}

        {loading ? (
          <div className="py-16 text-center text-sm text-black/45">Loading library…</div>
        ) : filtered.length === 0 ? (
          <div className="py-16 text-center text-sm text-black/45">No cabinets in this room type.</div>
        ) : (
          <ul className="space-y-2">
            {filtered.slice(0, 80).map((item) => (
              <li key={item.id}>
                <button
                  type="button"
                  onClick={() => openItem(item)}
                  className="flex w-full items-center gap-3 rounded-xl border border-black/10 bg-white p-2.5 text-left hover:border-[#2563eb]/40"
                >
                  <div className="h-[72px] w-[72px] shrink-0 overflow-hidden rounded-lg bg-[#eef1f4]">
                    {item.image ? (
                      // eslint-disable-next-line @next/next/no-img-element
                      <img src={item.image} alt="" className="h-full w-full object-cover" />
                    ) : (
                      <div className="flex h-full w-full items-center justify-center text-xs font-bold text-black/30">
                        {(item.name || 'HM').slice(0, 2).toUpperCase()}
                      </div>
                    )}
                  </div>
                  <div className="min-w-0 flex-1">
                    <div className="truncate text-sm font-semibold text-[#111827]">
                      {titleCase(unitTypeOf(item))} / {item.name}
                    </div>
                    <div className="mt-1 text-[11px] text-black/45">
                      {item.width_mm} × {item.depth_mm} × {item.height_mm} mm
                    </div>
                  </div>
                </button>
              </li>
            ))}
          </ul>
        )}
      </main>
    </div>
  );
}
