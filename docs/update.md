# 版本更新（olbel Desk）

设置 → 关于 里可以检查更新。客户端每天最多自动检查一次，发现新版本只提示，不会自动下载或安装。

## 流程

1. 读取 `OLBEL_UPDATE_URL` 的 JSON 和 `<同一地址>.sig`，用打包时写入的 ed25519 公钥验证签名。
2. 版本号比当前新才提示，用户可以选「稍后提醒」（24 小时）。
3. 用户点「下载并验证」后，依次检查：文件大小和 SHA-256、安装包里应用的代码签名、Bundle ID 和签名证书是否与正在运行的应用一致。
4. 全部通过才打开安装包，由用户自己拖进「应用程序」。任何一步不通过都会删除下载的文件并说明原因。

下载和验证目前只支持 macOS。Windows、Linux 会显示新版本信息，并引导到官网。

## 配置

`OLBEL_UPDATE_URL`（必须 `https`）和 `OLBEL_UPDATE_PUB_KEY` 写进 `brand.local.env`，两个都有才启用。没有配置时，关于页会说明没有更新源。

第一次使用先生成密钥。私钥文件不要提交、不要放到服务器上，丢了就只能让用户手动安装下一个版本：

```bash
swift res/brand/sign_update.swift keygen update-key.txt
```

命令会输出 `OLBEL_UPDATE_PUB_KEY=…`，把这一行加进 `brand.local.env` 再打包。

## 发布新版本

1. 把 `src/brand.rs` 里的 `RELEASE` 加一（例如 `1.5.5-4` 改为 `1.5.5-5`），用同一张签名证书打包。
2. 写好更新说明，生成并签名版本文件：

```bash
swift res/brand/sign_update.swift sign update-key.txt OlbelDesk.dmg 1.5.5-5 https://download.example.com/OlbelDesk.dmg notes.txt out
```

3. 先上传 DMG，再上传 `out/` 里的两个文件。
