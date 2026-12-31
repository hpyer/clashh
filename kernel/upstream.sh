# mihomo 内核版本锁定
#
# 构建 libflclash.so 与生成 GPL-3.0 对应源码包都以这里的提交为准。
# 升级内核时：修改 MIHOMO_COMMIT，重新导出 kernel/patches/ 下的补丁，
# 完成一次完整构建并验证“请求记录”等功能。
MIHOMO_REPO="https://github.com/MetaCubeX/mihomo.git"
MIHOMO_VERSION="v1.19.36"
MIHOMO_BRANCH="v1.19.36"
MIHOMO_COMMIT="d3dadabf36a8bc9b957f3b023e2b41d47cc17cd0"
