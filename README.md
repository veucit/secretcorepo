# Secret Co UGC Setup

A Roblox Studio plugin that prepares **hair and other rigid accessories** for Marketplace upload.
It converts the mesh, fits it inside bounds, makes the recolors, writes names and descriptions,
sets up thumbnails, validates the items and keeps an upload queue. The only manual step left is the one
Roblox reserves for you: **right-click > Save to Roblox > Avatar Item**, then confirm the fee.

**The fast path (many styles at once):** select your imported meshes and textures, open **Bulk
Import**, click **Build everything**, then **Validate & Upload > Prep next item** (or your hotkey) →
Save to Roblox → repeat. See [One-click flow](#one-click-flow).

> Plugins can't create or publish avatar items. `AssetService:CreateAssetAsync` doesn't
> support avatar asset types. This plugin doesn't try to get around that, and it doesn't use cookies
> or legacy web APIs.

---

## Install (Windows)

1. Download `build/SecretCoUGCSetup.rbxmx` from this repo.
2. Press <kbd>Win</kbd>+<kbd>R</kbd>, paste `%LOCALAPPDATA%\Roblox\Plugins` and press Enter.
   (Or in Studio, open **Plugins tab > Plugins Folder**.)
3. Copy `SecretCoUGCSetup.rbxmx` into that folder.
4. Restart Roblox Studio. A **Secret Co** toolbar appears on the **Plugins** tab. Click **UGC Setup**.

From a clone of the repo you can run this instead:
`powershell -ExecutionPolicy Bypass -File scripts\install-windows.ps1`

*(Mac: copy the file to `~/Documents/Roblox/Plugins`.)*

To update, replace the file and restart Studio. Your presets are kept: they live in Studio's plugin
settings, not in the file.

---

## Easy mode (the default screen)

The plugin opens on one simple screen. Everything else is under **Advanced tools ▸** at the top.

1. **Pick hair mesh**: choose the hair's file. **OBJ** files are read by the plugin itself. Studio
   doesn't let plugins run its FBX importer, so for **FBX** use **Home > Import 3D**, select the
   imported hair in the Explorer and click **Use selected hair**.
2. **Pick textures**: choose one PNG/JPG per color. The color name comes from the file name
   (`wolfcut_dark_brown.png` → *Dark Brown*); you can retype it.
3. **Style name** fills in from the mesh's file name; **Hair type** defaults to Wolfcut.
4. **Make everything**: uploads the mesh and textures (once; running it again re-uses them),
   makes the master, auto-fits it for the hair type (using your remembered tweak), makes every
   color with names and descriptions from your saved templates, sets thumbnail cameras and checks
   everything. A progress bar shows each step. It's one Ctrl+Z.
5. **Results**: one card per color: a green ✓ *Ready to upload*, or a red ✗ with the problem in
   plain words and a **Fix it** button where it can be fixed automatically (too big, extra objects
   or scripts, wrong settings, text, thumbnail, attachment). **Fix everything I can** does them all.
   Too many triangles or an oversized texture need a new file. The card says so.
6. **Preview on dummy** and **Tweak fit**: Up / Down / Forward / Back / Bigger / Smaller move the
   master and every color together; **Remember my tweak** saves it for that hair type.
7. **Upload**: **Get next item ready** selects the next ready color and puts its title in the box,
   selected for Ctrl+C. **Copy list for the helper** makes the list the
   [Windows upload helper](helper/README.md) reads. The same list also feeds
   [Studio Control](studio-control/README.md), which lets an AI (Claude Code on this PC, or Grok Bot) see and
   click Studio. It fills the form and never clicks Submit, pays, or deletes anything
   unless you turn on its Full Access yourself. **AI helper mode** (a tick box in this step, off by
   default) lets Studio Control on this PC (localhost only) read every item and its Ready / Needs
   fix status as text, and ask the plugin to clean, select or mark an item uploaded. Each of those
   is one undo step.

First run needs no settings: Hair, HairAttachment, Classic body scale, Wolfcut, and the Secret Co
name/description templates are the defaults. Uploads in Easy mode are real assets you own (meshes
and textures, not avatar items) and go through moderation.

---

## One-click flow

1. **Import** every mesh with **Home > Import 3D**. Upload your textures as **Images** (Asset Manager
   or Creator Hub) and name them by file, e.g. `wolfcut_black.png`, `wolfcut_brown.png`.
2. **Setup & Fit tab:** set the type, body scale and **Hair type** once (e.g. Wolfcut).
3. **Bulk Import tab:** select the imported Models/MeshParts (and any Decals/ImageLabels/StringValues
   holding texture IDs), or paste `file name = image id` lines. Click **Scan** to see the plan, then
   **Build everything**. Every style gets a fitted master and every color its own accessory, with names,
   descriptions and thumbnail cameras. Styles with only a `*_base` texture can be auto-recolored.
4. **Validate & Upload tab:** click **Prep next item** (or press your hotkey). It validates, selects the
   next Ready item and puts its title in a box, already selected. Press <kbd>Ctrl</kbd>+<kbd>C</kbd>,
   then right-click the selection > **Save to Roblox > Avatar Item**. That click is the only manual step.
5. When the batch is up, paste the new asset IDs back and click **Build tracking CSV**.

Everything the plugin changes in the place is one undo step per click (<kbd>Ctrl</kbd>+<kbd>Z</kbd>).
Your imported meshes and textures are only read, never moved, changed or deleted.

---

## Usage guide (one hair style, many colors)

**0. Import.** Use Studio's 3D importer (**Home > Import 3D**) to bring in the artist's FBX/OBJ. You
don't need to import the texture as part of the mesh. Upload each color PNG as an **Image** and copy its
asset ID. Use the Image ID, not a Decal ID.

**1. Setup & Fit tab: Style & attachment**
- Style name, e.g. `Wavy Bob`.
- Type: Hair (default), Hat, Face, Neck, Shoulder, Front, Back or Waist. The attachment list follows the
  type (HairAttachment by default).
- Body scale: Classic (default), Normal or Slender. This picks the bounds table and writes the
  `AvatarPartScaleType` value, the same as the Accessory Fitting Tool.
- Handle: **MeshPart (AFT)** (recommended) or **Part + SpecialMesh** (legacy).

**2. Make the master.** Select the imported MeshPart (or the Model the importer made, or an existing
Accessory) and click **Make master from selection**. You get
`Workspace > SecretCo UGC > Wavy Bob > _Master > Wavy Bob (Accessory)`.
- If the mesh is already sitting on the preview dummy's head, its placement is kept (this is what the
  Accessory Fitting Tool does). Otherwise it's centered in the bounds box.
