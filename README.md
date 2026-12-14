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
| CPU/PIDS 布局保全补丁 | 自研 13 文件补丁（尾部扩展+外挂存储，见下文） |
| 编译器 | Clang r416183b（AOSP android12-release，与原厂一致） |

## 设计原理：GKI kABI 保全

K50 的原厂内核是模块化架构：boot 分区里只有内核本体，相机、触摸、充电、调度器等驱动以**预编译 `.ko`** 的形式存放在 vendor 分区。这些模块按原厂内核的内存布局（kABI）编译——重新编译内核时只要改动关键结构体（`task_struct`、`rq`、`css_set` 等）的字段或大小，模块内联的偏移就会错位，轻则模块拒载、重则开机崩溃。

本流水线的全部设计围绕一个原则：

> 只开不碰内存布局的开关；必须碰的用官方 kABI 填充位补丁垫进去；没有填充位可用的（CPU 配额、pids 限制），把新状态搬出结构体外挂存储，结构体本身一个字节不动；因配置变化产生的符号 CRC 漂移关闭校验放行（实际布局由补丁保证未变）。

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
6. **CPU/PIDS 布局保全补丁**：自研 13 文件补丁，把 `CFS_BANDWIDTH` 与 `CGROUP_PIDS` 的全部新增状态搬出冻结结构体外挂存储（详见下文"取舍"一节），vendor 模块可见布局零变化
7. **织入 KernelSU**：官方 `setup.sh` 集成到 `drivers/kernelsu`
8. **配置叠加与校验**：`stock-rubens.config`（基线）+ `droidspaces.config`（容器增量）+ `extra.config`（微调）→ `olddefconfig` → 强制保持原厂强化配置（LTO Thin / CFI / 影子调用栈 / MTE KASAN）→ 双向校验：必开的（SYSVIPC、全套命名空间、KSU、NTSYNC、CFS_BANDWIDTH、CGROUP_PIDS、MACVLAN 等）已开、必关的（CGROUP_DEVICE）保持关闭，任一不满足立即中止构建
9. **编译**：产出 `Image.gz`
10. **导出证据链**：用 `llvm-dwarfdump` 从 vmlinux 导出 18 个关键结构体的 DWARF 偏移，供与 vendor 模块期望偏移对表
11. **打包 AnyKernel3 刷机包并上传产物**

## 内核功能清单

**开启**：

- 命名空间全套：PID / IPC / UTS / NET / USER
- SysV IPC + POSIX mqueue（kABI 填充位补丁）
- cgroup：内存限额（MEMCG + SWAP）、绑核（CPUSETS）、CPU 记账（CPUACCT）、冻结（FREEZER）、调度组（CGROUP_SCHED）、块设备 IO、cgroup BPF
- **CPU 时间配额（CFS_BANDWIDTH / `cpu.max`，DroidSpaces Limit CPU）**——布局保全补丁实现
- **进程数上限（CGROUP_PIDS，DroidSpaces Limit processes）**——布局保全补丁实现
- **MACVLAN**（`--net=macvlan` 容器网络）
- devtmpfs + 自动挂载
- 网络：NAT 所需 netfilter 全套，含 IPv6 NAT（NAT66，容器 v6 出网）
- KernelSU v3.3.2（root）
- NTsync（容器内 Wine / Windows 游戏同步原语）
- 原厂强化配置保持：LTO Thin、CFI、影子调用栈、MTE

**刻意关闭**：

- `CGROUP_DEVICE`（device cgroup，v1 接口；布局保全补丁未覆盖，且 cgroup v2 下设备隔离由 eBPF 承担）

## 已知取舍：两个"不可能"是怎么变成可能的

上游内核里，`CFS_BANDWIDTH` 和 `CGROUP_PIDS` 这两个开关的实现方式是**把新字段直接塞进冻结结构体**：前者往 `struct cfs_rq` / `struct task_group` 中段插限流字段，后者增大 `CGROUP_SUBSYS_COUNT`、撑大 `css_set->subsys[]` 等数组——原厂 vendor 模块按旧偏移内联读取这些结构体，开启即崩溃。所以官方 GKI 文档直接把这两个选项注释掉，旗舰机社区内核也普遍放弃。

本项目的补丁没有用上游的"塞法"，而是**把新状态整体搬出结构体外**，结构体本身一字节不动：

- **CPU 配额**：新状态装进独立的新结构体 `cfs_rq_bandwidth`（每个 task_group 按 CPU 一维数组索引），挂在**分配包装器尾部**（`task_group_allocation = task_group + cfs_bandwidth_state`，分配时拼在公开对象后面）——不在 `struct task_group` / `struct cfs_rq` 内部加任何字段；静态的 `root_task_group` 配独立静态存储
- **pids 限制**：`enum cgroup_subsys_id` 的既有 ID 和 `CGROUP_SUBSYS_COUNT` 上界原样冻结，pids 拿到**越界 ID**（`pids_cgrp_id = CGROUP_SUBSYS_COUNT`）；它的 `css` 指针不进 `cset->subsys[]` 数组，改存到 `css_set` 分配尾部的 `css_set_pids_kabi` 外挂区；所有访问经 `css_set_subsys()` / `css_set_pids()` 访问器重定向——老子系统读老数组老偏移，pids 走外挂区，互不相扰

效果：DroidSpaces app 的 Requirements 检查除 device cgroup 外全绿，Limit CPU 与 Limit processes 可正常调节，`module_layout` 指纹保持 `0x7c24b32d` 与原厂一致，vendor 模块照常加载。**代价**是这类"外挂"实现走的是非上游代码路径，升级内核源码版本时补丁需要重新适配——这是全功能与 kABI 保全之间的工程折中。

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
| `patches/cpu-pids/kabi-cfs-bandwidth-cgroup-pids-5.10.patch` | CPU 配额 + pids 限制的 kABI 布局保全补丁（13 文件，1487 行） |
| `.github/workflows/release.yml` | 发布工作流：从指定构建 run 取产物，创建 GitHub Release |

## 维护指南

- **升级 KernelSU**：改 `.github/workflows/rubens.yml` 中 `bash -s vX.Y.Z` 一行为新版本号，按提交惯例 `KernelSU v旧 -> v新`，推送后去 Actions 手动触发
- **验证兼容性**：构建产物 `Module.symvers` 中的 `module_layout` 指纹应保持 `0x7c24b32d`（与原厂一致）；如有疑虑，用 `struct_offsets` 产物与 vendor 模块期望偏移对表
- **上游补丁来源**：DroidSpaces 补丁来自 [ravindu644/Droidspaces-OSS](https://github.com/ravindu644/Droidspaces-OSS)（`Documentation/resources/kernel-patches/GKI/below-kernel-6.12`）；NTsync 补丁来自 Goldzxcbug/Droidspaces_Kernel_patch
