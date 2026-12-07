# WarmUp

原生 macOS 暖机、监控和电源分析工具，SwiftUI + Metal，最低 macOS 14。当前版本为 0.4.2。

## 运行

双击 `dist/WarmUp.app`。或者执行：

```sh
./scripts/build-app.sh
open dist/WarmUp.app
```

可用 Xcode 打开 `Package.swift`。默认的本地构建使用 ad-hoc 签名。对外分发请使用 [GitHub Releases](https://github.com/poetcc/WarmUp/releases) 中经过 Developer ID 签名和 Apple 公证的版本。

## 应用内更新

配置好更新源的发布版在「WarmUp」菜单和「设置」里提供「检查更新…」。手动更新由 Sparkle 显示下载进度、验证签名，并在确认安装后重新打开应用。设置中的「自动检查更新」默认开启，「自动下载并安装更新」可以单独开启。

首次启用应用内更新时，需要手动安装一次带更新配置的版本。之后的版本沿用同一 Sparkle 更新密钥。首次配置可以用 Sparkle 的 `bin/generate_keys --account local.warmup.mac` 创建钥匙串条目，再用 `--account local.warmup.mac -p` 读取公钥并设为 `WARMUP_UPDATE_PUBLIC_KEY`。

发布构建使用 `WARMUP_SIGN_IDENTITY` 指定 Developer ID Application 证书，通过 `WARMUP_VERSION` 和 `WARMUP_BUILD_NUMBER` 设置版本和递增的构建号。构建后运行 `scripts/package-release.sh`，并通过 `WARMUP_NOTARY_PROFILE` 指定钥匙串中的公证配置。脚本会公证应用与 DMG，再生成 Sparkle 签名的 `appcast.xml`，成品保存在 `dist/releases/v版本号/`。

将 `WarmUp-macOS.dmg`、`WarmUp-macOS.zip` 和 `appcast.xml` 附到同一个版本的 [GitHub Release](https://github.com/poetcc/WarmUp/releases)。资料完整后再将该版本设为最新发布。现有网站的 ZIP 下载地址会继续使用，应用内更新通过 [appcast.xml](https://github.com/poetcc/WarmUp/releases/latest/download/appcast.xml) 下载对应版本的 DMG。

## 已实现

- 30 / 60 / 90 / 120 秒快速暖机，启动即请求 100% 计算强度；独立 CPU 多线程与 Metal GPU 引擎。
- 暖机倒计时、一键停止、完成提示音；可自动转入微暖 30% / 舒适 55% / 暖手 80% 保温，15 / 30 / 60 分钟时限；支持开启无级调节，0–100% 连续滑杆实时生效，0% 暂停产热但保温计时继续。
- 依 CPU 核心数量建立工作线程，GPU 根据真实单批执行时间调节计算规模；保温随其他工作负载平滑退让。
- 启动时显示暖机仪表台，下方是带指针和一分钟历史曲线的 CPU、GPU、内存及整机功耗仪表。顶部可切换暖机、总览、系统监控、能源、电池与设备，右上角单独打开设置。历史范围支持 1 / 5 / 15 分钟。菜单栏在同一页显示系统读数、迷你 Power Flow 和已连接的外接物理存储。
- 外接存储显示型号、容量、连接方式和磁盘编号。推出会处理整块物理盘。磁盘正被使用时可取消或重试，强制推出需要额外确认。系统报告推出成功后，硬盘盒的供电和指示灯仍由硬件决定。
- 「显示设置」可选择菜单栏指标、默认弹窗、悬浮表组合、独立尺寸、透明度与置顶。右键悬浮表可隐藏全部或停止计算。
- Mach CPU / 内存统计、IORegistry GPU 占用、IOKit 电池、磁盘可用容量，以及只读 SMC 的 CPU、GPU 温度和各路风扇转速。
- 独立计算进程，控制管道关闭、6 秒无心跳、独立期限到期时退出；休眠、退出、监控失联、低电量时停止。
- 热状态 serious / critical 停止；fair 限制为最高 60%，不缩减线程；内存保护才缩减线程和缓冲区。系统内存压力 warning 减载，critical 停止。
- 以暖机启动时系统 swap 为基线：新增 128 MB 或平滑换出达到 8 MB/s 减载；新增 512 MB 或换出达到 64 MB/s 停止。阈值为初版保守策略，待机型实测。

## 内存与磁盘约束

CPU 使用少量寄存器 / 栈数据反复计算。GPU 全速时最多交替使用两个 512 KiB 缓冲区，允许两个短任务在途。降载后使用单个缓冲区，内存保护时缩为 64 KiB。监控曲线只驻留内存，不连续写日志、不创建计算临时文件。

Metal 初始化可能由系统生成编译缓存，启动加载程序、偏好设置、系统诊断和 swap 仍可能访问磁盘。不能承诺整个系统零写盘。应用不禁用 swap，也不控制风扇。

## 当前准确性边界

- 三档保温控制额外计算负载，不是恒功率或恒定机身表面温度；没有瓦数闭环或机身热模型。
- 倒计时是本轮运行时限，不是保证掌托达到某个温度的预测。
- GPU 占用优先使用 IOReport 的相邻样本计算活跃时间占比，缺少有效样本时退回 IORegistry 驱动占用。系统监控页显示当前来源。
- 已用内存为不可清除的匿名驻留页、联动内存与压缩器占用的物理内存之和。文件缓存和交换空间单独列出。
- CPU 和 GPU 温度使用各自有效 SMC 测点中的最高值。CPU 测点不可用时尝试芯片温度或邻近温度，并显示具体口径。可用项目依设备和系统而异。
- 整机功耗优先取 SMC `PSTR`，其次取 AppleSmartBattery 的 `SystemLoad`。仅电池供电时，两者均缺失才以电池端放电功率估算，并标记 `≈`。不同的测量范围和采样间隔会带来差异。
- 电池辅助供电时，适配器和电池的流带汇入 Mac。适配器实时输入缺失时，可用整机功耗减去电池放电作估算；差值缺失或过小则用无功率标定的虚线提示。仅在读数满足功率平衡容差时显示供电占比。
- 功率流按瓦数绘制线宽，同一视图中功率越大线越粗，高功率区间逐步压缩线宽变化。供电方向已知但功率缺测时，细虚线保留连接。来源本身无数据时，标为「来源待确认」。
- 系统 swap 指标不是应用独占指标，其他程序引发大量换出也会触发保护。
- 完成提示为界面状态和提示音，尚未接入系统通知中心。
- 有意义的计算、更多传感器适配和开机自启留待后续。

## 验证

```sh
CLANG_MODULE_CACHE_PATH="$PWD/.build/module-cache" \
SWIFTPM_MODULECACHE_OVERRIDE="$PWD/.build/module-cache" \
swift test --disable-sandbox
python3 scripts/smoke-worker.py
```

第二条会做几秒受限低负载 CPU / GPU 测试，验证 EOF / 心跳退出，以及运行中切换到 0% 后停止计算。不会自动启动完整暖机。

架构：`AppModel` 管理状态与监控，`SafetyPolicy` 提供可测试的保护策略，`SystemMonitor` 采集系统数据；同一可执行文件以 `--worker` 模式作为独立辅助进程，由 JSON 行协议控制。未来可替换计算内核，同时保留控制、期限和保护逻辑。

## 0.2 调整

- 暖机直接请求全速；CPU / GPU 内核改为多个独立乘加累加链，降低指令依赖限制。移除全速路径上的额外固定休眠。实际功耗与升温速度仍需机型实测。
- 自动保温对外部工作负载的退让系数由 0.5 降到 0.2，上调响应更快。
- 主窗口与菜单栏共用无级保温控制。手动强度不做外部负载扣减，但仍受热状态、内存、交换、电量与期限保护。
- 暖机阶段的滑杆设置用于接下来的保温；保温时调整立即发送到计算进程。界面分别显示设定值与当前 CPU 计算目标，不是测量到的系统占用或瓦数。
