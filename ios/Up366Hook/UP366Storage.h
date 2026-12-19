// SPDX-License-Identifier: GPL-3.0-or-later
//
// App Group 容器重定向。
//
// 天学网把登录态与资源缓存存在 App Group 容器 `group.impush` 里（原始
// entitlements 中 `com.apple.security.application-groups = [group.impush]`）。
// 用免费个人账号重签后，描述文件里没有 application-groups entitlement，
// `containerURLForSecurityApplicationGroupIdentifier:` 会返回 nil，导致数据
// 无法持久化——表现就是每次启动都要重新下载资源并重新登录。
//
// 这里把「取不到真实 App Group 容器」的调用重定向到 App 自己沙盒内的一个
// 稳定目录，让数据照常落盘、跨启动保留。

#import <Foundation/Foundation.h>

/// 安装 App Group 容器回退 hook。可重复调用，内部只生效一次。
void UP366StorageInstall(void);
