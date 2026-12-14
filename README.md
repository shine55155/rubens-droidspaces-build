# rubens-droidspaces-build

红米 K50（rubens，天玑 8100）DroidSpaces 容器内核的 GitHub Actions 自动构建流水线。

产物为与原厂完全兼容的 GKI 内核镜像（`Image.gz`）：在保证原厂 vendor 驱动模块照常加载的前提下，为内核加入 Linux 容器支持（DroidSpaces）、NTsync（Wine/Proton）与 KernelSU（root）。Actions 页面一键触发，无需本地编译环境。

## 当前版本

| 组件 | 版本 |
|---|---|
| 内核源码 | AOSP GKI android12-5.10 @ `4ea09a298bb4`（5.10.209） |
| KernelSU | v3.3.2 |
| NTsync | 社区 android12-5.10 适配版 |
| DroidSpaces 补丁 | 官方 GKI kABI 补丁（SYSVIPC + POSIX_MQUEUE） |
| 编译器 | Clang r416183b（AOSP android12-release，与原厂一致） |

## 设计原理：GKI kABI 保全

K50 的原厂内核是模块化架构：boot 分区里只有内核本体，相机、触摸、充电、调度器等驱动以**预编译 `.ko`** 的形式存放在 vendor 分区。这些模块按原厂内核的内存布局（kABI）编译——重新编译内核时只要改动关键结构体（`task_struct`、`rq`、`css_set` 等）的字段或大小，模块内联的偏移就会错位，轻则模块拒载、重则开机崩溃。

本流水线的全部设计围绕一个原则：

> 只开不碰内存布局的开关；必须碰的用官方 kABI 填充位补丁垫进去；因配置变化产生的符号 CRC 漂移关闭校验放行（实际布局由补丁保证未变）。

同时完整复刻原厂构建环境：

| 要素 | 取值 | 作用 |
|---|---|---|
| 编译器 | Clang r416183b | 与原厂使用的编译器逐字节相同 |
| 源码 | AOSP GKI 提交 `4ea09a298bb4` | 与原厂内核逐提交一致 |
| 版本串 | `-android12-9-00019-g4ea09a298bb4-ab12292661` | `uname -r` 与原厂相同 |
| 基线配置 | `stock-rubens.config` | 原厂完整配置，99% 配置与原厂一致 |

## 流水线步骤（.github/workflows/rubens.yml）

1. **环境**：安装编译依赖；下载与原厂一致的 Clang r416183b（AOSP `android12-release` 预编译工具链）
2. **源码**：拉取 AOSP GKI 内核，精确锁定提交 `4ea09a298bb4`
3. **DroidSpaces 官方 kABI 补丁**：把 SYSVIPC / POSIX_MQUEUE 需要的新字段塞进 GKI 结构体预留的填充位，结构体大小与既有字段偏移零改动（三个变体补丁自动尝试，适配不同源码版本的填充位分布）
4. **关闭模块 CRC 校验**：开启容器选项后部分符号 CRC 必然漂移，将 `kernel/module.c` 的 `bad_version` 路径放行；实际兼容由第 3 步的填充位补丁保证
5. **NTsync 补丁**：纯新增 `drivers/misc/ntsync.c`（Windows NT 同步原语，容器内 Wine/Proton 需要），不触碰任何既有结构体，kABI 安全
6. **织入 KernelSU**：官方 `setup.sh` 集成到 `drivers/kernelsu`
7. **配置叠加与校验**：`stock-rubens.config`（基线）+ `droidspaces.config`（容器增量）+ `extra.config`（微调）→ `olddefconfig` → 强制保持原厂强化配置（LTO Thin / CFI / 影子调用栈 / MTE KASAN）→ 双向校验：必开的（SYSVIPC、全套命名空间、KSU、NTSYNC 等）已开、必关的（CFS_BANDWIDTH / CGROUP_DEVICE / CGROUP_PIDS）保持关闭，任一不满足立即中止构建
8. **编译**：产出 `Image.gz`
9. **导出证据链**：用 `llvm-dwarfdump` 从 vmlinux 导出 18 个关键结构体的 DWARF 偏移，供与 vendor 模块期望偏移对表
10. **上传产物**

## 内核功能清单

**开启**：

- 命名空间全套：PID / IPC / UTS / NET / USER
- SysV IPC + POSIX mqueue（kABI 填充位补丁）
- cgroup：内存限额（MEMCG + SWAP）、绑核（CPUSETS）、CPU 记账（CPUACCT）、冻结（FREEZER）、调度组（CGROUP_SCHED）、块设备 IO、cgroup BPF
- devtmpfs + 自动挂载
- 网络：NAT 所需 netfilter 全套，含 IPv6 NAT（NAT66，容器 v6 出网）
- KernelSU v3.3.2（root）
- NTsync（容器内 Wine / Windows 游戏同步原语）
- 原厂强化配置保持：LTO Thin、CFI、影子调用栈、MTE

