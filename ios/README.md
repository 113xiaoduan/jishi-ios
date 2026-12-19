# iOS（免 Mac）：GitHub Actions 云构建 → Windows 用 Sideloadly 自签安装

包内容：
- `Jishi.app`：WKWebView 壳，加载 https://186.244.255.92.sslip.io/app
- `PlugIns/ScreenBroadcast.appex`：ReplayKit 屏幕广播扩展。通话中点「共享屏幕」→ 在 App 弹出的系统广播面板里点「开始直播」→ 扩展把屏幕画面（宽 ≤600px、≤10fps、JPEG）推给服务器 `/ws-screen` → 服务器转发给通话对方，对方在通话界面里实时看到（canvas）。

限制（iOS 平台限制，非本实现问题）：
- 只能共享屏幕给别人看，不能让别人控制这台 iPhone
- 只能在通话接通后共享；停止方式：点屏幕顶部红色胶囊 →「停止」，或在控制中心停掉录屏

## 一、GitHub 云构建

1. 新建一个 GitHub 仓库（公共仓库的 macOS runner 不扣分钟；私有仓库按 10 倍折算 Free 额度）
2. 在本目录推上去（首次 push 会弹出 Git Credential Manager 的 GitHub 登录）

```powershell
cd "C:\源码\闲鱼app"
git remote add origin https://github.com/<你的用户名>/<仓库名>.git
git add ios .github
git commit -m "ios: ReplayKit 屏幕广播扩展 + 云构建"
git push -u origin master
```

3. 仓库 → **Actions** → **iOS unsigned IPA** → **Run workflow**（或 push 到 ios/** 时自动触发）
4. 等约 3~5 分钟，进这次运行页面，底部 **Artifacts** → 下载 `Jishi-unsigned-ipa.zip` → 解压得 `Jishi-unsigned.ipa`

## 二、Windows 用 Sideloadly + 免费 Apple ID 自签安装

1. 电脑装 **Sideloadly**（sideloadly.io），iPhone 用数据线连电脑并在手机上点「信任此电脑」
2. 打开 Sideloadly：IPA 拖入 `Jishi-unsigned.ipa`，Apple ID 填自己的免费 Apple ID，点 Start
3. 输入 Apple ID 密码 / 双重认证验证码，等待签名并安装（免费账号：证书 7 天有效，过期用同样流程重签）
4. iPhone：设置 → 通用 → VPN与设备管理 → 开发者 App → 信任该 Apple ID
5. iOS 16+：设置 → 隐私与安全性 → 开发者模式 → 打开并重启（否则打不开）
6. 手机打开「闲创铺」→ 登录 → 允许麦克风/摄像头/通知

## 三、用屏幕共享

1. 通话接通后点 **共享屏幕**
2. App 中间弹出小面板：点里面的圆形录制按钮 → 弹出系统「开始直播」确认 → 点「开始直播」
3. 页面提示对方开始共享；对方通话界面出现你的屏幕
4. 停止：点屏幕顶部红色胶囊 →「停止」（或在控制中心停掉录屏），对方画面自动关闭

## 四、App Group / 令牌说明

扩展没法直接读主 App 的数据（免费签名不带 App Group），所以主 App 把一次性屏幕令牌写到系统剪贴板 (`jishi-screen|token|wss-url`)，扩展启动时从剪贴板读出来连服务器。首次可能弹「允许粘贴」，选**允许**。

## 五、Workflow 关键点（排错用）

- `xcodegen generate` 生成工程；`-scheme Jishi -sdk iphoneos CODE_SIGNING_ALLOWED=NO` 编未签名包
- 工作流有一个 `Ensure app extension embedded` 步骤：若构建没自动把 `ScreenBroadcast.appex` 放进 `Jishi.app/PlugIns/` 会手动补拷贝
- 打包结构必须是 `Payload/Jishi.app`（含 `PlugIns/ScreenBroadcast.appex`）再 zip 成 ipa

## 六、本地 Mac 构建（可选）

```bash
brew install xcodegen
cd ios && xcodegen generate
open Jishi.xcodeproj   # 在 Xcode 里选自己的 Team 直接 Run 到真机
```
