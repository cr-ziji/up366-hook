# up366-hook · iOS 移植

把天学网 Android 客户端的 LSPosed 模块（`com.up366.mobile`）移植到 iOS：用 **砸壳 + ipaPatch**
（注入 dylib + 重签名）在 iOS 天学网 App 内实现同样的功能——进程内网络调试面板、抓包、
HTTPS 解密、WebView 远程调试。

> 仅供学习与研究使用，严禁商用。本项目不修改、不重分发天学网 IPA。
> 砸壳产物与签名证书只保留在本地，不进入本仓库。

---

## 1. 目录结构

```text
ios/
├── build.sh                    # 用 Xcode 自带 SDK 直接编译 dylib（PLATFORM=device|simulator）
├── Makefile                    # make → ./build.sh（真机版）
├── Up366Hook/                  # 注入的 Objective-C 源码（10 个文件，对应 Android 模块）
│   ├── UP366Entry.m            # 入口 + constructor，安装顺序编排
│   ├── UP366Swizzle.m          # method swizzle 基础设施（幂等、失败不冒泡）
│   ├── UP366Config.m           # NSUserDefaults 配置存储
│   ├── UP366Log.m              # 脱敏 NDJSON 日志 + 内存环形缓冲
│   ├── UP366LogFile.m          # 可选日志文件（Documents/up366/logs/）
│   ├── UP366Proxy.m            # URLSession/CFNetwork 全局代理
│   ├── UP366Trust.m            # SecTrustEvaluate* interpose + 各 delegate 信任钩子
│   ├── UP366Timeout.m          # 大文件下载不超时
│   ├── UP366WebView.m          # WKWebView 代理 / 信任 / 网页检查器
│   └── UP366UI.m               # 悬浮按钮 + 面板（独立透传 UIWindow）
└── ipapatch/
    ├── patch_ipa.sh            # 真机主流程：注库 + 重签 + 重打包 + 安装
    ├── simulator_install.sh    # 模拟器流程：注库 + 重启（免砸壳/免重签）
    └── tools/inject_dylib.py   # 向 Mach-O 注入 LC_LOAD_DYLIB（optool/insert_dylib 的零依赖替代）
```

## 2. 功能对照

| 能力 | Android（LSPosed） | iOS（本移植） | 默认 |
|---|---|---|---|
| 注入式面板 | DecorView 兄弟 View | 独立透传 UIWindow 悬浮按钮 + 面板 | 开 |
| 应用全局代理 | ProxySelector + OkHttp + WebView ProxyController | NSURLSession/CFNetwork 的 `connectionProxyDictionary` + iOS 17 的 `proxyConfigurations` | 关 |
| WKWebView 代理 | WebView Chromium 代理 | `WKWebsiteDataStore.proxyConfigurations`（**需 iOS 17+**） | 关 |
| 信任自定义证书 / 信任全部 | OkHttp / SSLContext / WebView | SecTrustEvaluate* 的 `__DATA,__interpose` + URLSession/NSURLConnection/WKWebView 的认证 challenge 钩子 | 关 |
| WebView 远程调试 | `setWebContentsDebuggingEnabled` + chrome://inspect | WKWebView `inspectable`（iOS 16.4+，旧系统走私有开关）+ Safari 网页检查器 | 关 |
| 大文件下载不超时 | OkHttp interceptor + Socket + WatchDog | NSURLSession/NSURLConnection 任务创建钩子 + `setTimeoutInterval:` | 开 |
| 日志文件 | files/up366/logs/ NDJSON | Documents/up366/logs/ NDJSON | 关 |

其余只读观察代码（Activity、WebView、桥、题包解析等）不在本移植范围内，面板默认关闭。

## 3. 前置条件

- macOS + Xcode（`xcrun`、`iphoneos` SDK、`codesign`、`PlistBuddy`）。
- 一台用于砸壳的设备（越狱）或已获得解密 IPA 的方式。
- 签名二选一：
  - **越狱设备**：`ldid`（假签，免开发者账号，推荐配合砸壳流程）；
  - **非越狱设备**：Apple 开发者证书 + 描述文件（`codesign` 真签）。

## 4. 完整流程

