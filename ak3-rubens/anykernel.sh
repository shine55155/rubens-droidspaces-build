### AnyKernel3 Ramdisk Mod Script — rubens（红米 K50）专用配置
## osm0sis @ xda-developers
#
# 内核-only 替换: GKI 2.0 机型内核在 boot 分区、dtb 在 vendor_boot,
# ramdisk 与引导头无需触碰。split_boot + flash_boot 只换内核字节后写回,
# boot 里已有的 KernelSU 补丁状态原样保留。
# 本配置已在 K50 实机验证（KernelSU v3.3.2 版本刷入成功）。

### AnyKernel setup
# global properties
properties() { '
kernel.string=rubens-droidspaces-kernel
do.devicecheck=0
do.modules=0
do.systemless=1
do.cleanup=1
do.cleanuponabort=0
device.name1=rubens
device.name2=xiaomi/rubens
device.name3=
device.name4=
device.name5=
supported.versions=
supported.patchlevels=
supported.vendorpatchlevels=
'; } # end properties


### AnyKernel install
## boot files attributes
boot_attributes() {
set_perm_recursive 0 0 755 644 $RAMDISK/*;
set_perm_recursive 0 0 750 750 $RAMDISK/init* $RAMDISK/sbin;
} # end attributes

# boot shell variables
BLOCK=auto;
IS_SLOT_DEVICE=auto;
RAMDISK_COMPRESSION=auto;
PATCH_VBMETA_FLAG=auto;

# import functions/variables and setup patching - see for reference (DO NOT REMOVE)
. tools/ak3-core.sh;

# boot install
split_boot;

flash_boot;
## end boot install
