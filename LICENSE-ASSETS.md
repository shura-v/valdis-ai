# Asset & Branding Licenses

The source code in this repository is licensed under the **GNU Affero General Public License v3.0** (see [LICENSE](LICENSE)).

The third-party 3D assets and project branding listed below are **excluded** from the GNU AGPL v3.0 license and are subject to separate terms.

## 3D Avatars (`Packages/ValdisRealityContent/Sources/ValdisRealityContent/ValdisRealityContent.rkassets/`)

Applies to the bundled avatar directories (`f-pink-hair`, `m-jacket`, `n-bear`):

1. **Avatar models and textures** (`main.usdc`, `textures/*`):
   - Originally created with and exported from **Ready Player Me** (`Wolf3D`), converted to `.usdc` for RealityKit.
   - Licensed under **Creative Commons Attribution-NonCommercial-ShareAlike 4.0 International (CC BY-NC-SA 4.0)**: https://creativecommons.org/licenses/by-nc-sa/4.0/
   - Attribution: Ready Player Me.
   - **Non-commercial only:** these assets may not be used for commercial purposes. Any derivatives of these assets must be shared under CC BY-NC-SA 4.0.

2. **Idle animation clips** (`f-pink-hair/idle.usdc`, `m-jacket/m-jacket MixamoBreathingIdle.usdc`, `n-bear/MixamoStandingIdle.usdc`):
   - Derived from **Adobe Mixamo** animations and baked onto the avatar rigs for RealityKit.
   - These files remain third-party assets subject to Adobe's Terms of Use. They are **not** licensed under AGPL-3.0 and may **not** be extracted or redistributed as standalone animation assets.

If you fork Valdis for commercial distribution or want a repository free of third-party non-commercial assets, replace the contents of `ValdisRealityContent.rkassets/` with your own or CC0-licensed models and animations.

## Branding & App Icons

The **Valdis** name, logo, and app icons (`Valdis/Assets.xcassets/`, `Valdis/AppIcons/`, `Valdis MacOS/Assets.xcassets/`) are Copyright © Alexander Vlasov. The AGPL-3.0 license for the source code does not grant trademark or branding rights; forks must use a distinct name and icon when distributing builds.
