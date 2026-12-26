# olbel Desk

olbel Desk is a remote desktop client by [olbel](https://olbel.com). It is a modified version of
[RustDesk](https://github.com/rustdesk/rustdesk) and is not affiliated with or endorsed by the RustDesk project.

olbel Desk 是 olbel 的远程桌面客户端，基于 RustDesk 修改，与 RustDesk 官方无关。

## Changes from RustDesk

Based on RustDesk 1.5.5, commit [`8fb3cfc846f3`](https://github.com/rustdesk/rustdesk/commit/8fb3cfc846f36ec0c4d9b42a0208fd3a007eb36c), modified in December 2026:

- name, icons, bundle identifier and links (macOS only so far)
- the default server is set at build time, optionally reached over WebSocket on port 443 only
- remote screens fit the window by default
- account login is hidden, update checks against rustdesk.com are off
- upstream GitHub workflows are removed

The Rust side of the branding is in [`src/brand.rs`](src/brand.rs), the icons come from [`res/brand/gen_icons.py`](res/brand/gen_icons.py).

## Build

```sh
git clone --recurse-submodules https://github.com/guokm/OlbelDesk.git
cd OlbelDesk
cp brand.example.env brand.local.env   # fill in your own server and its public key
```

Then follow the [RustDesk build guide](https://rustdesk.com/docs/en/dev/build/) with `python3 build.py --flutter`.
`res/brand/build_mac.sh` has the exact macOS steps, signing and dmg included.

You need a running [RustDesk Server](https://github.com/rustdesk/rustdesk-server). With `OLBEL_WEBSOCKET=Y` its
`hbbs` must be the modified one from the [`server`](https://github.com/guokm/OlbelDesk/tree/server) branch: the
upstream one does not let devices register over WebSocket.

## License

[AGPL-3.0](LICENCE), same as RustDesk. Copyright © Purslane Tech Pte. Ltd. and the RustDesk contributors; modifications © 2026 olbel.
