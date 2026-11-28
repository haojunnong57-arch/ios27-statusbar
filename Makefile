#############################################################
#  IOS27StatusBar — rootless (Dopamine) Theos 工程
#  目标环境：iPhone SE2 (arm64e) / iOS 16.x / ElleKit
#############################################################

# --- rootless 必需：产物落到 /var/jb，包架构自动变 iphoneos-arm64 ---
export THEOS_PACKAGE_SCHEME = rootless

# --- 架构：arm64e 为主，保留 arm64 兼容 A12 及以下 ---
export ARCHS = arm64e arm64

# --- 关键：latest 是 SDK 版本，16.0 是最低部署版本 ---
# 若你本机确实装了 iPhoneOS16.0.sdk，可改回 iphone:clang:16.0:16.0
export TARGET = iphone:clang:latest:16.0

# --- deb 数据段压缩：lzma 在 iOS 上是远古格式，改用 gzip 保证 Sileo/dpkg 100% 可解 ---
export THEOS_PLATFORM_DEB_COMPRESSION_TYPE = gzip

export DEBUG = 0

include $(THEOS)/makefiles/common.mk

#=========================== 插件本体 ===========================
TWEAK_NAME = IOS27StatusBar
IOS27StatusBar_FILES = Tweak.xm
IOS27StatusBar_CFLAGS = -fobjc-arc -Wall
IOS27StatusBar_FRAMEWORKS = UIKit Foundation CoreGraphics

include $(THEOS_MAKE_PATH)/tweak.mk

#======================== 偏好设置 Bundle ========================
BUNDLE_NAME = IOS27StatusBarPrefs
IOS27StatusBarPrefs_FILES = RootListController.m
IOS27StatusBarPrefs_INSTALL_PATH = /Library/PreferenceBundles
IOS27StatusBarPrefs_CFLAGS = -fobjc-arc -Wall
IOS27StatusBarPrefs_FRAMEWORKS = UIKit Foundation
IOS27StatusBarPrefs_LDFLAGS = -undefined dynamic_lookup
IOS27StatusBarPrefs_RESOURCE_DIRS = Resources

include $(THEOS_MAKE_PATH)/bundle.mk

#=========================== 安装后动作 ==========================
after-install::
	install.exec "killall -9 SpringBoard || true"

# 本地安装（USB/SSH）用：make install
