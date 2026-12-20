# VPsing 仓库说明

VPsing 是 [FLsing](https://github.com/WEP-56/FLsing) 的独立开源分支，已移除账号登录、会员、站点订阅与托管配置拉取，只保留普通订阅导入与本地 vp_core 内核控制。

仓库：`https://github.com/x0rz4/VPsing`

## 目录架构

```
android/                Android 宿主（Kotlin + Gradle）
  app/src/main/kotlin/com/vpsing/vpsing/
    MainActivity.kt         Flutter 通道：文件选择、设备信息、VPN 启动
    VpsingApplication.kt    MMKV 初始化
    vpcore/                 VPN 服务、内核 IPC、状态推送、流量统计
  app/src/main/jniLibs/     构建产物，不入库
assets/
  rule_sets/              内置 geoip/geosite 规则
  earth_map.jpg, logo.png 界面资源
docs/                     设计文档与路线图
lib/
  app/                    MaterialApp 与主题装配
  core/                   内核接口、主题、通用组件
  data/
    models/               订阅与配置模型
    services/             订阅解析、设置、规则、内核服务
    storage/              MMKV 键值与订阅存储
  models/                 界面层数据模型
  providers/              AppState、ThemeProvider
  ui/
    pages/                首页、节点、设置、高级网络
    widgets/              地球、控制卡片、抽屉等组件
test/                     单元与 Widget 测试
tool/
  patches/                vp_core 本地补丁队列
  build_vpcore.sh         编译内核 .so
  build_cloud_android.sh  完整云端构建流程
```

## 架构约束

- 单文件不超过 1000 行。
- 不写兜底式兼容代码；目标功能做完整，不做半成品。
- 涉及实机行为（VPN、通知、分应用代理）的改动，需提示用户在真机验证。
- 不以 MVP 为标准，代码应可直接长期维护。

## 版本与构建号

版本定义在 `pubspec.yaml` 的 `version` 字段，格式为 `x.y.z+build`。

- 当前基线：`0.0.1+1`。
- `x.y.z` 是 `versionName`，`build` 是 `versionCode`。
- **每次发布必须递增 `build`**，否则 Android 无法覆盖安装；同一版本号不可重复发布。
- 递增规则：
  - `z`：缺陷修复、文案与依赖更新。
  - `y`：新增功能或行为变更。
  - `x`：不兼容变更，例如包名、配置格式调整。
- 发布新版本时同步创建 tag，例如 `v0.0.2`，触发 `release.yml`。

## 签名与持续更新

Android 要求**同一 applicationId 的所有版本使用同一签名证书**，否则无法覆盖安装，只能卸载重装。因此：

- 正式分发必须使用固定的 release keystore，不能使用 debug 证书。
- 云端构建通过仓库 Secrets 注入签名：
  - `KEYSTORE_BASE64`：keystore 文件的 base64
  - `KEYSTORE_PASSWORD`
  - `KEY_ALIAS`
  - `KEY_PASSWORD`
- `android/app/build.gradle.kts` 在缺少 `android/key.properties` 时回退 debug 签名，仅用于本地调试，**不可用于发布**。
- keystore 与口令不得入库；`.gitignore` 已排除 `*.jks`、`*.keystore`、`android/key.properties`、`/signing-info.md`。
- 一旦丢失 keystore，已安装用户将无法升级，只能卸载重装，请离线备份。

## 构建

本地：

```bash
flutter pub get
flutter analyze
flutter test
flutter build apk --release
```

云端完整流程（含内核编译）：

```bash
rustup target add --toolchain 1.100.0 aarch64-linux-android
cargo +1.100.0 install cargo-ndk --version 3.5.4 --locked
bash tool/build_cloud_android.sh
```

内核固定为 vp_core `6546b753b39da4283ce4bde178cb8ada7fc4fbf6`，本地补丁位于 `tool/patches/`，按序号顺序应用。

## 与上游的关系

本仓库与 FLsing **不共享提交历史**，包名与类名已改为 `vpsing`。上游改进需人工挑选后在本仓库单独提交，不要把本仓库的改动推回上游。
