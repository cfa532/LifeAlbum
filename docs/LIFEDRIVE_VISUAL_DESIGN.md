# LeDrive / 乐盘 Visual Design

**Status:** Phase I visual baseline  
**Consumer product name:** LeDrive; 乐盘 in both Simplified and Traditional Chinese

**Underlying project and service:** LifeDrive

**Brand decision (2026-09-21):** Use the **Held Memory** icon. Preserve **Happy Archive** as an approved alternative. Both original concept boards and the selected icon master are saved in [brand/ledrive](brand/ledrive/README.md). This decision supersedes the old Inoku name and icon direction; the remaining Phase I screen guidance below is historical where newer product documents differ. Web, iOS, and Android now include [English, Simplified Chinese, Traditional Chinese, and Japanese localization](../apps/localization/README.md). Domain rollout remains separate work.

## 1. Design Intent

LeDrive / 乐盘 should feel like a calm, private home for a person's important files. It is a complete standalone cloud drive, not a subordinate screen for another product and not a workplace productivity dashboard. The interface combines the trust and clarity of a modern storage product with the warmth of a personal archive.

Three qualities govern every screen:

- **Quiet:** Content receives more visual weight than application chrome.
- **Human:** Language describes recognizable outcomes such as saved, protected, and available offline.
- **Trustworthy:** Local commit, publication, and replica protection remain visually distinct.

Private event, timeline, topic, and theme metadata may be retained internally by the storage system, but it does not define the visual design or appear in the Phase I information architecture.

## 2. Brand Architecture

- **LeDrive** is the consumer name in languages other than Chinese; **乐盘** is the exact brand spelling in both Simplified and Traditional Chinese. Surrounding Traditional Chinese text uses traditional characters; the brand is not converted to 樂盤.
- **LePan.org** is the China-market domain; **LeDrive.org** is the international domain. Both names share the same icon and product identity.
- **LifeDrive** appears only where the underlying service, storage format, node, or technical compatibility layer must be identified.
- Leither and MiMei terminology is kept behind status and advanced-detail surfaces.

## 3. Visual Language

### 3.1 Logo direction

The selected **Held Memory** symbol is a cream, curved enclosure around one terracotta memory point on a moss-green field. Use the saved master rather than redrawing or regenerating it. It contains no lettering and is shared across both consumer names. Native launcher images use an opaque, square background; the platform supplies its outer mask.

The wordmark uses a soft geometric sans-serif with open spacing. Preserve the capitalization `LeDrive` and the exact Chinese spelling `乐盘`. The generated concept-board lettering is a reference, not a production font asset.

### 3.2 Color system

| Token | Value | Use |
|---|---:|---|
| Ink | `#20302B` | Primary text, navigation, strong controls |
| Paper | `#F5F3ED` | App background |
| Surface | `#FFFEFA` | Cards, menus, dialogs |
| Moss | `#597568` | Protected state, secondary brand color |
| Terracotta | `#D9684A` | Primary action and active emphasis |
| Sand | `#E8DFD1` | Dividers, neutral status, soft panels |
| Amber | `#D99A39` | Pending or degraded protection |
| Danger | `#B94B45` | Failure and permanent deletion |
| Muted ink | `#6E7772` | Secondary text |

The warm neutral background differentiates Inoku from blue-white enterprise cloud products. Color never communicates state alone; icons and text always accompany it.

### 3.3 Typography

- **Primary:** Avenir Next where available, falling back to Inter and system sans-serif.
- **Display:** 32–40 px, medium weight, slightly tightened tracking.
- **Section:** 18–22 px, semibold.
- **Body:** 14–16 px with generous line height.
- **Metadata:** 12–13 px, medium weight; never lighter than accessible contrast permits.

### 3.4 Shape and depth

- Cards use 18–24 px corner radii.
- Buttons use 12–14 px radii; compact icon controls are circular or 10 px rounded squares.
- Shadows are broad and faint. Borders carry most separation.
- File thumbnails use quiet color fields derived from type, not glossy skeuomorphic folders.

## 4. Layout

### Desktop web

- A 232 px left rail contains the Inoku wordmark, primary destinations, storage use, and connection state.
- The main canvas uses a maximum readable width while file tables can expand.
- Search occupies the top center and remains accessible from every destination.
- A contextual details panel opens on the right without taking the user away from the folder.

### Phone and compact web

- Primary navigation becomes a bottom bar.
- Search moves into the current screen header.
- Details, sorting, and add actions use bottom sheets.
- Only one primary pane is shown at a time.

## 5. Core Components

### Navigation

Primary destinations are Files, Search, Transfers, Trash, and Settings. Files is the default. The selected destination uses a soft moss background and ink text rather than a saturated bar.

### File browser

- Grid cards emphasize recognizability and preview.
- List rows emphasize name, location, modified time, size, and protection state.
- Folder cards use a warm sand field; photographs and video use image-like gradient placeholders until a real thumbnail exists.
- Selection reveals contextual actions without moving the layout.

### Status language

| System state | Consumer label | Visual treatment |
|---|---|---|
| Uploading | Saving | Progress ring/bar and numeric progress |
| Locally committed | Saved to this device | Neutral check and explanatory detail |
| Published, replicas pending | Protection pending | Amber shield and explanation |
| Replica policy satisfied | Protected | Moss shield and check |
| Publication/replication failed | Needs attention | Danger icon and persistent action |

### Dialogs and sheets

Dialogs name the affected file or folder and put the safest normal action first. Permanent deletion uses a danger button and explicit consequence. Routine success uses small transient confirmation instead of a modal.

## 6. Motion

- Navigation and details panels transition in 160–220 ms.
- File-grid changes use subtle opacity and position transitions.
- Transfer progress is continuous but throttled to avoid distracting updates.
- Reduce Motion removes translation and keeps short fades only.

## 7. Accessibility

- Text and meaningful controls meet WCAG AA contrast.
- Focus rings use a visible terracotta outline with offset.
- All icon-only actions have accessible names and tooltips on pointer devices.
- Touch targets are at least 44 × 44 points on mobile.
- List/grid selection, transfer state, and protection state are announced by assistive technology.
- Layout remains operable at 200% browser zoom and with platform text scaling.

## 8. Phase I Screen Set

1. Owner login and native drive opening
2. Files home and nested folder browser
3. Upload preparation and collision handling
4. Transfer center
5. Search and filtered results
6. Preview and object details
7. Trash and restore
8. Storage, protection, access model, and advanced node status
9. Guarded version recovery

The interactive web demo represents the everyday connected-drive experience. Connection, destructive purge, and version restoration are represented as guarded secondary flows rather than the default first screen.
