# Sabeeer 本地签名证书

`Resources/Signing/SabeeerLocalSign.p12` 是项目自带的本地代码签名证书，`scripts/build.sh` 默认自动导入临时钥匙串并用它签名，无需 Apple 开发者账号。

- 证书 CN：`Sabeeer Local Sign`
- p12 密码：`sabeeer`
- SHA-1 指纹：`91:74:28:18:6E:18:7C:B3:D2:65:C9:87:B2:4F:E8:71:C5:93:63:45`
- 有效期至：2056-12-14

## 为什么需要它

macOS 的隐私权限（屏幕录制、辅助功能等）绑定应用的代码签名身份。ad-hoc 签名没有稳定证书，身份是每次构建都会变化的 `cdhash`，所以更新后权限会全部丢失。

使用固定证书后，designated requirement 变为：

```text
identifier "com.ming.sabeeer" and certificate root = H"917428186e187cb3d265c987b24fe871c5936345"
```

只要证书和 `CFBundleIdentifier` 不变，后续更新会复用同一身份，系统权限无需重新授予。

## 使用方式

```zsh
./scripts/build.sh release
```

默认就是自签证书。也可以显式指定系统钥匙串里的其他证书，或回退到 ad-hoc：

```zsh
CODESIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" ./scripts/build.sh release
CODESIGN_IDENTITY="-" ./scripts/build.sh release
```

## 注意

- 该证书及私钥是公开放在仓库里的，只用于本地构建时保持权限稳定，不代表任何可信发布者身份。
- 自签证书不能通过 Gatekeeper 验证，首次打开若提示“已损坏”，仍需执行 `xattr -cr /Applications/Sabeeer.app`。
- 从旧的 ad-hoc 版本切换到自签版本时，需要最后重新授予一次权限；之后更新不会再丢失。