### 第 0 步：砸壳（获取解密 IPA）

砸壳需要在一台**越狱**的 iPhone 上进行，产出已解密的 `.ipa`（或 `.app`）：

```bash
# 方式 A：frida-ios-dump（Mac 端，需设备装 frida + openSSH）
git clone https://github.com/AloneMonkey/frida-ios-dump.git
cd frida-ios-dump
pip3 install -r requirements.txt
python3 dump.py 天学网        # 或 python3 dump.py -u <udid> <bundleId>
# 产物在当前目录：<bundleId>.ipa（已解密）

# 方式 B：bagbak（设备端，需越狱 + 终端）
#   iOS 设备上：bagbak <bundleId>   → 导出解密 .app
#   再用 scp 拉回 Mac
```

> iOS 的 bundleId 与 Android 的 `com.up366.mobile` 可能不同，请从 App Store 链接
> （`apps.apple.com/.../id<数字>`）或 `ideviceinstaller -l` 查实际值。脚本会从
> `Info.plist` 的 `CFBundleIdentifier` 自动识别，无需手动改。

### 第 1 步：构建 dylib

```bash
cd ios
./build.sh        # 或 make
# 产物：build/Up366Hook.dylib（arm64，iOS ≥ 14.0）
```

### 第 2 步：注库 + 重签 + 重打包

```bash
# 越狱 + ldid 假签
SIGN_METHOD=ldid ./ipapatch/patch_ipa.sh /path/to/天学网_decrypted.ipa

# 开发者证书真签 + 安装到已连接设备
SIGN_IDENTITY="Apple Development: you@example.com (TEAMID)" \
INSTALL=1 ./ipapatch/patch_ipa.sh /path/to/天学网_decrypted.ipa
```

脚本做的事：解包 IPA → 找到主可执行文件 → 把 `Up366Hook.dylib` 拷入 `Frameworks/` →
用 `inject_dylib.py` 注入 `@executable_path/Frameworks/Up366Hook.dylib` → 重签（先签嵌套代码、
后签 App）→ 重打包为 `<app>-Up366Hook.ipa`。

可用环境变量：`SIGN_METHOD`（auto/ldid/codesign/none）、`SIGN_IDENTITY`、`LOAD_WEAK`（=1 用弱加载，
缺 dylib 不崩溃）、`INSTALL`、`KEEP_WORKDIR`。

### 第 3 步：安装

```bash
ideviceinstaller -i 天学网-Up366Hook.ipa    # 或 INSTALL=1 让脚本自动装
```

## 5. 使用

1. 安装并打开天学网，屏幕上出现可拖动的悬浮「网」按钮（位置持久化）。
2. 点按展开「UP366 网络调试」面板，面板跟随系统深浅色。
3. **应用全局代理**：填主机与端口（如 `127.0.0.1:8080`），勾选「启用代理」或点「应用代理」。
   对**之后创建的** URLSession/NSURLConnection 生效；已建立的连接需重启天学网。
4. **信任全部证书**：勾选后放行任意证书与主机名，覆盖 URLSession、NSURLConnection、WKWebView
   以及 `SecTrustEvaluate*` 校验。仅用于验证抓包是否生效，测试完请关闭。
5. **WebView 调试**：勾选后按面板「复制 Safari 调试说明」操作（Safari → 开发 → 设备 → 网页检查器）。
6. **日志**：面板内开启「写日志文件」，脱敏 NDJSON 写入 `Documents/up366/logs/`。

## 6. 边界与隐私

- dylib 只注入天学网进程，不声明任何导出组件、不监听外部事件、不提供 IPC。
- 配置保存在天学网自己的 `NSUserDefaults`，证书/代理/开关均不对外暴露。
- 日志中的 Cookie/Token 等字段默认脱敏；标识符用不可逆 SHA-256 短哈希。
- 日志仅写天学网沙盒 `Documents/up366/logs/`，清除 App 数据会一并删除。

## 7. 已知限制

- **WKWebView 代理需要 iOS 17+**（`WKWebsiteDataStore.proxyConfigurations`）。iOS 14–16 上
  WebView 代理不可用，面板会如实提示；URLSession/CFNetwork 代理不受影响。
