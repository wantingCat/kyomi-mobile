<div align="center">
  <img src="assets/branding/readme_logo.png" alt="Kyomi Mobile Logo" width="112" height="112" />

  <h1>「▸ 興味」 Kyomi Mobile</h1>

  <p>
    <strong>An offline-first Japanese anime immersion player for iPadOS, iOS, and Android.</strong><br />
    Tokyo Night poster library · Cinema-grade Japanese subtitles · 1-Tap Auto-Retime · Tap-to-Pause Yomitan popups · Two-way Kyomi Desktop Wi-Fi sync
  </p>

  <p>
    <a href="https://github.com/wantingCat/kyomi-mobile/actions/workflows/build-ios.yml"><img src="https://img.shields.io/github/actions/workflow/status/wantingCat/kyomi-mobile/build-ios.yml?branch=main&style=flat-square&label=CI%20%26%20Releases&color=7aa2f7" alt="CI Status" /></a>
    <a href="https://github.com/wantingCat/kyomi-mobile/releases/latest"><img src="https://img.shields.io/github/v/release/wantingCat/kyomi-mobile?style=flat-square&label=Release&color=a78bfa" alt="Latest Release" /></a>
    <a href="https://github.com/wantingCat/kyomi-desktop"><img src="https://img.shields.io/badge/Companion-Kyomi%20Desktop-f472b6?style=flat-square" alt="Companion: Kyomi Desktop" /></a>
    <img src="https://img.shields.io/badge/Flutter-3-02569B?style=flat-square&logo=flutter&logoColor=white" alt="Flutter 3" />
    <img src="https://img.shields.io/badge/iPadOS%20%26%20iOS-AltStore%20%7C%20IPA-f8fafc?style=flat-square&logo=apple&logoColor=black" alt="iPadOS & iOS" />
    <img src="https://img.shields.io/badge/Android-ARM64%20%7C%20Universal%20APK-3ddc84?style=flat-square&logo=android&logoColor=black" alt="Android" />
    <img src="https://img.shields.io/badge/Player-libmpv-2dd4bf?style=flat-square" alt="libmpv" />
    <a href="./LICENSE"><img src="https://img.shields.io/badge/License-MIT-fb7185?style=flat-square" alt="License: MIT" /></a>
  </p>
</div>

<br />

<!-- TODO: Add iPad / Android Library & Yomitan Player screenshots -->

---

## Overview

