# Home & Merry — SketchUp cabinet plugin

Works like Prolance for the core loop: open a catalog panel → pick a product → **place a cabinet in the SketchUp model**.

```
ShopHub /sketchup  ←── HtmlDialog bridge ──→  Ruby plugin  ──→  place_component
                         place_cabinet()              parametric carcase
                                                      or .skp download
```

Prolance itself is a large encrypted CAD suite (shutters, wardrobe internals, BOQ, 2D layouts). This plugin ships the **placement** workflow first: catalog + parametric carcase (and real `.skp` when `upload_draw` is a SketchUp file).

## Files

```
sketchup-plugin/
├── home_merry_loader.rb
└── home_merry/
    ├── main.rb              # HtmlDialog + place_cabinet bridge
    ├── cabinet_builder.rb   # Parametric carcase (W×D×H mm)
    ├── icon_small.png       # Optional 24×24
    └── icon_large.png       # Optional 32×32
```

Website routes:

- `/sketchup` — catalog UI for the plugin panel
- `/api/sketchup/catalog` — published products + dimensions for placement

## 1. Set your URL

Edit `home_merry/main.rb`:

```ruby
SHOP_URL = 'https://shophub-8eas.vercel.app'
# SHOP_URL = 'http://localhost:3000'
```

## 2. Install

**Dev (Mac):** copy `home_merry_loader.rb` + `home_merry/` into  
`~/Library/Application Support/SketchUp 2026/SketchUp/Plugins`  
(change year as needed). Restart SketchUp.

**Anywhere:** Extensions → Extension Manager → Install Extension → pick `home_merry.rbz`.

## 3. Use

1. **Extensions → Home & Merry Cabinets** (or toolbar).
2. Sign in inside the panel if asked.
3. Click **Place in SketchUp**.
4. Click in the model to drop the cabinet (same as Prolance’s place tool).

- If the product has a `.skp` URL in `upload_draw`, that model is loaded.
- Otherwise a carcase is built from **width × length × height** (cm → mm): width × depth × height.

## 4. Package `.rbz`

```bash
cd sketchup-plugin
zip -r home_merry.rbz home_merry_loader.rb home_merry
```

Confirm the zip root contains the loader and `home_merry/` (not an extra nested folder).

## Notes

- Deploy ShopHub so `/sketchup` is live before testers open the panel.
- Login / OAuth may need the system browser (`open_external` callback).
- Keep the panel around **450–480px** wide.
- Ruby errors: **Window → Ruby Console**.