**刻意关闭**（kABI 红线，见下节）：

- `CFS_BANDWIDTH`（CPU 时间配额 / `cpu.max`）
- `CGROUP_PIDS`（容器进程数上限）
- `CGROUP_DEVICE`（device cgroup）

## 已知取舍与平替

上述三个开关会改变 vendor 模块内联读取的结构体布局（`CFS_BANDWIDTH` 往 `struct rq` 中段插字段；`CGROUP_DEVICE` / `CGROUP_PIDS` 增大 `CGROUP_SUBSYS_COUNT`、撑大 `css_set->subsys[]` 数组），开启即模块崩溃，且 5.10 GKI 没有对应填充位补丁——这是所有 GKI 机型社区内核的共同取舍（K60 Pro、小米 12 系列等同样关闭）。

实际影响与平替：

- DroidSpaces app 中 **Limit CPU** 与 **Limit processes** 两项会被灰掉（app 探测内核后诚实降级，CLI 跳过并警告），其余全部可用：内存限额、绑核、冻结、NAT / IPv6、端口转发、开机自启、Sandboxing、Volatile 等
- **限制进程数**：容器内 `ulimit -u <N>`（rlimit，fork 时同步拒绝）；systemd 发行版可用 `DefaultLimitNPROC=`
- **限制 CPU**：绑核（`--cpuset-cpus`）圈定核数；限单进程可用 `cpulimit`
- **device 隔离**：容器默认使用干净的 `/dev`，不暴露宿主设备节点

## 产物说明（Actions Artifacts）

| 产物 | 内容 |
|---|---|
| `anykernel3_zip` | **可直接刷入的 AnyKernel3 刷机包**（内核-only 替换，用带 root 的刷内核工具刷入即可） |
| `kernel_images` | `Image.gz`（内核本体）、`Image`、`built-config.txt`（最终内核配置）、`kernel-release.txt`（版本串）、`Module.symvers`（符号 / CRC 指纹表） |
| `struct_offsets` | 18 个关键结构体的 DWARF 布局导出，用于与 vendor 模块期望偏移对表（kABI 验证证据链） |
| `vmlinux_debug` | gzip 压缩的 vmlinux（含 DWARF），本地可用 pyelftools 复查 |

## 刷入方法

1. Actions 页面手动触发构建（`workflow_dispatch`），完成后下载 `anykernel3_zip` 产物——这就是可直接刷入的刷机包
2. 用 KernelFlasher / Franco Kernel Manager 等带 root 的刷内核工具刷入（AnyKernel3 会现场拆开 boot 分区只替换内核字节，ramdisk 与引导头原样保留）
3. 重启后 `uname -r` 应显示 `5.10.209-android12-9-00019-g4ea09a298bb4-ab12292661`（与原厂一致）
4. KernelSU 管理器应识别版本 v3.3.2（Manager 版本号 32767）

> 建议：刷机前用 KernelFlasher 备份当前 boot，出问题可一键回滚。

## 仓库文件结构

| 文件 | 说明 |
|---|---|
| `.github/workflows/rubens.yml` | 完整构建流水线 |
| `stock-rubens.config` | 原厂内核完整配置（基线，勿动） |
| `droidspaces.config` | 容器功能增量配置（含取舍说明注释） |
| `extra.config` | 与原厂的仅有差异：LTO Full→Thin、关闭 TRIM_UNUSED_KSYMS、固定版本串 |
| `ak3-rubens/anykernel.sh` | AnyKernel3 刷机包的 rubens 专用配置（内核-only 替换，实机验证） |
| `patches/ntsync/` | NTsync 驱动补丁（基础补丁 + android12-5.10 适配） |

## 维护指南

- **升级 KernelSU**：改 `.github/workflows/rubens.yml` 中 `bash -s vX.Y.Z` 一行为新版本号，按提交惯例 `KernelSU v旧 -> v新`，推送后去 Actions 手动触发
- **验证兼容性**：构建产物 `Module.symvers` 中的 `module_layout` 指纹应保持 `0x7c24b32d`（与原厂一致）；如有疑虑，用 `struct_offsets` 产物与 vendor 模块期望偏移对表
- **上游补丁来源**：DroidSpaces 补丁来自 [ravindu644/Droidspaces-OSS](https://github.com/ravindu644/Droidspaces-OSS)（`Documentation/resources/kernel-patches/GKI/below-kernel-6.12`）；NTsync 补丁来自 Goldzxcbug/Droidspaces_Kernel_patch