**Kyomi Mobile (`興味`)** brings desktop-grade Japanese sentence mining and `.mkv` anime playback to **iPad, iPhone, and Android phones & tablets**—100% offline, distraction-free, and engineered to pair effortlessly with [**Kyomi Desktop**](https://github.com/wantingCat/kyomi-desktop) or run completely standalone.

### Key Highlights

- **Tokyo Night (`蔵 · 東京ナイト`) Poster Library & Series Hub** — Responsive `2:3` poster grid (with a dedicated iPad `NavigationRail` sidebar and adaptive phone navigation), full-bleed hero banners, **AniList** + **`ani.zip`** synopses & bilingual episode guides, and **zero-leftover storage**: artwork and metadata live inside `<SeriesFolder>/.kyomi_meta/`, so deleting a show leaves zero orphaned cache files behind.
- **Cinema-Grade Interactive Japanese Subtitles** — Hardware-accelerated `libmpv` (`media_kit`) playback for 10-bit HEVC/AV1 `.mkv` files with multi-audio & chapter switching, paired with large, rounded vector-outlined Japanese subtitles, inline broadcast furigana (`魔法（まほう）`) ruby rendering, overlapping `.ass` dialogue resolution, optional `[効果音]` sound-effect filtering, a live searchable **Transcript Drawer**, and dynamic clearance above player controls.
- **Tap-to-Pause Offline Yomitan Dictionary Popups** — Tap any word in a subtitle line to pause playback and inspect full offline **Yomitan** `.zip` dictionaries in SQLite: longest-prefix character scanning, rule-based Japanese verb/adjective deinflection (`食べさせられなかった` → `食べる`), rich `structured-content` definitions (Jitendex / JMdict), pitch-accent downstep graphs, frequency badges, clickable `KANJIDIC` kanji breakdowns, Japanese TTS audio, and 1-tap **Saved Words** sentence bookmarking.
- **1-Tap Auto-Retime Subtitles (`< 100 ms`)** — Extracts spoken reference dialogue directly from embedded `.mkv` EBML subtitle tracks (automatically skipping forced `FlagForced` / `S&S` sign-and-song tracks) and runs confidence-gated piecewise alignment on device to fix OP/ED constant shifts and mid-episode commercial breaks in under 100 ms.
- **Two-Way Wi-Fi Sync with Kyomi Desktop & Browser Drop** — Instant `< 50 ms` UDP LAN discovery (`:48888`) + HTTP Sync Protocol v2 (`:8080`) for 1-click episode, `.ja.srt`/`.ja.ass` sidecar, and Yomitan `.zip` transfers from [**Kyomi Desktop**](https://github.com/wantingCat/kyomi-desktop), bidirectional watch-progress & mined-vocabulary sync, an optional **Auto-start LAN Sync on Launch** setting for home Wi-Fi, and a built-in drag-and-drop web UI (`http://<device-ip>:8080`) for any browser.
- **Silent AniList Scrobbling & Offline Retry Queue** — Automatically scrobbles watched episodes at 88% completion with strict non-regression checks, queues updates locally in SQLite while offline (ideal for flights and commutes), and supports browser OAuth, manual token paste, or **1-click LAN auth handoff** from Kyomi Desktop.

---

## Companion Ecosystem: 「▸ 興味」 Kyomi Desktop

Kyomi Mobile works completely standalone (via local files, USB MTP, or the built-in browser drag-and-drop uploader), and unlocks a unified home-to-portable workflow when paired with **[Kyomi Desktop (`wantingCat/kyomi-desktop`)](https://github.com/wantingCat/kyomi-desktop)**:

- **Automated Desktop Prep (`Tauri v2` + `Rust` + `Svelte 5` + `kyomi-player`):** Kyomi Desktop manages your main anime library, searches user-configured RSS 2.0 / Torznab feeds with **SeaDex** (*"Best Release"*) badges, drives rolling episode-priority **qBittorrent** season batches, and automatically fetches + Alass-retimes **Jimaku** `.ja.srt` / `.ja.ass` sidecars without mutating seeded `.mkv` files.
- **Zero-Config 1-Click Send to Mobile:** Open **Send to Mobile** in Kyomi Desktop to auto-discover your iPad, iPhone, or Android device over UDP (`:48888`), stream episodes + retimed `.ja` sidecars + shared Yomitan `.zip` dictionaries in `O(1)` memory, skip episodes already present on your mobile device, and push your **AniList** login in one click.
- **Bidirectional Progress & Vocabulary Sync:** Start watching Episode 4 on your PC, push Episodes 5–8 to your iPad or Android tablet before heading out, mine words offline on the train, and sync watch timestamps + saved vocabulary back into Kyomi Desktop's **Immersion & Vocabulary Bank** when you reconnect to Wi-Fi.

---

## Architecture

```mermaid
flowchart LR
  subgraph UI["Flutter UI (Tokyo Night)"]
    Lib["Poster Grid & Series Hub"]
    Player["Video Player & Subtitle Overlay"]
    Popup["Yomitan Popup & Kanji Sheet"]
    Vocab["Saved Words & Transcript Drawer"]
  end

  subgraph Core["Local Immersion Engine (Dart + SQLite)"]
    MPV["media_kit (libmpv Hardware Decode)"]
    Parser["ASS / SRT / VTT + Furigana Parser"]
    Retimer["MKV EBML Extractor & Piecewise Retimer"]
    Deinflect["Prefix Scanner & Rule Deinflector"]
    AniSync["AniList Scrobbler & Offline Queue"]
    DB["SQLite (Dictionaries, Progress, Words)"]
  end

  subgraph Sync["LAN Sync Server (HTTP :8080 + UDP :48888)"]
    Proto["Sync Protocol v2 & Browser Drop UI"]
  end

  UI <--> Core
  Core <--> DB
  Sync <--> Core
  Proto <-->|"1-Click Episodes, .ja Subs, Dicts, Progress & Words"| Desktop["Kyomi Desktop (Windows / Linux / macOS)"]
  AniSync <-->|"GraphQL (88% Scrobble)"| AniList["AniList API"]
```

---

## Installation

### Android (`APK` · Obtainium · USB MTP)

Download **`Kyomi-arm64-v8a.apk`** *(recommended slim 64-bit build for modern phones & tablets)* or **`Kyomi-universal.apk`** from the latest [**GitHub Release**](https://github.com/wantingCat/kyomi-mobile/releases/latest).

- **Seamless Updates & Obtainium:** All releases are signed with a consistent release key so updates install cleanly in-place without losing your library or dictionaries. For automatic updates, add `https://github.com/wantingCat/kyomi-mobile` to [**Obtainium**](https://github.com/ImranR98/Obtainium).
- **Direct USB MTP Transfers:** In addition to Wi-Fi Sync and the system file picker, Kyomi stores media inside `Android/data/com.kyomi.kyomi/files/Media/`—plug in a USB cable and drag anime folders straight from your PC with zero `MANAGE_EXTERNAL_STORAGE` permissions required.

---

### iPadOS & iOS (`AltStore` · `SideStore` · `.ipa`)

#### Option 1: Official AltStore / SideStore Source *(Recommended — Auto-Updates)*
Add this source URL in **AltStore** (`Sources` → `+`) or **SideStore** (`Sources` → `+`):

```text
https://raw.githubusercontent.com/wantingCat/kyomi-mobile/altstore/source.json
```

Once added, install **Kyomi** directly from the **Browse / Sources** tab—future GitHub releases appear automatically as updates.

#### Option 2: Direct `.ipa` Sideload
1. Download **`Kyomi.ipa`** from the latest [**GitHub Release**](https://github.com/wantingCat/kyomi-mobile/releases/latest).
2. Open `Kyomi.ipa` in **AltStore**, **SideStore**, or **Feather** (`My Apps` → `+` → select `Kyomi.ipa`).
3. Import episodes via **Wi-Fi Sync**, the in-app **Import** button, or the iOS **Files** app under `On My iPad` / `On My iPhone` → `Kyomi` → `Media`.

---

## Quick Start: Dictionaries & Subtitles

1. **Import Offline Yomitan Dictionaries:**
   - **From Kyomi Desktop:** Click **Send Yomitan Dicts** in the *Send to Kyomi Mobile* modal to transfer your installed dictionaries over Wi-Fi in one click.
   - **Standalone:** Download Yomitan `.zip` archives (such as [Jitendex](https://jitendex.org), `KANJIDIC`, and JPDB/Innocent Corpus frequency lists) and import them under **Settings → Yomitan Dictionaries** or drop them into `http://<device-ip>:8080`.
2. **Add Anime & Japanese Subtitles:**
   - Group episodes by folder (`Media/<Show Title>/`) with matching `.ja.srt` / `.ja.ass` sidecars—or rely on embedded `.mkv` subtitle tracks, which Kyomi extracts automatically.
3. **Watch, Auto-Retime & Mine:**
   - Tap any Japanese word to pause and open the Yomitan popup, tap the **bookmark icon** to save the word + sentence context, or open **Subtitles → Auto-Retime to Embedded Track** if an external `.srt`/`.ass` file is shifted by an OP/commercial break.

---

## Building from Source

### Prerequisites
- **Flutter SDK** (`>= 3.24` / Dart `>= 3.4`)
- **Android SDK + NDK** (for Android builds) or **Xcode 16+** on macOS (for iOS/iPadOS builds)

```bash
git clone https://github.com/wantingCat/kyomi-mobile.git
cd kyomi-mobile

# Install dependencies & run unit/widget tests
flutter pub get
dart analyze
flutter test

# Build split Android APKs (arm64-v8a, armeabi-v7a, x86_64)
flutter build apk --release --split-per-abi

# Build unsigned iOS / iPadOS app bundle (macOS)
flutter build ios --release --no-codesign
```

---

## License & Credits

Licensed under the **[MIT License](./LICENSE)**.

- **Desktop Companion:** [`wantingCat/kyomi-desktop`](https://github.com/wantingCat/kyomi-desktop) — Local-first desktop anime library, smart qBittorrent downloader, Jimaku `.ja` sidecar retimer, and bundled `kyomi-player`.
- **Playback & Dictionary Ecosystem:** Powered by [`media_kit`](https://github.com/media-kit/media-kit) (`libmpv`) and compatible with [Yomitan](https://github.com/yomidevs/yomitan) dictionary archives.
- **Metadata APIs:** Poster artwork, episode titles, and progress sync powered by [AniList](https://anilist.co) and [`ani.zip`](https://ani.zip).
