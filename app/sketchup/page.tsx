'use client';

import React, { useCallback, useEffect, useMemo, useState } from 'react';
import Link from 'next/link';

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

declare global {
  interface Window {
    sketchup?: {
      place_cabinet?: (payload: string, opts?: { onCompleted?: () => void }) => void;
      open_external?: (path: string) => void;
      ready?: () => void;
      ping?: () => void;
    };
    __HM_SKETCHUP__?: boolean;
  }
}

function isSketchUp() {
  if (typeof window === 'undefined') return false;
  return Boolean(window.sketchup?.place_cabinet) || Boolean(window.__HM_SKETCHUP__);
}

function dimsLabel(item: CatalogItem) {
  return `${item.width_mm} × ${item.depth_mm} × ${item.height_mm} mm`;
}

export default function SketchUpCatalogPage() {
  const [items, setItems] = useState<CatalogItem[]>([]);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState('');
  const [search, setSearch] = useState('');
  const [authNeeded, setAuthNeeded] = useState(false);
  const [inSketchUp, setInSketchUp] = useState(false);
  const [placingId, setPlacingId] = useState<string | null>(null);
  const [status, setStatus] = useState('');

  useEffect(() => {
    const mark = () => setInSketchUp(isSketchUp());
    mark();
    window.addEventListener('hm-sketchup-ready', mark);
    try {
      window.sketchup?.ready?.();
    } catch {
      // not in SketchUp
    }
    const t = window.setInterval(mark, 800);
    return () => {
      window.removeEventListener('hm-sketchup-ready', mark);
      window.clearInterval(t);
    };
  }, []);

  const load = useCallback(async (q = '') => {
    setLoading(true);
    setError('');
    try {
      const params = new URLSearchParams();
      if (q.trim()) params.set('q', q.trim());
      const res = await fetch(`/api/sketchup/catalog?${params.toString()}`, {
        credentials: 'include',
        cache: 'no-store',
      });
      const json = await res.json();
      if (res.status === 401 && (!json.items || json.items.length === 0)) {
        setAuthNeeded(true);
        setItems([]);
        return;
      }
      setAuthNeeded(false);
      if (!res.ok && (!json.items || json.items.length === 0)) {
        throw new Error(json?.error || 'Failed to load catalog');
      }
      setItems(Array.isArray(json.items) ? json.items : []);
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

  const filtered = useMemo(() => {
    const q = search.trim().toLowerCase();
    if (!q) return items;
    return items.filter((item) => `${item.name} ${item.sku} ${item.category}`.toLowerCase().includes(q));
  }, [items, search]);

  const place = (item: CatalogItem) => {
    const payload = JSON.stringify({
      id: item.id,
      sku: item.sku,
      name: item.name,
      width_mm: item.width_mm,
      depth_mm: item.depth_mm,
      height_mm: item.height_mm,
      shelves: item.cabinet_type === 'tall' ? 4 : item.cabinet_type === 'wall' ? 1 : 1,
      cabinet_type: item.cabinet_type,
      skp_url: item.skp_url || '',
    });

    if (!window.sketchup?.place_cabinet) {
      setStatus('Open this page from the Home & Merry SketchUp plugin to place cabinets.');
      return;
    }

    setPlacingId(item.id);
    setStatus(`Placing ${item.name}… click in the SketchUp model.`);
    try {
      window.sketchup.place_cabinet(payload, {
        onCompleted: () => {
          setPlacingId(null);
          setStatus(`${item.name} ready — click in the model to place.`);
        },
      });
    } catch (e: any) {
      setPlacingId(null);
      setStatus(e?.message || 'Place failed');
    }
  };

  const openLogin = () => {
    if (window.sketchup?.open_external) {
      window.sketchup.open_external('/login?next=/sketchup');
      return;
    }
    window.location.href = '/login?next=/sketchup';
  };

  return (
    <div className="min-h-screen bg-[#1a1f1c] text-[#f4f0e8]">
      <header className="sticky top-0 z-10 border-b border-white/10 bg-[#1a1f1c]/95 backdrop-blur px-4 py-3">
        <div className="text-[10px] uppercase tracking-[0.22em] text-[#c4a574]">Home & Merry</div>
        <h1 className="mt-0.5 text-lg font-semibold tracking-tight">Cabinet library</h1>
        <p className="mt-1 text-xs text-white/55">
          {inSketchUp
            ? 'Pick a product, then click in the model to place it.'
            : 'Install the plugin and open Extensions → Home & Merry Cabinets.'}
        </p>
        <div className="mt-3">
          <input
            value={search}
            onChange={(e) => setSearch(e.target.value)}
            placeholder="Search cabinets…"
            className="w-full rounded-lg border border-white/15 bg-white/5 px-3 py-2 text-sm text-white outline-none placeholder:text-white/35 focus:border-[#c4a574]"
          />
        </div>
      </header>

      <main className="px-3 py-3 pb-24">
        {authNeeded && items.length === 0 ? (
          <div className="rounded-xl border border-white/10 bg-white/5 p-5 text-center">
            <p className="text-sm text-white/80">Sign in to load your published shop catalog, or wait for the S3 cabinet library.</p>
            <button
              type="button"
              onClick={openLogin}
              className="mt-4 w-full rounded-lg bg-[#c4a574] px-4 py-2.5 text-sm font-semibold text-[#1a1f1c]"
            >
              Sign in
            </button>
          </div>
        ) : null}

        {error ? (
          <div className="mb-3 rounded-lg border border-red-400/30 bg-red-500/10 px-3 py-2 text-sm text-red-100">
            {error}
          </div>
        ) : null}

        {status ? (
          <div className="mb-3 rounded-lg border border-[#c4a574]/35 bg-[#c4a574]/10 px-3 py-2 text-sm text-[#e8d5b5]">
            {status}
          </div>
        ) : null}

        {loading ? (
          <div className="py-16 text-center text-sm text-white/50">Loading catalog…</div>
        ) : filtered.length === 0 && !authNeeded ? (
          <div className="py-16 text-center text-sm text-white/50">
            No published products found. Publish offerings in ShopHub first.
          </div>
        ) : (
          <ul className="space-y-2.5">
            {filtered.map((item) => (
              <li
                key={item.id}
                className="overflow-hidden rounded-xl border border-white/10 bg-white/[0.04]"
              >
                <div className="flex gap-3 p-2.5">
                  <div className="h-20 w-20 shrink-0 overflow-hidden rounded-lg bg-[#2a322c]">
                    {item.image ? (
                      // eslint-disable-next-line @next/next/no-img-element
                      <img src={item.image} alt="" className="h-full w-full object-cover" />
                    ) : (
                      <div className="flex h-full w-full items-center justify-center text-xs font-bold text-white/30">
                        {(item.name || 'HM').slice(0, 2).toUpperCase()}
                      </div>
                    )}
                  </div>
                  <div className="min-w-0 flex-1">
                    <div className="text-[10px] uppercase tracking-[0.14em] text-white/40">
                      {item.category}
                      {item.skp_url ? ' · SKP' : ' · Parametric'}
                    </div>
                    <div className="truncate text-sm font-semibold text-white">{item.name}</div>
                    <div className="mt-0.5 text-[11px] text-white/45">{dimsLabel(item)}</div>
                    {item.price > 0 ? (
                      <div className="mt-1 text-sm font-semibold text-[#e8d5b5]">
                        ₹{item.price.toLocaleString('en-IN')}
                      </div>
                    ) : null}
                  </div>
                </div>
                <div className="border-t border-white/10 px-2.5 py-2">
                  <button
                    type="button"
                    disabled={!inSketchUp || placingId === item.id}
                    onClick={() => place(item)}
                    className="w-full rounded-lg bg-[#c4a574] px-3 py-2 text-sm font-semibold text-[#1a1f1c] disabled:cursor-not-allowed disabled:opacity-45"
                  >
                    {placingId === item.id ? 'Placing…' : inSketchUp ? 'Place in SketchUp' : 'Open via plugin'}
                  </button>
                </div>
              </li>
            ))}
          </ul>
        )}
      </main>

      <footer className="fixed bottom-0 left-0 right-0 border-t border-white/10 bg-[#141916]/95 px-4 py-2 text-center text-[11px] text-white/40">
        <Link href="/" className="hover:text-white/70">
          Full shop
        </Link>
        <span className="mx-2">·</span>
        Parametric carcase when no .skp is attached
      </footer>
    </div>
  );
}