- 信任全部证书依赖 `__DATA,__interpose` 拦截 `SecTrustEvaluate*`，仅对 dylib 之后发起的校验生效；
  已建立的连接建议重启 App。
- 注入会失效原代码签名，因此**必须重签**后才能安装（`patch_ipa.sh` 已自动处理）。

## 8. 模拟器验证（免越狱 / 免砸壳 / 免重签）

**能不能用模拟器？分两种情况：**

- **要 hook 的目标是「天学网」这个 App Store 应用 → 不行。** 模拟器只能运行
  「模拟器架构（arm64-simulator）」的二进制，而天学网在 App Store 上只有真机 arm64 版本
  （砸壳产物同样是真机架构），装不进模拟器；它的模拟器构建产物只有开发者自己才有。
- **目标只是验证这套 hook 技术（代理 / 信任 / WebView 调试 / 下载超时是否生效）→ 完全可以，而且更省事。**
  模拟器 App 无 FairPlay 加密、无严格签名校验，省掉了砸壳和重签两个最麻烦的步骤。

模拟器验证步骤：

```bash
# 1. 编译模拟器版 dylib（真机/模拟器 Mach-O platform 不同，不能混用）
cd ios
PLATFORM=simulator ./build.sh        # 产物：build/Up366Hook.sim.dylib（platform 7）

# 2. 把任意一个已装进模拟器的 App（含你自己的测试 App）注库并重启
./ipapatch/simulator_install.sh com.example.MyApp
#   内部：simctl 定位 .app → 拷 dylib 入 Frameworks → 注入 LC_LOAD_DYLIB → 重启

# 3. 看日志
xcrun simctl spawn booted log stream --predicate 'eventMessage CONTAINS "UP366-P0"'
```

要点：

- 真机 dylib（`platform 2`）与模拟器 dylib（`platform 7`）**不通用**，`dyld` 会拒绝加载跨 platform 的库，
  所以必须用 `PLATFORM=simulator` 重新编译。
- 模拟器上 `SecTrustEvaluate*` 拦截、URLSession 代理、WKWebView 调试都走同一套代码，可作为真机行为的前置验证。
- `simulator_install.sh` 需要目标 App 已在模拟器中安装；默认操作 `booted` 模拟器，可用 `DEVICE=<udid>` 指定。

## 9. 没有越狱设备怎么办（无越狱 sideload）

无越狱的难点不在「注入 / 签名」（这些都能做），而在「砸壳」——砸壳几乎必须有一台越狱设备。
所以无越狱路线分成两步：

**第一步：拿到解密 IPA（三选一）**

- 用一台能越狱的旧设备（A11 及以下的 iPhone 6s/7/8，checkra1n/unc0ver 等）跑
  `frida-ios-dump` / `bagbak` 砸一次壳；
- 借用他人的越狱设备砸壳，产出解密 IPA 后拉回自己的电脑；
- （仅当目标 App 没做 SSL Pinning）**直接跳过改包**：Charles / Proxyman / Fiddler + 在 iOS
  信任抓包工具的 CA 证书，走 Wi-Fi 代理就能抓到明文 HTTPS。只有遇到证书固定（pinning）才需要改包。

**第二步：注入 + 重签 + 安装到你的非越狱设备**

```bash
# 只注入、不签名 —— 产出「已注入但未签名」的 IPA
SIGN_METHOD=none ./ipapatch/patch_ipa.sh 天学网_decrypted.ipa

# 用 Sideloadly / AltStore 打开上面的产物，重签并安装到你的设备
#   免费个人开发者账号：7 天有效，到期重签一次（限制 3 个 App）
#   付费开发者账号($99/年)：1 年有效
```

说明：

- `patch_ipa.sh` 的 `codesign` 路径（`SIGN_IDENTITY=...`）本身也支持真签，但个人 sideload 用
  Sideloadly / AltStore 更省心——它们自动处理描述文件、entitlements、bundle id 对齐等细节。
- **TrollStore**：设备 iOS 在 14.0–16.6.1、17.0 等受支持版本时，可免越狱、免签名永久安装注入后的
  IPA，但版本门槛严格，且**仍需先有解密 IPA**。版本不符则不可用。

