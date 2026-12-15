<div align="center">

<img src=".github/opennib.png" alt="OpenNib" width="160">

# OpenNib

**An open-source native macOS driver for legacy USB and 2.4 GHz wireless pen tablets. Full stylus pressure, tilt, eraser, ExpressKeys (with optional capacitive touch-to-press), Touch Ring LEDs, radial menu, multi-touch, and optional Ghost Pen / Apple Pencil (Sidecar) virtual stylus overlay on Apple Silicon and modern macOS.**

[![License: MIT](https://img.shields.io/badge/License-MIT-green.svg)](LICENSE)
![macOS 14+](https://img.shields.io/badge/macOS-14%2B-000000?logo=apple)
![Swift 6](https://img.shields.io/badge/Swift-6-F05138?logo=swift&logoColor=white)
[![CI](https://github.com/infinition/OpenNib/actions/workflows/ci.yml/badge.svg)](https://github.com/infinition/OpenNib/actions/workflows/ci.yml)
[![Release](https://github.com/infinition/OpenNib/releases/latest)](https://github.com/infinition/OpenNib/releases)

[English](#english) | [Français](#francais)

</div>

---

<a name="english"></a>

## English

Older professional pen tablets remain mechanically sound for a decade or more, yet official macOS support ended years ago. OpenNib is a clean-room Swift driver that talks directly to the hardware over macOS IOKit HID and translates every input into native Quartz and AppKit events.

It runs as a lightweight menu bar utility with no kernel extensions, no background daemons left behind, and no proprietary components. Applications such as 3DCoat, Blender, Adobe Photoshop, Krita, and Affinity receive standard macOS proximity, 16-bit pressure, tilt, eraser, scroll, pinch-to-zoom, and rotation events.

<div align="center">
<img src="docs/screenshots/overview.png" alt="OpenNib overview and live hardware monitor" width="900">
</div>

<p align="center"><i>Live hardware monitor, wireless battery readout, capacitive key state, Touch Ring indicator, and multi-touch contacts.</i></p>

### Supported hardware

Both direct USB and the 2.4 GHz USB Wireless Receiver (`056a:0084`) are supported with automatic switching when plugging or unplugging the USB cable.

| Device family | Model codes | USB Product ID | Resolution | Pressure | ExpressKeys |
| :--- | :--- | :--- | :--- | :--- | :--- |
| Intuos Pro Small (Gen 1) | PTH-451 | `0x0314` | 31,496 x 19,685 | 2,048 | 6 + Touch Ring |
| Intuos Pro Medium (Gen 1) | PTH-651 | `0x0315` | 44,704 x 27,940 | 2,048 | 8 + Touch Ring |
| Intuos Pro Large (Gen 1) | PTH-851 | `0x0317` | 65,024 x 40,640 | 2,048 | 8 + Touch Ring |
| Intuos5 Touch Small | PTH-450 | `0x0026` | 31,496 x 19,685 | 2,048 | 6 + Touch Ring |
| Intuos5 Touch Medium | PTH-650 | `0x0027` | 44,704 x 27,940 | 2,048 | 8 + Touch Ring |
| Intuos5 Touch Large | PTH-850 | `0x0028` | 65,024 x 40,640 | 2,048 | 8 + Touch Ring |
| Wireless Accessory Kit | 2.4 GHz RF Dongle | `0x0084` | Auto-detected | 2,048 | Paired tablet |
| Apple Pencil via Sidecar | 1st gen, 2nd gen, USB-C, Pro | macOS Sidecar | iPad display | Gen 1 / 2 / Pro (tilt on all) | Ghost Pen overlay (read-only) |

### Features

- **Stylus**: full hardware resolution, 2,048-level pressure with customizable curve (Soft, Normal, Firm, Custom gamma, threshold, clamp), X/Y tilt, hover distance, Art Pen barrel rotation, automatic eraser detection, 16-bit `TabletPointer` emission, adaptive low-latency smoothing, absolute pen mode and relative mouse mode.
- **Ghost Pen Overlay (Optional)**: opt-in click-through virtual pen rendered at the cursor for tutorials, streams, and visual pen feedback, adapted from [Ghost Pen](https://github.com/iretional/ghost-pen). Supports 7 styles (Digital 3D, Sharp 3D, Flat 2D, and Apple Pencil 1st gen, 2nd gen, USB-C, and Pro), real-time tilt with One-Euro smoothing, adjustable tilt sensitivity and hover tilt tolerance, pressure ring (automatically omitted for Apple Pencil USB-C), hover lift, ground shadow, eraser look, optional read-only Apple Pencil (Sidecar) and system tablet tracking, customizable colors, menu bar and ExpressKey toggle, zero idle overhead when disabled, and automatic fixed-angle fallback for tablets or styli without tilt support.
- **Mapping**: multi-monitor target selection, Force Proportions aspect lock, interactive drag-and-resize active area editor, 180-degree left-handed rotation, and Precision Mode hold.
- **Stylus buttons**: remappable lower and upper barrel switches with Hover Click support and real mouse deltas for 3D viewport navigation.
- **ExpressKeys and Touch Ring**: 6 or 8 remappable ExpressKeys (shortcuts, held modifiers merged cleanly into physical keyboard/mouse input, clicks, driver actions), capacitive touch HUD preview, optional capacitive touch-to-press activation with anti-brush delay on compatible tablets, 72-tick Touch Ring with 4 switchable modes, physical Touch Ring LED and corner crop-mark LED brightness control (both wired USB and wireless).
- **Menu bar quick toggles**: enable or disable Multi-Touch, capacitive touch-to-press ExpressKeys, Ghost Pen overlay, and Apple Pencil (Sidecar) tracking directly from the menu bar icon.
- **Radial Menu**: customizable 8-slice floating circular menu opened at the cursor.
- **Multi-Touch**: automatic palm rejection with configurable cooldown, isotropic 1-finger trackpad with acceleration, tap-to-click and double-tap drag, 2-finger smooth scroll with momentum, 2-finger right-click tap, native macOS pinch-to-zoom (`Magnify` or scroll/shortcut fallbacks), native 2-finger rotate, 3-finger drag or Mission Control / Expose / Space swipes, 3-finger and 4-finger taps.
- **Wireless battery monitoring**: real-time battery percentage, charging status, and configurable low-battery alert.
- **Per-application profiles**: automatic profile switching based on the frontmost app (built-in presets for macOS, 3DCoat, Blender, and Photoshop), JSON export and import, French and English UI.

<div align="center">
<img src="docs/screenshots/stylus.png" alt="OpenNib stylus mapping, active area editor, and pressure curve" width="900">
</div>

<p align="center"><i>Stylus tracking modes, interactive active area editor with proportion lock preview, and live pressure curve.</i></p>

<div align="center">
<img src="docs/screenshots/ghost_pen.png" alt="OpenNib Ghost Pen virtual stylus overlay settings and live preview" width="900">
</div>

<p align="center"><i>Optional Ghost Pen virtual stylus overlay with live 3D preview, hardware tilt compatibility detection, and fixed-angle fallback.</i></p>

### Installation (macOS 14+)

1. Download the latest `OpenNib-x.y.z-macos-arm64.dmg` (or `.zip`) from the [Releases](https://github.com/infinition/OpenNib/releases) page.
2. Drag `OpenNib.app` into `/Applications`.
3. Because open-source release builds are ad-hoc signed without a paid Apple Developer certificate, clear the macOS quarantine attribute once in Terminal:
   ```bash
   xattr -cr /Applications/OpenNib.app
   ```
4. Launch `OpenNib.app`. Click **Open Accessibility Settings** and enable **OpenNib** under *System Settings > Privacy & Security > Accessibility*.

After updating to a new build, if macOS stops forwarding cursor events, remove the old Accessibility entry or run:

```bash
tccutil reset Accessibility com.infinition.OpenNib
```

Then re-enable **OpenNib** in Accessibility Settings.

### Build from source

Requires macOS 14+ and Xcode Command Line Tools (`swift` 6+).

```bash
git clone https://github.com/infinition/OpenNib.git
cd OpenNib
swift test
./scripts/build_app.sh --install
open /Applications/OpenNib.app
```

To also package a distributable `.dmg` and `.zip` with SHA-256 checksums:

```bash
./scripts/build_app.sh --dmg
```

### Architecture

- `Sources/OpenNibCore/HID`: real-time `IOHIDManager` loop handling wired USB (`0xFF0D`, `0xFF00`) and wireless dongle (`0xFF01`, `0x000D`, `0xFF00`) interfaces, plus pure Swift packet parsers (`PenParser`, `PadParser`, `TouchParser`).
- `Sources/OpenNibCore/Engine`: coordinate mapping, pressure curves, Quartz `CGEvent` injection (`EventInjector`), multi-touch gesture recognizer (`GestureEngine`), and central orchestration (`DriverController`).
- `Sources/OpenNibCore/GhostPen`: optional native Swift/CoreGraphics port of [Ghost Pen](https://github.com/iretional/ghost-pen) (`GhostPenRenderer`, `GhostPenMotion`, `GhostPenOverlayManager`, `SystemTabletObserver`) with runtime tilt/hover capability detection and read-only Sidecar / Apple Pencil observation.
- `Sources/OpenNibCore/UI`: SwiftUI Control Center, menu bar controller, floating HUDs, Radial Menu, live hardware visualizer, Ghost Pen preview, and AppKit pressure/tilt test pad.
- `locales/`: externalized `en.json` and `fr.json` translation tables.

### Credits and Acknowledgments

- **[Ghost Pen](https://github.com/iretional/ghost-pen)** by **Ireh Choi (`iretional`)**, licensed under the MIT License: the optional virtual on-screen stylus overlay (3D/2D pen silhouettes, oblique projection, shadow, pressure ring, and One-Euro tilt filter) is adapted natively in Swift and CoreGraphics with the author's permission. See [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) for the full license notice.

### Legal and Trademark Notice

OpenNib is an independent, clean-room open-source project licensed under the [MIT License](LICENSE). It is not affiliated with, endorsed by, or sponsored by Wacom Co., Ltd. or Apple Inc.

Wacom, Intuos, and Intuos Pro are registered trademarks of Wacom Co., Ltd. Apple, macOS, iPad, Sidecar, and Apple Pencil are trademarks of Apple Inc. No proprietary drivers, firmware, libraries, or copyrighted assets from Wacom or Apple are included in this repository. Hardware report parsing is implemented from scratch based on public USB HID descriptors and the open-source Linux kernel HID tablet documentation.

---

<a name="francais"></a>

## Français

Les tablettes graphiques professionnelles d'ancienne generation restent parfaitement fiables pendant plus de dix ans, mais leur support officiel sur macOS a ete abandonne. OpenNib est un pilote macOS natif ecrit integralement en Swift qui communique directement avec le materiel via IOKit HID et convertit chaque entree en evenements Quartz et AppKit natifs.

L'application fonctionne discretement depuis la barre de menus, sans extension noyau (kext), sans service proprietaire et sans dependance externe. Les logiciels comme 3DCoat, Blender, Adobe Photoshop, Krita ou Affinity recoivent directement les evenements natifs de proximite, pression 16 bits, inclinaison, gomme, defilement fluide, pincement zoom et rotation.

### Materiel compatible

La connexion USB filaire et le dongle USB sans fil 2.4 GHz (`056a:0084`) sont pris en charge tous les deux, avec bascule automatique au branchement ou debranchement du cable.

| Gamme | Modeles | Product ID USB | Resolution | Pression | ExpressKeys |
| :--- | :--- | :--- | :--- | :--- | :--- |
| Intuos Pro Small (Gen 1) | PTH-451 | `0x0314` | 31 496 x 19 685 | 2 048 | 6 + Touch Ring |
| Intuos Pro Medium (Gen 1) | PTH-651 | `0x0315` | 44 704 x 27 940 | 2 048 | 8 + Touch Ring |
| Intuos Pro Large (Gen 1) | PTH-851 | `0x0317` | 65 024 x 40 640 | 2 048 | 8 + Touch Ring |
| Intuos5 Touch Small | PTH-450 | `0x0026` | 31 496 x 19 685 | 2 048 | 6 + Touch Ring |
| Intuos5 Touch Medium | PTH-650 | `0x0027` | 44 704 x 27 940 | 2 048 | 8 + Touch Ring |
| Intuos5 Touch Large | PTH-850 | `0x0028` | 65 024 x 40 640 | 2 048 | 8 + Touch Ring |
| Kit sans fil | Recepteur 2.4 GHz | `0x0084` | Auto-detectee | 2 048 | Tablette appairee |
| Apple Pencil via Sidecar | 1re gen, 2e gen, USB-C, Pro | macOS Sidecar | Ecran iPad | Gen 1 / 2 / Pro (tilt sur tous) | Overlay Ghost Pen (lecture seule) |

### Fonctionnalites

- **Stylet** : resolution materielle complete, 2 048 niveaux de pression avec courbe personnalisable (Souple, Normal, Ferme, gamma, seuil, plafond), inclinaison X/Y, hauteur de survol, rotation Art Pen, detection automatique de la gomme, evenements `TabletPointer` 16 bits, lissage adaptatif faible latence, mode absolu (stylet) et mode relatif (souris).
- **Overlay Ghost Pen (Optionnel)** : stylet virtuel non-intrusif affiche au curseur pour les tutoriels, streams ou le retour visuel, adapte de [Ghost Pen](https://github.com/iretional/ghost-pen). Sept styles (Digital 3D, Pointu 3D, Plat 2D, ainsi que Apple Pencil 1re gen, 2e gen, USB-C et Pro), inclinaison temps reel avec filtre One-Euro, sensibilite et tolerance d'inclinaison en survol reglables, anneau de pression (masque automatiquement sur Apple Pencil USB-C), elevation au survol, ombre portee, mode gomme, suivi passif optionnel d'Apple Pencil via Sidecar et des tablettes systeme, couleurs personnalisables, activation rapide depuis la barre de menus ou une ExpressKey, zero consommation au repos ou desactive, et repli automatique en angle fixe pour les tablettes ou stylets sans inclinaison.
- **Mappage** : selection d'ecran multi-moniteur, verrouillage des proportions, editeur visuel de zone active (glisser-deposer et redimensionnement), mode gaucher 180 degres et Mode Precision.
- **Boutons du stylet** : 2 boutons entierement remappables avec clic au survol et deltas souris reels pour la navigation 3D (orbite, pan, rayon de brosse dans 3DCoat).
- **ExpressKeys et Touch Ring** : 6 ou 8 ExpressKeys configurables (raccourcis, modificateurs maintenus fusionnes proprement avec le clavier et la souris physiques, clics souris, actions du pilote), apercu HUD au toucher capacitif, activation tactile optionnelle sans clic physique (avec delai anti-effleurement sur tablettes compatibles), Touch Ring 72 pas a 4 modes avec pilotage reel des 4 LEDs du ring et des 4 LEDs de coins (en USB filaire et en sans fil).
- **Raccourcis barre de menus** : activation et desactivation rapides du Multi-Touch, des ExpressKeys tactiles (sans clic), de Ghost Pen et d'Apple Pencil (Sidecar) directement depuis l'icone de la barre de menus.
- **Menu Radial** : menu circulaire flottant a 8 secteurs configurables autour du curseur.
- **Multi-Touch** : rejet de paume automatique avec delai reglable, trackpad 1 doigt isotrope avec acceleration, tap-to-click et double-tap glisser, defilement 2 doigts avec inertie, tap 2 doigts clic droit, zoom par pincement natif macOS (`Magnify` ou replis molette/raccourci), rotation native 2 doigts, glisser 3 doigts ou balayages Mission Control / Expose / Bureaux, taps 3 et 4 doigts.
- **Suivi batterie sans fil** : pourcentage en direct, etat de charge et alerte de batterie faible configurable.
- **Profils par application** : bascule automatique selon l'application au premier plan (profils preconfigures pour macOS, 3DCoat, Blender et Photoshop), export et import JSON, interface complete en francais et en anglais.

### Installation (macOS 14+)

1. Telechargez le fichier `OpenNib-x.y.z-macos-arm64.dmg` (ou `.zip`) depuis la page [Releases](https://github.com/infinition/OpenNib/releases).
2. Glissez `OpenNib.app` dans `/Applications`.
3. L'application open source etant signee en ad-hoc sans certificat Apple Developer payant, retirez l'attribut de quarantaine macOS une seule fois dans le Terminal :
   ```bash
   xattr -cr /Applications/OpenNib.app
   ```
4. Lancez `OpenNib.app`, cliquez sur **Ouvrir Reglages Accessibilite** et activez **OpenNib** dans *Reglages Systeme > Confidentialite et securite > Accessibilite*.

Apres une mise a jour vers une nouvelle version, si macOS cesse de transmettre les mouvements du curseur, reinitialisez l'autorisation Accessibilite avec :

```bash
tccutil reset Accessibility com.infinition.OpenNib
```

Puis cochez a nouveau **OpenNib** dans les reglages Accessibilite.

### Compiler depuis les sources

Necessite macOS 14+ et les outils en ligne de commande Xcode (`swift` 6+).

```bash
git clone https://github.com/infinition/OpenNib.git
cd OpenNib
swift test
./scripts/build_app.sh --install
open /Applications/OpenNib.app
```

Pour generer egalement le `.dmg`, le `.zip` et les sommes SHA-256 :

```bash
./scripts/build_app.sh --dmg
```

### Credits et remerciements

- **[Ghost Pen](https://github.com/iretional/ghost-pen)** par **Ireh Choi (`iretional`)**, sous licence MIT : l'overlay optionnel de stylet virtuel a l'ecran (silhouettes 3D/2D, projection oblique, ombre portee, anneau de pression et filtre d'inclinaison One-Euro) est adapte nativement en Swift et CoreGraphics avec l'autorisation de son auteur. Voir [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) pour la licence complete.

### Mention legale et marques deposees

OpenNib est un projet open source independant distribue sous [licence MIT](LICENSE). Il n'est ni affilie, ni approuve, ni sponsorise par Wacom Co., Ltd. ni par Apple Inc.

Wacom, Intuos et Intuos Pro sont des marques deposees de Wacom Co., Ltd. Apple, macOS, iPad, Sidecar et Apple Pencil sont des marques deposees d'Apple Inc. Aucun pilote proprietaire, firmware, bibliotheque ou ressource sous droits d'auteur de Wacom ou d'Apple n'est inclus dans ce depot. Le decodage des rapports materiels a ete reecrit de zero a partir des descripteurs USB HID publics et de la documentation ouverte du pilote noyau Linux.
