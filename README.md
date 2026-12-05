# ECHO – UEVR profile

A hand-built [UEVR](https://github.com/praydog/UEVR) profile that makes ECHO playable in VR, tested in play.

![ECHO in VR: pistol in hand in the palace hall](images/echo-1.jpg)

- Aiming and on-screen displays rearranged for VR
- The weapon is aimed with the right controller
- Hologram display fixed in front of the body
- 3D crosshair (VR Crosshair module, included)

## Install

1. Download `Echo-Win64-Shipping.zip` from the [latest release](https://github.com/eiseneuter/uevr-echo/releases/latest).
2. Open `%APPDATA%\UnrealVRMod` and extract the zip there, so that the profile ends up in `%APPDATA%\UnrealVRMod\Echo-Win64-Shipping`. The zip contains the profile files directly (no top folder) – extract it *into* `Echo-Win64-Shipping`.
3. Start the game, inject UEVR as usual. The script (`scripts/v0.71 Echo VR - by Eisen.lua`) loads automatically; its options are in the UEVR menu under *Script UI*.

If you already have a profile for this game, back up that folder first.

## Contents

`Echo-Win64-Shipping/` is the complete profile as shipped in the release: UEVR settings (`config.txt`, `cameras.txt`, `cvars_*.txt`), the Lua script in `scripts/` and attached components in `uobjecthook/`.

## Credits

UEVR by [praydog](https://github.com/praydog/UEVR). ECHO belongs to its developers and publishers; this profile is a fan-made mod and not affiliated with them. More: [eisenvibe.vercel.app](https://eisenvibe.vercel.app) · [youtube.com/@VR.Injektor](https://www.youtube.com/@VR.Injektor)

## License

[MIT](LICENSE) © 2026 Eisen