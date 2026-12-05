# Secret Co UGC Setup

A Roblox Studio plugin that prepares **hair and other rigid accessories** for Marketplace upload.
It converts the mesh, fits it inside bounds, makes the recolors, writes names and descriptions,
sets up thumbnails, validates the items and keeps an upload queue. The only manual step left is the one
Roblox reserves for you: **right-click > Save to Roblox > Avatar Item**, then confirm the fee.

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

**5. Thumbnail tab.** Choose a preset (Front 3/4, Front, Side, Back 3/4, Top 3/4) or set
yaw/pitch/zoom yourself. Click **Apply preset to all items**. Every recolor gets the same relative camera,
so the framing matches exactly. **Look through selected** previews the shot in the viewport.
- *Most reliable option:* frame one item with Roblox's **UGC Custom Thumbnail Tool** (Toolbox asset
  11628621048), select it, and click **Copy selected item's thumbnail to all in style**.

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

**8. Export.** **Build export** fills a box you can copy (<kbd>Ctrl</kbd>+<kbd>A</kbd>,
<kbd>Ctrl</kbd>+<kbd>C</kbd>), as text blocks or TSV for Sheets. **Open as script** puts the same text in
`ServerStorage.SecretCoUGC_Export`, which is safe to delete. Prices default to 65 and can be edited per
row.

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
```
Checklist data (color, price, description, uploaded) is stored as attributes on the **wrapper
Folder**, never on the Accessory, so nothing extra gets uploaded.

---

## Build & test from source

Tools (pinned in `rokit.toml`): Rojo 7.7.1, Lune 0.11.2, Selene 0.33.0.

```bash
./scripts/build.sh     # -> build/SecretCoUGCSetup.rbxmx and .rbxm
./scripts/test.sh      # selene lint + unit tests + end-to-end smoke test
```

- **Unit tests** (`tests/*.spec.luau`, 82 tests): the pure modules in `src/Core`, which are bounds math,
  fitting, name templating and sanitizing, color list parsing, validation rules, checklist/export,
  presets and thumbnail camera math. They use a small TestEZ-compatible runner (`tests/TestEZLite.luau`)
  so they run under Lune without Studio.
- **Smoke test** (`tests/smoke.luau`, 55 checks): loads the *built* `.rbxm`, runs every module against a
  mocked Studio API, and clicks through the whole workflow in the real UI. The steps are import, master,
  fit, preview, recolors, thumbnail, validate, select next, mark uploaded, export, presets and legacy mode.
  The mocks are ours, so this catches logic and wiring bugs, not Studio API differences. See
  "Test in Studio" below.

Source layout:
```
src/init.server.lua          plugin entry (toolbar + dock widget)
src/Core/      pure Luau, unit-tested: Constants Bounds Template Colors Validation Checklist Presets ThumbnailMath
src/Studio/    Instance work: AccessoryBuilder Fitter Preview Recolor Textures Thumbnail Inspector Store PresetStore Util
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
| Upload fee | not used by code | Docs: 80 Robux per submission (500 for emissive-mask items), plus a refundable publishing advance |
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
6. **Anchored Handle:** Staged items are anchored so they don't fall in edit mode. If Roblox's
   validation ever complains about it, uncheck Anchored on that Handle and tell me.
7. **Legacy Part + SpecialMesh mode:** Check that the size looks right. It uses
   `MeshPart.MeshSize`; if that isn't readable it falls back to a scale of 1,1,1 and warns you.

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