- Importer leftovers (welds and so on) are removed, Material is set to Plastic and Transparency to 0.

**3. Preview & fit.** **Show preview** spawns an R15 dummy wearing a copy of the master, inside a
translucent box: green means inside bounds, red means outside. The label shows the exact overflow, e.g.
`+Y by 0.12`.
- The nudge, rotate and scale buttons edit the master. Set the step size in studs.
- **Fit inside bounds** scales down only if needed and moves the item the minimum distance to get
  inside. **Center in bounds** centers it.
- For freehand placement, move or scale the dummy's `PreviewItem` with Studio's tools, then click
  **Apply preview placement**.
- **Save fit to settings** stores the fit so a preset can restore it.
- Rotating after a tight fit can push the corners out. Click **Fit inside bounds** again.

**Auto-fit by hair type.** Pick a **Hair type** (Short messy, Wolfcut, Long wavy, Pigtails, Bun) and
click **Auto-fit (type + bounds)**. It never resizes the hair (Noah's meshes keep their size): it
centers it on the head with the right lift and pull-back for that type, then nudges it inside the
bounds (if it's bigger than the bounds it says so and leaves it to you). Fine-tune with the nudge
buttons, then click **Remember my tweak**: the next Auto-fit of that hair type (any style, and every
bulk import) starts from your adjustment's position. The preset numbers are starting points; tune them
in `src/Core/HairTypes.lua` if your artist's meshes differ.

**Multi-avatar check.** Click **Run multi-avatar check** to line up Classic, R15 default, Slender,
Wide and (if you paste a head asset ID) Dynamic head rigs at the left of the map, each wearing the
master. Each rig reports whether the hair goes inside the head or covers the face band, measured from
the real mesh vertices. Select your own rigs first to include them. **Remove check rigs** cleans up.

**Reset this style** (bottom of Setup & Fit, click twice) deletes the master and recolors of the
current style. It never touches your imports, and Ctrl+Z restores.

**4. Recolors tab.** Paste one color per line:
```
Black=rbxassetid://1234567
Dark Brown = 2345678
Pink: https://create.roblox.com/store/asset/3456789/Pink
# PBR (SurfaceAppearance mode):
Blonde=111 | normal=222 | roughness=333 | metalness=444
```
Problems are listed by line number as you type. Pick **TextureID (classic)** or
**SurfaceAppearance (PBR)**. Set the name template (default `{Style} Hair ({Color})`), the description
template, keywords and group. A live preview shows the first item's name with its character count. Then
click **Generate / update recolors**.
- Tokens: `{Style} {Color} {Group} {Type} {Index} {Count} {Keywords} {Price}`.
- Names are kept under the limit (default 50). The style words are shortened first so the color stays
  readable. Emoji, accents and unusual symbols are stripped.
- Running it again updates items in place, matched by color name. Prices and Uploaded flags are kept.
  Uploaded items are never rebuilt.
- **Smart descriptions:** put several description templates in the box separated by a line with `---`;
  recolors rotate through them. **Keywords each** gives every recolor a rotating window of that many
  words from your keyword pool (`{Keywords}`), so listings aren't identical; `{AllKeywords}` is the
  whole pool. Descriptions are cut at a word boundary to the length limit, and the preview shows the
  count.
- **Check similarity of these textures** reads every texture in the list and flags pairs that look too
  alike (see the similarity guard below).

**Generate colors from one texture** (Recolors tab). Instead of painting every color:
1. Paste the base texture's Image ID, or click **Use the master's texture as base**.
2. Pick a mode:
   - **Keep shading** (default): moves the texture's average color to the target and keeps all the
     light/dark strand detail. Best for hair.
   - **Colorize**: like Photoshop's Colorize. Takes the brightness and paints the target hue. Good for
     greyscale bases.
   - **Hue shift**: rotates the hue only. Good for stylised, already-saturated hair.
3. Pick a palette: **Basic** (black, brown, dark brown, blonde, white, pink), **Pastel**, **Goth**, or
   **Custom** (`#2B1B17, Cherry Cola=#4A0E1A, …`). *Shading x* boosts or flattens contrast.
4. **Preview colors** shows a grid of small previews, each with its auto name (nearest named hair color,
   e.g. "Platinum Blonde"; duplicates become Light/Dark or get a number) and a similarity verdict.
5. **Create & upload** recolors at full resolution and uploads each as an **Image** asset you (or your
   group) own, then adds `Name=rbxassetid://…` lines to the color list. Same-named lines are replaced.
   Click **Generate / update recolors** to build the accessories.

*Similarity guard:* colors are compared with CIEDE2000 ΔE (about 1 = barely visible, 2–10 = noticeable
side by side, 10+ = clearly different). Below **Warn ΔE** (default 12) the preview is yellow; below
**Block ΔE** (default 6) it's red and never uploaded. Each variant is compared with every earlier one
and with the base. Untick "Also upload colors flagged as close" to skip yellow ones too.

Uploads are real assets: they can't be undone with Ctrl+Z, count toward your upload limits and go
through moderation (they may show as pending for a while). Nothing is ever published as an avatar item.

**5. Thumbnail tab.** Choose a preset (Front 3/4, Front, Side, Back 3/4, Top 3/4) or set
yaw/pitch/zoom yourself. Click **Apply preset to all items**. Every recolor gets the same relative camera,
so the framing matches exactly. **Look through selected** previews the shot in the viewport.
- *Most reliable option:* frame one item with Roblox's **UGC Custom Thumbnail Tool** (Toolbox asset
  11628621048), select it, and click **Copy selected item's thumbnail to all in style**.
- **Render contact sheet** shows every recolor of the style through its own thumbnail camera in a
  grid, so you can spot framing or color problems at a glance.
- **Open showcase window** opens a separate 4:5 window with a promo layout (Grid, or Hero + strip), the
  title (defaults to the style name), color count and price. Resize it and screenshot it
  (<kbd>Win</kbd>+<kbd>Shift</kbd>+<kbd>S</kbd>) for X or TikTok.

**6. Validate & Upload tab.** Click **Validate all**. Each item gets *Ready*, *Needs fix* or *Uploaded*.
Click an item to see its checks:

| Check | Rule |
|---|---|
| Accessory / single Handle / single mesh | structure |
| Attachment | present, and the right one for the type |
| Inside bounds | per type, attachment and body scale (tables below) |
| Triangles | ≤ 4,000 (read via EditableMesh; *WARN* if unreadable) |
| Texture | ≤ 2048 px (read via EditableImage; *WARN* if unreadable) |
| No scripts, no extra parts or objects | anything not in the allowed list is reported |
| Plastic / Transparency 0 / VertexColor 1 | Marketplace requirements |
| Name / description length and characters | limits are editable |
| AvatarPartScaleType, ThumbnailConfiguration | WARN only |

*WARN* doesn't block Ready. *FAIL* does.

**7. Upload loop.** Click **Select next ready**, then right-click the selected Accessory in Explorer and
choose **Save to Roblox > Avatar Item**. Pick the asset type. Studio runs Roblox's own validation at this
point, and you can hover an error to see details. Pay the fee, then click **Mark uploaded** and
**Select next ready** again.
Before the first upload of a batch, also run Studio's built-in UGC validation from the **Avatar** tab on
one item. That is the official check.

**Prep next item** does the selecting for you: it validates items from the current selection onward,
selects the first Ready one, and puts its title in the box with the text selected for copying. Mark
uploaded records the date.

*Hotkey:* **File > Advanced > Customize Shortcuts**, search **Prep next UGC item** and bind a key
(e.g. <kbd>Ctrl</kbd>+<kbd>Shift</kbd>+<kbd>N</kbd>). It has no default key so it can't clash with
Studio's shortcuts.

**Asset IDs & tracking.** After uploading, paste the IDs or catalog links, one per line:
```
Wolfcut Hair (Black) = 1234567890          matched by item name
Brown: https://www.roblox.com/catalog/2345678901/…   matched by color (if unique)
3456789012                                  next item in upload order
```
**Apply IDs** stores them (and marks those items uploaded). **Build tracking CSV** gives
`Name,Color,Asset ID,Price,Date,URL` for a spreadsheet. **CSV as script** opens it in a script tab.

**8. Export.** **Build export** fills a box you can copy (<kbd>Ctrl</kbd>+<kbd>A</kbd>,
<kbd>Ctrl</kbd>+<kbd>C</kbd>), as text blocks or TSV for Sheets. **Open as script** puts the same text in
`ServerStorage.SecretCoUGC_Export`, which is safe to delete. Prices default to 65 and can be edited per
row.

**Pricing tab.**
- *Break-even calculator* (offline): variants (defaults to the style's item count), price, price floor,
  upload fee (80), advance (1000 by default for hair; untick if it doesn't apply), and the share curve.
  It shows your Robux per sale, the cost per variant and in total, and how many sales each variant
  needs to break even. Example: 6 variants at 65 Robux with a 65 floor: 30% share → 19 Robux per sale,
  1,080 cost per variant → 57 sales each.
- *Share curve* is `price÷floor : share` points with a straight line between them. The default is your
  rule, 30% at the floor up to 70% at 6× the floor. Roblox's docs show a slightly different curve
  (e.g. 37% at 1.3×), so check Creator Hub's current table and edit the points if needed.
- *Market data* (**off by default**): tick **Allow fetching market data**, then **Fetch**. It shows the
  median, floor and trending count for your item type, and **Use market floor** copies the floor into
  the calculator. If the site is down or changes format it just says "unavailable".

**Bulk Import tab.** Filename pairing rules:
- A texture belongs to the mesh whose name it contains (`wolfcut_mesh` + `wolfcut_black.png`). The
  longest matching style name wins, so `wolf` and `wolfcut` can coexist. With a single mesh, every
  texture pairs with it.
- What's left after the style is the color: `wolfcut_dark_brown.png` → "Dark Brown". Version and noise
  words (`final`, `v2`, `tex`, `diffuse`, `albedo`, `color`, …) are ignored. camelCase is split.
- `*_base` / `*_original` is the base texture: used for palette generation (if ticked) or as the
  "Original" color.
- `*_normal`, `*_roughness`, `*_metalness` are PBR maps for that color, or for every color if they
  have no color word.
- Generic mesh names (`MeshPart`, `Handle`) use their Model's name instead.
- **Reset last batch** (click twice) removes only the styles that bulk run created.

**Presets tab.** Save or load everything per style with `plugin:SetSetting`. That covers the
type/attachment/scale, handle and texture modes, the saved fit, the templates, keywords, price, the
thumbnail preset and the color list. The validation limits can also be edited here.

### What goes where in Explorer
```
Workspace
  SecretCo UGC                     <- everything the plugin makes
    Wavy Bob                       <- one folder per style
      _Master / Wavy Bob           <- the fitted base Accessory
      Wavy Bob Hair (Black)        <- wrapper Folder (holds price/status attributes)
        Wavy Bob Hair (Black)      <- the Accessory you Save to Roblox
  SecretCo UGC Preview             <- preview dummy (delete any time)
  SecretCo UGC Avatar Check        <- multi-avatar lineup (delete any time)
```
Checklist data (color, price, description, uploaded, upload date, asset ID, batch) is stored as attributes on the **wrapper
Folder**, never on the Accessory, so nothing extra gets uploaded.

---

## Safety & privacy

- **Undo:** every action that changes the place is wrapped in a `ChangeHistoryService` recording, so
  one Ctrl+Z undoes one click (a whole bulk build included). Image uploads are the exception: they
  create assets on Roblox and can't be undone from Studio.
- **Originals are never touched:** masters are built from a *copy* of your mesh; texture sources are
  only read. Reset buttons only delete things inside `Workspace > SecretCo UGC`.
- **No login, cookies or web APIs.** The plugin never publishes anything, never clicks Save to Roblox,
  and only uses documented Studio plugin APIs.
- **Network:** the plugin makes **one** kind of request, and only when you tick *Allow fetching market
  data* and click *Fetch*: an HTTPS `GET https://ipguard.tech/api/public/trends/market` with no query
  string, headers or body. No user ID, group, item names, IDs or settings are sent. (The site sees your
  IP address, like any web request.) Responses are cached for 10 minutes and only numbers are read.
  Studio asks you to allow the domain the first time. This is a third-party site, not Roblox.
- **Image uploads** go through Roblox's own `AssetService:CreateAssetAsync`, and only when you click
  *Create & upload* (or build a bulk batch with palette generation ticked).
- Settings, presets and remembered tweaks stay in Studio's local plugin settings.

---

## Build & test from source

Tools (pinned in `rokit.toml`): Rojo 7.7.1, Lune 0.11.2, Selene 0.33.0.

```bash
./scripts/build.sh     # -> build/SecretCoUGCSetup.rbxmx and .rbxm
./scripts/test.sh      # selene lint + unit tests + end-to-end smoke test
cd helper && python3 -m unittest discover -s tests -t .   # Windows helper logic (29 tests, any OS)
cd studio-control && python3 -m unittest discover -s tests -t .   # Studio Control rules + HTTP + client (194 tests, any OS)
```

- **Unit tests** (`tests/*.spec.luau`, 207 tests, including the PNG decoder checked against
  Pillow, the OBJ parser, plain-English messages and the helper list): the pure modules in `src/Core`, which are bounds math,
  fitting, name templating and sanitizing, color list parsing, validation rules, checklist/export,
  presets, thumbnail camera math, **color difference (CIEDE2000 against Sharma et al.'s published test
  pairs), Lab conversion, recolor modes, color naming, palettes, the similarity guard, filename pairing,
  the description writer, hair-type placement, clipping analysis, break-even math, ID parsing/CSV and the
  market parser**. They use a small TestEZ-compatible runner (`tests/TestEZLite.luau`)
  so they run under Lune without Studio.
- **Smoke test** (`tests/smoke.luau`, 259 checks, including Easy mode: pick → Make everything →
  results → Fix everything → tweak/remember → preview → next item → helper list → FBX path → mode switch): loads the *built* `.rbxm`, runs every module against a
  mocked Studio API, and clicks through the whole workflow in the real UI. The steps are import, master,
  fit, preview, recolors, thumbnail, validate, select next, mark uploaded, export, presets, legacy mode,
  hair-type auto-fit + remembered tweak, multi-avatar check, generate/preview/upload colors, similarity
  check, contact sheet + showcase, prep next + hotkey, ID paste + CSV, pricing + market toggle (and that
  no request is made while it's off), bulk import, batch reset and style reset (originals untouched).
  The mocks are ours, so this catches logic and wiring bugs, not Studio API differences. See
  "Test in Studio" below.

Source layout:
```
src/init.server.lua          plugin entry (toolbar + dock widget)
src/Core/      pure Luau, unit-tested: Constants Bounds Template Colors Validation Checklist Presets ThumbnailMath
               ColorMath Palettes ColorNames Similarity Pairing Describer HairTypes Clipping Economics Tracking Market
src/Studio/    Instance work: AccessoryBuilder Fitter Preview Recolor Textures Thumbnail Inspector Store PresetStore Util
               ImageOps VariantGenerator AutoFit AvatarCheck BulkImport MarketClient
src/UI/        App, Theme (follows Studio light/dark), Components, Tabs/*
```

---

## Roblox APIs and limits this relies on

Limits come from Roblox's Creator Docs, read via the docs' GitHub mirror (`Roblox/creator-docs`) in
Dec 2026. The pages used were `avatar/rigid-accessories/specifications.md`,
`avatar/accessory-fitting-tool.md`, `marketplace/custom-thumbnails.md`,
`marketplace/publish-to-marketplace.md` and `marketplace/marketplace-fees-and-commissions.md`.

| Item | Value used | Source / confidence |
|---|---|---|
| Triangles | 4,000 | Docs: "Rigid accessories can't exceed 4k triangles." ✅ |
| Texture size | 2048×2048 | Docs: rigid accessory textures "cannot exceed 2048x2048". ✅ |
| Bounds per type and body scale | `src/Core/Constants.lua` | Docs "Body scale" tables (Classic, Normal, Slender), in studs, centered on the attachment unless marked. Non-centered rows (Hair, Back, Waist) use the documented up/down/front/back split. ✅ |
| Attachment names per type | HairAttachment, HatAttachment, FaceFront/Center, Neck, collar/shoulder, BodyFront, BodyBack, WaistFront/Center/Back | Docs ✅ |
| Material Plastic, Transparency 0, VertexColor 1,1,1 | enforced and checked | Docs ✅ |
| No scripts or extra parts | checked | Docs ✅ |
| `AvatarPartScaleType` StringValue in Handle | written | The AFT docs say the tool sets the scale type. The exact instance (a StringValue named `AvatarPartScaleType` under Handle) is from memory ⚠️ |
| Thumbnail data | `ThumbnailConfiguration` with `ThumbnailCameraTarget` (ObjectValue) and `ThumbnailCameraValue` (CFrameValue, relative to the Handle) | Docs say a `ThumbnailConfiguration` "parents a CameraTarget and CameraValue". The exact child names, classes and relative-vs-world CFrame are **not confirmed** ⚠️. Use the official-tool copy flow if in doubt. |
| Name / description limits | 50 / 1000 chars | **Not stated** in the docs that were read ⚠️ (editable on the Presets tab) |
| Price | 65 default | Your default. Roblox sets a dynamic price floor per asset type; Creator Hub shows it ⚠️ |
| Upload fee | 80 (calculator default, editable) | Docs: 80 Robux per submission (500 for emissive-mask items), plus a publishing advance. The 1000 advance default is your number ⚠️ |
| Creator share | 30% at floor → 70% at 6× floor (editable curve) | Your rule. The docs' commission table differs slightly (e.g. 37% at 1.3×) ⚠️ |
| EditableImage | `AssetService:CreateEditableImageAsync`, `CreateEditableImage`, `ReadPixelsBuffer`/`WritePixelsBuffer` (RGBA8 `buffer`), `ImageLabel.ImageContent = Content.fromObject(img)` | Documented APIs. Max size (1024×1024 when written), memory budget and the "allow Mesh/Image APIs" setting are ⚠️ |
| Image upload | `AssetService:CreateAssetAsync(editableImage, Enum.AssetType.Image, {Name, Description, CreatorId, CreatorType})` | Documented for plugins. Prompts, rate limits and moderation behaviour ⚠️ |
| EditableMesh vertices | `CreateEditableMeshAsync`, `GetVertices`, `GetPosition` (multi-avatar clipping) | Documented; needs permission to the mesh ⚠️ |
| Hotkey | `plugin:CreatePluginAction` (bind in Customize Shortcuts) | Documented ✅ |
| HTTP | `HttpService:RequestAsync` (market panel only) | Plugins may make requests after the user allows the domain ✅. The ipguard.tech response format could not be checked (the site was unreachable from the build machine) ⚠️ |
| Marketplace hairs (learn) | `InsertService:LoadAsset(id)` (falls back to `game:GetObjects`), `AssetService:CreateMeshPartAsync` for an old-style SpecialMesh's real size, `MeshPart.Size` | Documented: avatar accessories are "OpenUse", loadable from anywhere ✅. The copies are never parented and are destroyed after measuring; only numbers are saved. Off-sale/private items fail to load ⚠️; LoadAsset reports AccessoryType Unknown, so HairAttachment decides ✅ |
| Plugin APIs | `plugin:CreateDockWidgetPluginGui`, `CreateToolbar`, `GetSetting`/`SetSetting`, `OpenScript`; `ChangeHistoryService:TryBeginRecording`; `Selection`; `Players:CreateHumanoidModelFromDescription`; `AssetService:CreateEditableMeshAsync`/`CreateEditableImageAsync`; `settings().Studio.Theme` | Standard plugin APIs. EditableMesh/EditableImage availability and permissions are ⚠️ |

### Please check these in Studio (I couldn't run Studio here)

1. **Bounds:** Make a master, click *Fit inside bounds*, then open Roblox's validation (Save to Roblox >
   Avatar Item > Hair). It should pass bounds. If Roblox rejects an item this plugin passes, or the other
   way round, compare against the **Accessory Fitting Tool's** red/green box. **Slender Hair** depth:
   the docs say "1.892 front, 1.189 behind" but give a total of 2.08. The code uses 0.892 front.
2. **Thumbnail:** Apply a preset, then open *Save to Roblox > Asset Configuration* and look at the
   thumbnail preview. If it's wrong or ignored, use the official UGC Custom Thumbnail Tool on one item and
   **Copy to all**. Tell me the child names it creates and I'll match them exactly.
3. **SurfaceAppearance (PBR) mode:** Check that ColorMap and the other maps got set. Some Studio versions
   don't let plugins write them; the plugin then warns and tells you which ID to paste by hand. Also
   confirm the Marketplace accepts SurfaceAppearance on a rigid accessory. The rigid spec read didn't say.
4. **Triangle and texture readouts:** If these show *WARN (couldn't read)*, EditableMesh/EditableImage
   isn't available for that asset in your Studio. Roblox's validation still checks it.
5. **Preview dummy:** If *Show preview* fails, insert an R15 rig (**Avatar > Rig Builder**), select it
   and click **Use selected rig**.
6. **Anchored / Massless:** Handles are always made with both **off**, because Roblox's final
   review flags them. Items made by older versions are fixed by **Make everything**,
   **Get next item ready** or **Fix it**.
7. **Legacy Part + SpecialMesh mode:** Check that the size looks right. It uses
   `MeshPart.MeshSize`; if that isn't readable it falls back to a scale of 1,1,1 and warns you.
8. **Generate colors:** *Preview colors* needs EditableImage to read your base texture. If it fails,
   check the texture is ≤ 1024×1024, that you own it, and **Game Settings > Security > Allow Mesh /
   Image APIs**. Then *Create & upload* one color first and confirm the Image appears in your
   inventory/Asset Manager with you (or the group) as owner, and how long moderation takes.
9. **Preview swatches** use `ImageContent`. If they stay blank, tell me your Studio version.
10. **Multi-avatar check:** Confirm the 5 rigs spawn with visibly different bodies, the dynamic head
    loads, and the clip/face verdicts match what you see. Rigs for other body types get the item scaled
    by head size, which approximates (not reproduces) Roblox's accessory scaling.
11. **Hair-type presets:** the size/lift/pull-back numbers are educated starting points. Run Auto-fit on
    a few real meshes, tweak, and Remember.
12. **Contact sheet / showcase:** ViewportFrames use simpler lighting than real thumbnails.
13. **Market data:** Turn it on, Fetch, and allow the domain when Studio asks. If it says
    "unavailable (no data for Hair)", send me a sample of the JSON and I'll match its format.
14. **Hotkey:** Bind *Prep next UGC item* and check the title box gets focus with the text selected.
15. **Easy mode file picking:** *Pick hair mesh* with an OBJ. The mesh is uploaded with
    `AssetService:CreateAssetAsync(EditableMesh, Enum.AssetType.Mesh)` and loaded with
    `CreateMeshPartAsync`. Check the hair isn't mirrored or rotated (OBJ axes depend on the exporter;
    Blender's default -Z forward / Y up matches Roblox) and how long a new mesh takes to load. The
    plugin retries for about 20 s.
16. **Picked textures:** reading a picked image through its `rbxtemp://` ID with
    `CreateEditableImageAsync` isn't documented. If Studio refuses, PNGs are decoded by the plugin
    (tested) but **JPGs can't be**, so save JPGs as PNG if you get that message. Images over
    1024 px are scaled to 1024 because of the EditableImage limit.
17. **Windows helper:** calibrate on your Studio version; whether Windows can "see" the Save to
    Roblox window decides between control detection and the screenshot fallback.
18. **Studio Control:** check that Windows names Studio's buttons (a Submit click must come back
    REFUSED). If it doesn't, mark Submit with Ctrl+Alt+B. Also check that screenshots and clicks
    line up at your display scaling, and that `fill-item` finds the Save to Roblox fields (if not,
    set `fill_recipe` from what `studioctl text` shows).

## Limitations

- Publishing, the fee and pricing in Creator Hub stay manual by design. Plugins can't do them.
- One mesh per style. Multi-mesh imports are refused with a hint to join them in Blender.
- The bounds check uses the Handle's part box, which always encloses the mesh. If Roblox tests the actual
  vertices, this check can only be stricter than Roblox's, never looser. A mesh with empty space in its box
  corners may show red here while passing Roblox.
- Layered clothing isn't supported (rigid accessories only).
- Disallowed-character stripping is a conservative ASCII allow-list. Roblox's text filter can still reject
  words, and only Roblox can check that.
- Decal IDs can't be converted to Image IDs automatically. Paste Image IDs.
- Bulk import pairs by name only. Textures need the style name somewhere in their file name.
- Generated recolors are an average-color transfer, not a repaint. Very multi-colored textures (e.g.
  dyed tips) shift as a whole. Use Custom palettes or paint those by hand.
- Clipping uses mesh vertices against a slightly shrunken head box, so thin strands crossing the
  forehead can count as "covers the face". Treat it as a prompt to look, not a verdict.
